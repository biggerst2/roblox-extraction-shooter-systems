--!strict
-- Startar QuestService (require får inte ha bieffekter — samma regel som ProgressionRuntime).
local SSS = game:GetService("ServerScriptService")
require(SSS.Raid.QuestService).start()
print("[QuestRuntime] startad")
