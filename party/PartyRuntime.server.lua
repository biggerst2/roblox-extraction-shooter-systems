--!strict
-- Startar PartyService i bada platserna. Hor hemma i: ServerScriptService.Raid.PartyRuntime (Script).
local SSS = game:GetService("ServerScriptService")
local PartyService = require(SSS.Raid.PartyService)
PartyService.start()
