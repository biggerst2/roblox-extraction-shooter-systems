--!nonstrict
-- ExtractionSettleBridge (2026-08-28)
-- Script. ServerScriptService.
--
-- ExtractionServer avfyrar ServerStorage.ExtractionSignals.PlayerExtracted nar raketen
-- gar. Fram till nu lyssnade INGEN pa den signalen -- raketen var ren teater och looten
-- blev aldrig permanent. Den har bryggan ar hela kopplingen.
--
-- Ingen teleport harifran. ExtractionLobbyAdapter flyttar spelaren i samma andetag, och
-- tva system som skriver samma karaktars position slass om den i flera sekunder.

local ServerScriptService = game:GetService("ServerScriptService")
local ServerStorage = game:GetService("ServerStorage")

local ExtractionSettle = require(ServerScriptService:WaitForChild("Raid"):WaitForChild("ExtractionSettle"))

local signals = ServerStorage:WaitForChild("ExtractionSignals", 30)
if not signals then
	warn("[ExtractionSettleBridge] ExtractionSignals dok aldrig upp. Kor ExtractionServer?")
	return
end

local playerExtracted = signals:WaitForChild("PlayerExtracted", 30)
if not playerExtracted or not playerExtracted:IsA("BindableEvent") then
	warn("[ExtractionSettleBridge] PlayerExtracted saknas eller har fel klass.")
	return
end

playerExtracted.Event:Connect(function(player: Player, context)
	if typeof(player) ~= "Instance" or not player:IsA("Player") then
		return
	end

	local ok, status = pcall(ExtractionSettle.settle, player, {
		source = "extraction_point",
		-- teleport medvetet utelamnad, se toppen
	})

	if not ok then
		warn(("[ExtractionSettleBridge] settle kastade for %s: %s"):format(player.Name, tostring(status)))
		return
	end

	if status == "settled" then
		print(("[ExtractionSettleBridge] %s extraherade vid %s -- loot settlad.")
			:format(player.Name, tostring(context and context.pointName or "?")))
	elseif status == "not_in_raid" or status == "no_profile" then
		-- Normalt i dev/lobby-lek: ingen raid att settla. Tyst.
	else
		warn(("[ExtractionSettleBridge] %s: settle gav '%s'"):format(player.Name, tostring(status)))
	end
end)
