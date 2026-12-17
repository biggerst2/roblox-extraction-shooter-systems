--!strict
-- Startar SkillService + CelebrationService (require får inte ha bieffekter).
local SSS = game:GetService("ServerScriptService")
require(SSS.Raid.SkillService).start()
require(SSS.Raid.CelebrationService).start()
print("[SkillRuntime] startad")
