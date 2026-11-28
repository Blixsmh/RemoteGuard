local ServerStorage = game:GetService("ServerStorage")

local RemoteGuard = require(ServerStorage.RemoteGuard)
local run = require(script.Parent["RemoteGuard.spec"])

local passed, failed = run(RemoteGuard)

if #failed == 0 then
	print(`RemoteGuard: all {passed} tests passed`)
else
	warn(`RemoteGuard: {passed} passed, {#failed} failed`)
	for _, message in failed do
		warn("  " .. message)
	end
end
