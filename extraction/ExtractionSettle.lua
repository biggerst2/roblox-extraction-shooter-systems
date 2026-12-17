--!strict
-- ExtractionSettle (2026-08-28)
-- ModuleScript. Lagg i ServerScriptService.Raid. Namn: "ExtractionSettle".
--
-- DEN enda platsen dar en lyckad extraktion gors PERMANENT. Foddes ur en bugg:
-- kartans enda extraction point (raketbunkern vid kyrkan) korde sin egen cykel och
-- flyttade spelaren till lobbyn, men INGEN settlade raiden. Looten forsvann, XP uteblev
-- och raid.outcome stod kvar som aktiv. ExtractionRunner (tagg "ExtractZone") agde den
-- logiken, men ingen del i Workspace bar den taggen -- den koden var dod.
--
-- Nu tratter bada vagarna hit:
--   * ExtractionSettleBridge  -- raketcykeln (ServerStorage.ExtractionSignals.PlayerExtracted)
--   * Raid.ExtractionRunner   -- hall-i-zon-varianten, om nagon karta taggar "ExtractZone"
--
-- teleport ar valfri MED FLIT. Raketvagen flyttas redan av ExtractionLobbyAdapter, och
-- tva system som skriver samma karaktars position slass om den i flera sekunder.

local SSS = game:GetService("ServerScriptService")
local RS = game:GetService("ReplicatedStorage")

local PlayerDataService = require(SSS.Data.PlayerDataService)
local RaidExitService = require(SSS.Raid.RaidExitService)
local RaidInventoryService = require(SSS.Raid.RaidInventoryService)
local ConsumedTracker = require(SSS.Raid.ConsumedTracker)
local Telemetry = require(SSS.Core.Telemetry)
local Enums = require(RS.Shared.Enums)
local Items = require(RS.Shared.Config.Items)
local Progression = require(RS.Shared.Config.Progression)

local ExtractionSettle = {}

export type Opts = {
	teleport: CFrame?, -- satt bara nar INGEN annan flyttar spelaren
	source: string?,   -- hamnar i telemetrin sa vi ser vilken vag som anvands
}

local function isStackable(defId: string): boolean
	local def = Items.byId[defId]
	return def ~= nil and def.stackable == true
end

-- Returnerar samma strangar som RaidExitService.finalize, plus "no_profile" / "not_in_raid".
function ExtractionSettle.settle(player: Player, opts: Opts?): string
	local o = opts or {}

	local profile = PlayerDataService.get(player)
	if not profile then
		return "no_profile"
	end
	if not profile.Data.raid.active then
		return "not_in_raid"
	end

	local lootItems, lootStacks = RaidInventoryService.toGrantParts(player, isStackable)

	local status = RaidExitService.finalize(profile, player.UserId, Enums.RaidOutcome.EXTRACTED, {
		loot = lootItems,
		lootStacks = lootStacks,
		consumed = ConsumedTracker.takeAll(player), -- brought - consumed aterlamnas
		xpBase = Progression.XP.extract,
	})
	if status ~= "settled" then
		return status
	end

	RaidInventoryService.clear(player)
	player:SetAttribute("InRaid", nil)
	player:SetAttribute("ExtractProgress", nil)
	Telemetry.forPlayer(player):emit("extract_complete", { source = o.source or "unknown" })

	if o.teleport then
		local char = player.Character
		if char then
			player:SetAttribute("MoveGrace", os.clock() + 4)
			local model = char :: Model
			model:PivotTo(o.teleport)
		end
	end

	return "settled"
end

return ExtractionSettle
