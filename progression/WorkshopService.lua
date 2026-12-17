--!strict
-- WORKSHOP (08-31): tillverkning ur Config.Recipes. Reparation bor i EconomyService
-- (REPAIR_COST_PCT); här bor bara craft. Uppgradering = framtida recept-rader.
--
-- Disciplin: stash-mutation ENDAST via InventoryService; allt-eller-inget per craft
-- (kolla ALLA insatser först, ta sedan; full stash på icke-stackbar produkt rullar
-- tillbaka insatserna). Forensik: LedgerService.record("craft").

local RS = game:GetService("ReplicatedStorage")
local SSS = game:GetService("ServerScriptService")

local Items = require(RS.Shared.Config.Items)
local Recipes = require(RS.Shared.Config.Recipes)
local ConfigService = require(SSS.Core.ConfigService)
local PlayerDataService = require(SSS.Data.PlayerDataService)
local InventoryService = require(SSS.Data.InventoryService)
local LedgerService = require(SSS.Data.LedgerService)

local WorkshopService = {}

local MAX_TIMES = 20 -- per anrop; klienten får loopa om den vill crafta mer

function WorkshopService.craft(player: Player, recipeId: string, times: number?): (boolean, string?, number)
	if ConfigService.isKilled("all_writes") or ConfigService.isKilled("econ") then
		return false, "econ_disabled", 0
	end
	local data = PlayerDataService.getData(player)
	if not data then
		return false, "not_ready", 0
	end
	local r = Recipes.byId[recipeId]
	if not r then
		return false, "unknown_recipe", 0
	end
	local n = math.clamp(math.floor(times or 1), 1, MAX_TIMES)
	-- allt-eller-inget: verifiera hela kostnaden först
	for _, ing in r.inputs do
		if (data.stash.stacks[ing.def] or 0) < ing.qty * n then
			return false, "missing_materials", 0
		end
	end
	for _, ing in r.inputs do
		InventoryService.removeStack(data, ing.def, ing.qty * n)
	end
	local outDef = Items.byId[r.output.def]
	local made = r.output.qty * n
	if outDef and outDef.stackable then
		InventoryService.addStack(data, r.output.def, made)
	else
		local delivered = 0
		for _ = 1, made do
			local id = InventoryService.createInstance(data, { def = r.output.def }, "craft", nil)
			if id then
				delivered += 1
			else
				break -- full stash
			end
		end
		if delivered < made then
			-- rulla tillbaka det olevererade (hela craftar, aldrig halva recept)
			local undone = made - delivered
			local wholeUndone = math.floor(undone / r.output.qty)
			if wholeUndone > 0 then
				for _, ing in r.inputs do
					InventoryService.addStack(data, ing.def, ing.qty * wholeUndone)
				end
				made -= wholeUndone * r.output.qty
				n -= wholeUndone
			end
			if delivered == 0 then
				return false, "stash_full", 0
			end
		end
	end
	LedgerService.record(data, "craft", { recipe = recipeId, times = n, out = r.output.def, qty = made })
	LedgerService.bumpAggregate("items_created", made)
	return true, nil, made
end

return WorkshopService
