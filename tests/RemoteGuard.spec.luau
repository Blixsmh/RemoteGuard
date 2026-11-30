--!strict
-- Plain test suite, no framework needed. Returns a function that runs everything and reports.
-- Run it with tests/run.server.luau, or require it from the command bar.

local function fakePlayer(name: string): Player
	return ({ Name = name, UserId = 0 } :: any) :: Player
end

return function(RemoteGuard: any)
	local S = RemoteGuard.Schema
	local passed, failed = 0, {}

	local function test(name: string, body: () -> ())
		local ok, err = pcall(body)
		if ok then
			passed += 1
		else
			table.insert(failed, `{name}: {err}`)
		end
	end

	local function expect(value: any, message: string?)
		if not value then
			error(message or "expectation failed", 2)
		end
	end

	-- fake clock so rate limit and decay tests don't need to wait
	local now = 0
	RemoteGuard.configure({
		clock = function()
			return now
		end,
	})

	test("number rejects NaN, inf and wrong types", function()
		local check = S.number()
		expect(check(5))
		expect(not check(0 / 0))
		expect(not check(math.huge))
		expect(not check(-math.huge))
		expect(not check("5"))
	end)

	test("number bounds and integer", function()
		local check = S.number({ min = 0, max = 10 })
		expect(check(0) and check(10))
		expect(not check(-0.1))
		expect(not check(10.1))
		expect(not S.integer()(1.5))
		expect(S.integer({ min = 1 })(3))
	end)

	test("string length, default cap and utf8", function()
		expect(S.string()("hi"))
		expect(not S.string()(string.rep("a", 201)))
		expect(S.string({ max = 500 })(string.rep("a", 400)))
		expect(not S.string()("\255\254"))
		expect(not S.string({ min = 3 })("ab"))
		expect(not S.string({ pattern = "^%d+$" })("12a"))
	end)

	test("vectors and cframes", function()
		expect(S.vector3()(Vector3.new(1, 2, 3)))
		expect(not S.vector3()(Vector3.new(0 / 0, 0, 0)))
		expect(not S.vector3({ maxMagnitude = 5 })(Vector3.new(10, 0, 0)))
		expect(S.unitVector3()(Vector3.new(0, 1, 0)))
		expect(not S.unitVector3()(Vector3.new(0, 2, 0)))
		expect(S.vector2()(Vector2.new(1, 1)))
		expect(S.cframe()(CFrame.new(1, 2, 3)))
		expect(not S.cframe({ maxPosition = 10 })(CFrame.new(100, 0, 0)))
	end)

	test("instance class and ancestor", function()
		local folder = Instance.new("Folder")
		local part = Instance.new("Part")
		part.Parent = folder

		expect(S.instance("BasePart")(part))
		expect(not S.instance("BasePart", { exact = true })(part))
		expect(S.instance("Part", { descendantOf = folder })(part))
		expect(not S.instance("Part", { descendantOf = workspace })(part))
		expect(not S.instance("Model")(part))
		expect(not S.instance()("not an instance"))

		folder:Destroy()
	end)

	test("enum, literal, optional, union", function()
		expect(S.enum(Enum.KeyCode)(Enum.KeyCode.E))
		expect(not S.enum(Enum.KeyCode)(Enum.Material.Plastic))
		expect(S.literal("lob", "smash")("smash"))
		expect(not S.literal("lob", "smash")("spike"))
		expect(S.optional(S.number())(nil))
		expect(not S.optional(S.number())("x"))
		local numOrString = S.union(S.number(), S.string())
		expect(numOrString(1) and numOrString("a"))
		expect(not numOrString(true))
	end)

	test("boolean, any and custom", function()
		expect(S.boolean()(true))
		expect(S.boolean()(false))
		expect(not S.boolean()(1))
		expect(not S.boolean()("true"))

		-- anything a client can send, including nil, but not functions or threads
		local anything = S.any()
		expect(anything(nil) and anything(1) and anything("x") and anything({}) and anything(Vector3.zero))
		expect(not anything(function() end))
		expect(not anything(coroutine.create(function() end)))

		expect(S.custom(function(value)
			return value == "ok"
		end)("ok"))
		local ok, reason = S.custom(function()
			return false
		end, "nope")("x")
		expect(not ok and reason == "nope", "custom reason should be returned")
		ok, reason = S.custom(function()
			return false
		end)("x")
		expect(not ok and reason == "custom check failed", "custom check should use the default reason")
	end)

	test("array rejects holes, extra keys and long tables", function()
		local check = S.array(S.number(), { max = 3 })
		expect(check({ 1, 2, 3 }))
		expect(not check({ 1, 2, 3, 4 }))
		expect(not check({ 1, nil :: any, 3 }))
		-- selene: allow(mixed_table)
		expect(not check({ 1, 2, x = 3 } :: any))
		expect(not check({ 1, "2" } :: any))
		local ok, reason = check({ 1, "two" } :: any)
		expect(not ok and reason and string.find(reason, "%[2%]") ~= nil, "array reason should include the index")
	end)

	test("struct is exact by default and reports the field", function()
		local check = S.struct({
			power = S.number({ min = 0, max = 1 }),
			spin = S.optional(S.vector3()),
		})
		expect(check({ power = 0.5 }))
		expect(not check({ power = 0.5, extra = true }))
		local ok, reason = check({ power = 2 })
		expect(not ok and reason and string.find(reason, "^power") ~= nil, "reason should start with the field name")
		expect(S.struct({ a = S.number() }, { allowExtra = true })({ a = 1, b = 2 }))
	end)

	test("map checks keys and values", function()
		local check = S.map(S.string({ max = 10 }), S.boolean(), { max = 2 })
		expect(check({ a = true, b = false }))
		expect(not check({ a = true, b = false, c = true }))
		expect(not check({ [1] = true } :: any))
	end)

	test("buffer size", function()
		expect(S.buffer({ max = 8 })(buffer.create(8)))
		expect(not S.buffer({ max = 8 })(buffer.create(9)))
	end)

	test("guard checks arity, args and middleware", function()
		local remote = Instance.new("RemoteEvent")
		local guard = RemoteGuard.new(remote, {
			args = { S.number(), S.optional(S.string()) },
		})
		guard:Use(function(_player, value)
			return value ~= 13, "unlucky number"
		end)

		local player = fakePlayer("ArgsTester")
		expect(guard:Check(player, 1))
		expect(guard:Check(player, 1, "ok"))

		local ok, reason = guard:Check(player, 1, "ok", "extra")
		expect(not ok and reason == "arity", "extra args should fail arity")

		ok, reason = guard:Check(player, "nope")
		expect(not ok and reason == "args", "bad type should fail args")

		ok, reason = guard:Check(player, 13)
		expect(not ok and reason == "middleware", "middleware should block 13")

		guard:Destroy()
		RemoteGuard.reset(player)
		remote:Destroy()
	end)

	test("rate limit refills over time", function()
		local remote = Instance.new("UnreliableRemoteEvent")
		local guard = RemoteGuard.new(remote, { rate = 2, burst = 3 })
		local player = fakePlayer("RateTester")

		now = 100
		expect(guard:Check(player))
		expect(guard:Check(player))
		expect(guard:Check(player))
		local ok, reason = guard:Check(player)
		expect(not ok and reason == "rate", "4th call should be rate limited")

		now = 100.5 -- half a second at 2/s gives one token back
		expect(guard:Check(player))
		expect(not guard:Check(player))

		now = 110 -- refills cap at burst
		expect(guard:Check(player) and guard:Check(player) and guard:Check(player))
		expect(not guard:Check(player))

		guard:Destroy()
		RemoteGuard.reset(player)
		remote:Destroy()
	end)

	test("players get separate buckets", function()
		local remote = Instance.new("RemoteEvent")
		local guard = RemoteGuard.new(remote, { rate = 1, burst = 1 })
		local a, b = fakePlayer("A"), fakePlayer("B")
		now = 200
		expect(guard:Check(a))
		expect(not guard:Check(a))
		expect(guard:Check(b))
		guard:Destroy()
		RemoteGuard.reset(a)
		RemoteGuard.reset(b)
		remote:Destroy()
	end)

	test("strikes add up, decay and fire Flagged", function()
		RemoteGuard.configure({ flagAt = 10, decayPerSecond = 1 })
		local remote = Instance.new("RemoteEvent")
		local guard = RemoteGuard.new(remote, { args = { S.number() } })
		local player = fakePlayer("StrikeTester")

		local flaggedWith = nil
		local connection = RemoteGuard.Flagged:Connect(function(who, score)
			if who == player then
				flaggedWith = score
			end
		end)

		now = 300
		guard:Check(player, "bad") -- args weight is 4
		guard:Check(player, "bad")
		expect(RemoteGuard.score(player) == 8, `score should be 8, got {RemoteGuard.score(player)}`)

		now = 302
		expect(RemoteGuard.score(player) == 6, "two seconds of decay should take off 2")

		guard:Check(player, "bad")
		task.wait() -- signal handlers run on their own thread
		expect(flaggedWith == 10, `Flagged should fire at 10, got {flaggedWith}`)

		RemoteGuard.reset(player)
		expect(RemoteGuard.score(player) == 0)

		connection:Disconnect()
		guard:Destroy()
		remote:Destroy()
		RemoteGuard.configure({ flagAt = 20, decayPerSecond = 0.2 })
	end)

	test("Violated carries remote name, reason and detail", function()
		local remote = Instance.new("RemoteEvent")
		local guard = RemoteGuard.new(remote, { name = "Swing", args = { S.number() } })
		local player = fakePlayer("ViolationTester")

		local seen = nil
		local connection = RemoteGuard.Violated:Connect(function(violation)
			if violation.player == player then
				seen = violation
			end
		end)

		guard:Check(player, "x")
		task.wait()
		expect(seen and seen.remote == "Swing" and seen.reason == "args", "violation should describe the failure")
		expect(seen and seen.detail and string.find(seen.detail, "^arg 1") ~= nil, "detail should name the arg")

		connection:Disconnect()
		guard:Destroy()
		RemoteGuard.reset(player)
		remote:Destroy()
	end)

	test("destroyed guard rejects everything", function()
		local remote = Instance.new("RemoteEvent")
		local guard = RemoteGuard.new(remote)
		guard:Destroy()
		expect(not guard:Check(fakePlayer("Gone")))
		remote:Destroy()
	end)

	test("new rejects things that aren't remotes", function()
		local ok = pcall(RemoteGuard.new, Instance.new("Part"))
		expect(not ok)
	end)

	test("configure rejects unknown keys", function()
		local ok = pcall(RemoteGuard.configure, { notARealOption = true })
		expect(not ok)
	end)

	test("Connect refuses RemoteFunction", function()
		local remote = Instance.new("RemoteFunction")
		local guard = RemoteGuard.new(remote)
		local ok = pcall(function()
			guard:Connect(function() end)
		end)
		expect(not ok)
		guard:Destroy()
		remote:Destroy()
	end)

	test("invokeClient returns false instead of hanging when the call fails", function()
		local remote = Instance.new("RemoteFunction")
		local ok = RemoteGuard.invokeClient(remote, fakePlayer("NotReal"), { timeout = 2 })
		expect(ok == false)
		remote:Destroy()
	end)

	RemoteGuard.configure({ clock = os.clock })

	return passed, failed
end
