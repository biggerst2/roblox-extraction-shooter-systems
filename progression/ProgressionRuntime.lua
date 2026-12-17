-- Startar ProgressionService. Egen Script av samma skäl som CorpseRuntime: modulen ska gå
-- att requira från andra moduler (RaidExitService, CombatServer) UTAN att den startar
-- remotes/loopar som bieffekt av ett require.
local SSS = game:GetService("ServerScriptService")
require(SSS.Raid.ProgressionService).start()
