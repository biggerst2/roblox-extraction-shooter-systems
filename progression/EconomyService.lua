--!strict
-- FAS 1 EKONOMI (08-31): handel + reparation. DEN ENDA DEBITERAREN av currency.soft.
--
-- PRISSEMANTIK (låst här, härledd ur Economy.lua:s spread-kommentar):
--   * Economy.vendorSellPrice = handlarens FÖRSÄLJNINGSPRIS (spelaren KÖPER för detta).
--   * Economy.vendorBuyPrice  = handlarens INKÖPSPRIS (spelaren SÄLJER för detta, 60 % av sälj;
--     0 över WORLD_MAX_TIER_LIVE => T3+ är loot-only åt BÅDA hållen).
--   Känd skönhetsfläck: ItemP.value/stash-worth i UI:t visar vendorSellPrice — optimistiskt
--   mot vad man faktiskt får vid sälj. Flaggad, inte ändrad (UI-beslut, inte service-beslut).
--
-- VARFÖR INTE GrantService: en handel är ett SYNKRONT BYTE (föremål ut + scrip in i samma
-- serverframe), utan retry-väg och utan oföränderlig identitet för stack-delar — samma
-- resonemang som bankad kill-XP (ProgressionService). Räknare/slump i grant-nycklar är
-- förbjudna. All forensik går ändå genom LedgerService.record ("sell"/"buy"/"repair").
-- Kill switches respekteras: all_writes, econ.
--
-- Muteringsdisciplin: stash-skrivningar går via InventoryService (enda stash-skrivaren);
-- currency.soft skrivs HÄR (kredit och debet) — GrantService krediterar också (settle osv).

local RS = game:GetService("ReplicatedStorage")
local SSS = game:GetService("ServerScriptService")

local Items = require(RS.Shared.Config.Items)
local Economy = require(RS.Shared.Config.Economy)
local ConfigService = require(SSS.Core.ConfigService)
local PlayerDataService = require(SSS.Data.PlayerDataService)
local InventoryService = require(SSS.Data.InventoryService)
local LedgerService = require(SSS.Data.LedgerService)

local EconomyService = {}

local MAX_QTY = 999 -- absurdvakt per anrop; riktiga begränsningar är pengar/stackar

local function killed(): boolean
	return ConfigService.isKilled("all_writes") or ConfigService.isKilled("econ")
end

local function dataFor(player: Player): (any?, string?)
	if killed() then
		return nil, "econ_disabled"
	end
	local data = PlayerDataService.getData(player)
	if not data then
		return nil, "not_ready"
	end
	return data, nil
end

-- ================================ PRISER ====================================
function EconomyService.buyPriceOf(defId: string): number
	local def = Items.byId[defId]
	if not def then
		return 0
	end
	if (def.tier or 1) > Economy.VENDOR_SELLS_MAX_TIER then
		return 0 -- handlaren SÄLJER max T2 (policy i Economy.lua)
	end
	local hooked = false
	for _, h in (def.demand_hooks or {}) do
		if h == "vendor" then
			hooked = true
			break
		end
	end
	if not hooked then
		return 0
	end
	return Economy.vendorSellPrice(def.base_value, def.tier)
end

function EconomyService.sellPriceOf(defId: string): number
	local def = Items.byId[defId]
	if not def then
		return 0
	end
	return Economy.vendorBuyPrice(def.base_value, def.tier)
end

-- =============================== SÄLJ =======================================
-- Instansföremål (GUID). Vägrar: i raid, utrustad i loadout.
function EconomyService.sellItem(player: Player, guid: string): (boolean, string?, number)
	local data, err = dataFor(player)
	if not data then
		return false, err, 0
	end
	local item = data.stash.items[guid]
	if not item then
		return false, "not_found", 0
	end
	if item.in_raid ~= "" then
		return false, "in_raid", 0
	end
	if data.loadout.primary == guid or data.loadout.body == guid then
		return false, "equipped", 0
	end
	local price = EconomyService.sellPriceOf(item.def)
	if price <= 0 then
		return false, "vendor_declines", 0
	end
	InventoryService.destroy(data, guid, "sold")
	data.currency.soft += price
	LedgerService.record(data, "sell", { def = item.def, uid = guid, soft = price })
	return true, nil, price
end

-- Stackbara (defId + antal).
function EconomyService.sellStack(player: Player, defId: string, qty: number): (boolean, string?, number)
	local data, err = dataFor(player)
	if not data then
		return false, err, 0
	end
	qty = math.floor(qty)
	if qty < 1 or qty > MAX_QTY then
		return false, "bad_qty", 0
	end
	local unit = EconomyService.sellPriceOf(defId)
	if unit <= 0 then
		return false, "vendor_declines", 0
	end
	if not InventoryService.removeStack(data, defId, qty) then
		return false, "not_enough", 0
	end
	local price = unit * qty
	data.currency.soft += price
	LedgerService.record(data, "sell", { def = defId, qty = qty, soft = price })
	return true, nil, price
end

-- ================================ KÖP =======================================
function EconomyService.buy(player: Player, defId: string, qty: number): (boolean, string?, number)
	local data, err = dataFor(player)
	if not data then
		return false, err, 0
	end
	qty = math.floor(qty)
	if qty < 1 or qty > MAX_QTY then
		return false, "bad_qty", 0
	end
	local def = Items.byId[defId]
	if not def then
		return false, "unknown_def", 0
	end
	if not def.stackable and qty ~= 1 then
		return false, "bad_qty", 0 -- instansföremål köps ett i taget (eget GUID per köp)
	end
	local unit = EconomyService.buyPriceOf(defId)
	if unit <= 0 then
		return false, "not_stocked", 0
	end
	local cost = unit * qty
	if (data.currency.soft or 0) < cost then
		return false, "no_funds", 0
	end
	-- DEBET FÖRE LEVERANS, leverans i samma frame (ingen yield emellan = atomärt nog).
	data.currency.soft -= cost
	if def.stackable then
		InventoryService.addStack(data, defId, qty)
	else
		local id, cerr = InventoryService.createInstance(data, { def = defId }, "vendor_buy", nil)
		if not id then
			data.currency.soft += cost -- full stash: pengarna tillbaka, ingen leverans
			return false, cerr or "stash_full", 0
		end
	end
	LedgerService.record(data, "buy", { def = defId, qty = qty, soft = -cost })
	LedgerService.bumpAggregate("items_created", qty)
	return true, nil, cost
end

-- ============================= REPARATION ===================================
-- Endast pansar (REPAIR_COST_PCT är per pansarklass). Kostnad skalar med saknad
-- hållbarhet; AC4 repareras aldrig över AC4_MAX_REPAIR (toppsänkan, se Economy.lua).
function EconomyService.repairQuote(defId: string, dur: number): (number, number)
	local def = Items.byId[defId]
	local armor = def and Items.armorOf(defId)
	if not (def and armor) then
		return 0, dur
	end
	local maxDur = def.durability_max or 100
	local target = maxDur
	if armor.ac >= 4 then
		target = math.floor(maxDur * Economy.AC4_MAX_REPAIR + 0.5)
	end
	if dur >= target then
		return 0, dur
	end
	local pct = Economy.REPAIR_COST_PCT[math.clamp(armor.ac, 1, 4)] or 0.10
	local missing = (target - dur) / maxDur
	local cost = math.max(1, math.ceil(def.base_value * pct * missing))
	return cost, target
end

function EconomyService.repair(player: Player, guid: string): (boolean, string?, number)
	local data, err = dataFor(player)
	if not data then
		return false, err, 0
	end
	local item = data.stash.items[guid]
	if not item then
		return false, "not_found", 0
	end
	if item.in_raid ~= "" then
		return false, "in_raid", 0
	end
	local cost, target = EconomyService.repairQuote(item.def, item.dur or 0)
	if cost <= 0 then
		return false, "nothing_to_repair", 0
	end
	if (data.currency.soft or 0) < cost then
		return false, "no_funds", 0
	end
	data.currency.soft -= cost
	item.dur = target
	LedgerService.record(data, "repair", { def = item.def, uid = guid, soft = -cost, dur = target })
	return true, nil, cost
end

function EconomyService.balance(player: Player): number
	local data = PlayerDataService.getData(player)
	return data and (data.currency.soft or 0) or 0
end

return EconomyService
