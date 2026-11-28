--!strict
-- RemoteGuard
-- Server side checks for RemoteEvents, UnreliableRemoteEvents and RemoteFunctions.
-- Rate limits per player, validates every argument, and keeps a decaying strike score
-- so you can see who is actually abusing your remotes instead of guessing from lag reports.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Bucket = require(script.Bucket)
local Schema = require(script.Schema)
local Signal = require(script.Signal)

export type Validator = Schema.Validator
export type Reason = "rate" | "arity" | "args" | "middleware"

export type Violation = {
	player: Player,
	remote: string,
	reason: Reason,
	detail: string?,
	score: number,
}

export type Middleware = (player: Player, ...any) -> (boolean, string?)

export type GuardOptions = {
	args: { Validator }?,
	rate: number?,
	burst: number?,
	cost: number?,
	name: string?,
	weights: { [string]: number }?,
	ignoreTrust: boolean?,
}

export type Config = {
	decayPerSecond: number?,
	flagAt: number?,
	kickAt: number?,
	kickMessage: string?,
	trustScale: { [string]: number }?,
	weights: { [string]: number }?,
	clock: (() -> number)?,
	debug: boolean?,
}

export type Guard = {
	Name: string,
	Remote: Instance,

	Use: (self: Guard, middleware: Middleware) -> Guard,
	Check: (self: Guard, player: Player, ...any) -> (boolean, Reason?, string?),
	Connect: (self: Guard, handler: (player: Player, ...any) -> ()) -> RBXScriptConnection,
	OnInvoke: (self: Guard, handler: (player: Player, ...any) -> ...any) -> Guard,
	Destroy: (self: Guard) -> (),
}

type StrikeRecord = {
	value: number,
	last: number,
	flagged: boolean,
}

local config = {
	decayPerSecond = 0.2,
	flagAt = 20,
	kickAt = nil :: number?,
	kickMessage = "Disconnected for sending too much invalid data.",
	-- multiplies a player's rate and burst based on Player.DeviceTrustLevel
	trustScale = { None = 0.5 } :: { [string]: number },
	weights = {
		rate = 0.5,
		arity = 4,
		args = 4,
		middleware = 2,
	} :: { [string]: number },
	clock = os.clock,
	debug = false,
}

local strikes: { [Player]: StrikeRecord } = {}
local liveGuards: { [any]: true } = setmetatable({}, { __mode = "k" }) :: any

local RemoteGuard = {}
RemoteGuard.Schema = Schema
RemoteGuard.Violated = Signal.new() :: Signal.Signal<Violation>
RemoteGuard.Flagged = Signal.new() :: Signal.Signal<Player, number>

local function decayed(record: StrikeRecord, now: number): number
	local value = record.value - (now - record.last) * config.decayPerSecond
	return if value > 0 then value else 0
end

local function addStrike(player: Player, weight: number): number
	local now = config.clock()
	local record = strikes[player]
	if not record then
		record = { value = 0, last = now, flagged = false }
		strikes[player] = record
	end

	record.value = decayed(record, now) + weight
	record.last = now

	if record.flagged and record.value < config.flagAt / 2 then
		record.flagged = false
	end

	if not record.flagged and record.value >= config.flagAt then
		record.flagged = true
		RemoteGuard.Flagged:Fire(player, record.value)
	end

	local kickAt = config.kickAt
	if kickAt and record.value >= kickAt and typeof(player) == "Instance" then
		player:Kick(config.kickMessage)
	end

	return record.value
end

local function trustScaleFor(player: Player): number
	if typeof(player) ~= "Instance" then
		return 1
	end
	-- DeviceTrustLevel starts at Pending and is always Pending in Studio
	local ok, level = pcall(function()
		return (player :: any).DeviceTrustLevel
	end)
	if ok and typeof(level) == "EnumItem" then
		return config.trustScale[level.Name] or 1
	end
	return 1
end

local GuardClass = {}
GuardClass.__index = GuardClass

function GuardClass._violate(self: any, player: Player, reason: Reason, detail: string?)
	local weight = self._weights[reason] or config.weights[reason] or 1
	local score = addStrike(player, weight)

	if reason == "rate" then
		-- someone spamming at 500/s shouldn't turn into 500 signal fires a second
		local now = config.clock()
		local lastReport = self._lastRateReport[player]
		if lastReport and now - lastReport < 1 then
			return
		end
		self._lastRateReport[player] = now
	end

	local violation: Violation = {
		player = player,
		remote = self.Name,
		reason = reason,
		detail = detail,
		score = score,
	}

	if config.debug then
		warn(`[RemoteGuard] {player.Name} on {self.Name}: {reason}{if detail then ` ({detail})` else ""}`)
	end

	RemoteGuard.Violated:Fire(violation)
end

function GuardClass.Use(self: any, middleware: Middleware)
	table.insert(self._middleware, middleware)
	return self
end

function GuardClass.Check(self: any, player: Player, ...: any): (boolean, Reason?, string?)
	if self._destroyed then
		return false
	end

	-- rate goes first so spam never costs us a validation pass
	local rate = self._rate
	if rate then
		local scale = if self._ignoreTrust then 1 else trustScaleFor(player)
		local burst = self._burst * scale
		local bucket = self._buckets[player]
		local now = config.clock()
		if not bucket then
			bucket = Bucket.new(burst, now)
			self._buckets[player] = bucket
		end
		if not Bucket.take(bucket, now, rate * scale, burst, self._cost) then
			self:_violate(player, "rate")
			return false, "rate"
		end
	end

	local validators = self._validators
	if validators then
		local count = select("#", ...)
		if count > #validators then
			local detail = `got {count} args, expected at most {#validators}`
			self:_violate(player, "arity", detail)
			return false, "arity", detail
		end

		for index, check in validators do
			local ok, reason = check((select(index, ...)))
			if not ok then
				local detail = `arg {index}: {reason or "invalid"}`
				self:_violate(player, "args", detail)
				return false, "args", detail
			end
		end
	end

	for _, middleware in self._middleware do
		local ok, reason = middleware(player, ...)
		if not ok then
			self:_violate(player, "middleware", reason)
			return false, "middleware", reason
		end
	end

	return true
end

function GuardClass.Connect(self: any, handler: (player: Player, ...any) -> ()): RBXScriptConnection
	local remote = self.Remote
	assert(
		remote:IsA("RemoteEvent") or remote:IsA("UnreliableRemoteEvent"),
		"Connect only works on RemoteEvent and UnreliableRemoteEvent, use OnInvoke for RemoteFunction"
	)

	local connection = (remote :: any).OnServerEvent:Connect(function(player: Player, ...)
		if self:Check(player, ...) then
			handler(player, ...)
		end
	end)
	table.insert(self._connections, connection)
	return connection
end

function GuardClass.OnInvoke(self: any, handler: (player: Player, ...any) -> ...any)
	local remote = self.Remote
	assert(remote:IsA("RemoteFunction"), "OnInvoke only works on RemoteFunction")

	local name = self.Name
	local remoteFunction = remote :: RemoteFunction
	remoteFunction.OnServerInvoke = function(player: Player, ...)
		if not self:Check(player, ...) then
			return nil
		end

		-- an error thrown here would get sent back to the client with our stack trace in it
		local results = table.pack(pcall(handler, player, ...))
		if not results[1] then
			warn(`[RemoteGuard] {name} handler errored: {results[2]}`)
			return nil
		end
		return table.unpack(results, 2, results.n)
	end

	self._invokeBound = true
	return self
end

function GuardClass.Destroy(self: any)
	if self._destroyed then
		return
	end
	self._destroyed = true

	for _, connection in self._connections do
		connection:Disconnect()
	end
	table.clear(self._connections)

	if self._invokeBound then
		(self.Remote :: RemoteFunction).OnServerInvoke = nil :: any
	end

	table.clear(self._buckets)
	liveGuards[self] = nil
end

function RemoteGuard.new(remote: Instance, options: GuardOptions?): Guard
	assert(typeof(remote) == "Instance", "RemoteGuard.new expects a remote instance")
	assert(
		remote:IsA("RemoteEvent") or remote:IsA("UnreliableRemoteEvent") or remote:IsA("RemoteFunction"),
		`{remote:GetFullName()} is not a remote`
	)

	local opts = options or {}
	local rate = opts.rate
	if rate then
		assert(rate > 0, "rate has to be above 0")
	end

	local self = setmetatable({
		Name = opts.name or remote.Name,
		Remote = remote,

		_validators = opts.args,
		_rate = rate,
		_burst = opts.burst or (if rate then math.max(rate, 1) else 1),
		_cost = opts.cost or 1,
		_weights = opts.weights or {},
		_ignoreTrust = opts.ignoreTrust == true,
		_middleware = {},
		_buckets = setmetatable({}, { __mode = "k" }),
		_lastRateReport = setmetatable({}, { __mode = "k" }),
		_connections = {},
		_invokeBound = false,
		_destroyed = false,
	}, GuardClass)

	liveGuards[self] = true
	return (self :: any) :: Guard
end

function RemoteGuard.configure(options: Config)
	for key, value in options :: any do
		assert((config :: any)[key] ~= nil or key == "kickAt", `unknown RemoteGuard option "{key}"`)
		if key == "weights" or key == "trustScale" then
			for subKey, subValue in value do
				(config :: any)[key][subKey] = subValue
			end
		else
			(config :: any)[key] = value
		end
	end
end

function RemoteGuard.score(player: Player): number
	local record = strikes[player]
	if not record then
		return 0
	end
	return decayed(record, config.clock())
end

function RemoteGuard.reset(player: Player)
	strikes[player] = nil
	for guard in liveGuards do
		guard._buckets[player] = nil
		guard._lastRateReport[player] = nil
	end
end

-- InvokeClient yields until the client answers, and an exploiter can just never answer.
-- This gives up after `timeout` seconds and checks what comes back if you pass `returns`.
function RemoteGuard.invokeClient(
	remote: RemoteFunction,
	player: Player,
	options: { timeout: number?, returns: { Validator }? }?,
	...: any
): (boolean, ...any)
	local timeout = (options and options.timeout) or 5
	local returns = options and options.returns
	local args = table.pack(...)

	local caller = coroutine.running()
	local finished = false

	local timer = task.delay(timeout, function()
		if finished then
			return
		end
		finished = true
		task.spawn(caller, false, "timed out")
	end)

	-- deferred so it can't finish before we yield below. InvokeClient errors instantly when the
	-- player already left, and resuming a thread that hasn't yielded yet throws.
	task.defer(function()
		local results = table.pack(pcall(remote.InvokeClient, remote, player, table.unpack(args, 1, args.n)))
		if finished then
			return
		end
		finished = true
		task.cancel(timer)
		task.spawn(caller, table.unpack(results, 1, results.n))
	end)

	local results = table.pack(coroutine.yield())
	if not results[1] then
		return false, results[2]
	end

	if returns then
		local count = results.n - 1
		if count > #returns then
			return false, `client returned {count} values, expected at most {#returns}`
		end
		for index, check in returns do
			local ok, reason = check(results[index + 1])
			if not ok then
				return false, `return {index}: {reason or "invalid"}`
			end
		end
	end

	return table.unpack(results, 1, results.n)
end

if RunService:IsServer() then
	Players.PlayerRemoving:Connect(RemoteGuard.reset)
end

return RemoteGuard
