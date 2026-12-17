--[[ DoorServiceBoot (Script)                                                       2026-09-14
	Place: ServerScriptService.Okenkartan.DoorServiceBoot   (sibling of the DoorService ModuleScript)
	Registers every leaf tagged "OkenkartanDoor" (built from the doors[] openings by
	InstallOkenkartanBlender.lua through DoorService; all start OPEN, E toggles) and exposes a
	BindableEvent "DoorResetAll" for a raid reset. No WaitForChild: nothing at boot may hang.
	The installer also requires DoorService in Edit mode, so the runtime bootstrap is pasted first.
]]
local mod = script.Parent and script.Parent:FindFirstChild("DoorService")
if not (mod and mod:IsA("ModuleScript")) then
	warn("[Door] DoorService ModuleScript saknas bredvid DoorServiceBoot - dorrarna ar av i denna plats")
	return
end
local DoorService = require(mod)
DoorService.init()

local reset = script.Parent:FindFirstChild("DoorResetAll")
if not reset then
	reset = Instance.new("BindableEvent")
	reset.Name = "DoorResetAll"
	reset.Parent = script.Parent
end
if reset:IsA("BindableEvent") then
	reset.Event:Connect(function()
		local n = DoorService.resetAll()
		print(string.format("[Door] resetAll: %d dorrar oppna", n))
	end)
end
print(string.format("[Door] %d dorrar registrerade (alla oppna)", DoorService.stats().doors))
