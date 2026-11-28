--!strict
-- Example: guarding a swing remote and a shop remote, and logging people who keep tripping it.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")

local RemoteGuard = require(ServerStorage.Packages.RemoteGuard)
local S = RemoteGuard.Schema

local remotes = ReplicatedStorage:WaitForChild("Remotes")

RemoteGuard.configure({
	flagAt = 25,
	debug = game:GetService("RunService"):IsStudio(),
})

-- Swing: at most 4 a second with a little burst for lag spikes.
-- The client sends where it aimed and which shot type it picked.
local swing = RemoteGuard.new(remotes.Swing, {
	rate = 4,
	burst = 6,
	args = {
		S.unitVector3(),
		S.literal("drive", "lob", "smash"),
	},
})

-- Anything game specific goes in middleware. Here: you can only swing while in a match.
swing:Use(function(player)
	return player:GetAttribute("InMatch") == true, "not in a match"
end)

swing:Connect(function(player, aim: Vector3, shot: string)
	print(player.Name, "swung", shot, "toward", aim)
end)

-- Shop purchase through a RemoteFunction. Errors inside the handler never reach the client.
local buy = RemoteGuard.new(remotes.BuyItem, {
	rate = 1,
	burst = 3,
	args = {
		S.string({ max = 40, pattern = "^[%w_]+$" }),
		S.optional(S.integer({ min = 1, max = 99 })),
	},
})

buy:OnInvoke(function(player, itemId: string, amount: number?)
	local count = amount or 1
	-- look up price, check currency, grant item...
	return true, `{player.Name} bought {count}x {itemId}`
end)

-- Hook this into your own logging, a webhook through your backend, or analytics.
RemoteGuard.Violated:Connect(function(violation)
	if violation.reason ~= "rate" then
		print(`{violation.player.Name} -> {violation.remote}: {violation.reason} {violation.detail or ""}`)
	end
end)

RemoteGuard.Flagged:Connect(function(player, score)
	warn(`{player.Name} flagged with score {math.floor(score)}`)
end)
