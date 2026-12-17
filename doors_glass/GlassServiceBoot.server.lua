--[[ GlassServiceBoot (Script)                                                      2026-09-14
	Place: ServerScriptService.Okenkartan.GlassServiceBoot   (sibling of the GlassService ModuleScript)
	Starts GlassService and exposes a BindableEvent "GlassResetAll" next to it, so a raid-reset
	system can Fire() it without requiring the module. No WaitForChild: nothing at boot may hang.
]]
local mod = script.Parent and script.Parent:FindFirstChild("GlassService")
if not (mod and mod:IsA("ModuleScript")) then
	warn("[Glass] GlassService ModuleScript saknas bredvid GlassServiceBoot - glaset ar av i denna plats")
	return
end
local GlassService = require(mod)
GlassService.init()

local reset = script.Parent:FindFirstChild("GlassResetAll")
if not reset then
	reset = Instance.new("BindableEvent")
	reset.Name = "GlassResetAll"
	reset.Parent = script.Parent
end
if reset:IsA("BindableEvent") then
	reset.Event:Connect(function()
		local n = GlassService.resetAll()
		print(string.format("[Glass] resetAll: %d rutor aterstallda", n))
	end)
end
print(string.format("[Glass] %d rutor registrerade", GlassService.stats().panes))
