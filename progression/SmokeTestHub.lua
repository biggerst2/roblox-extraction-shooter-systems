--!strict
-- DEV-ONLY röktest av STATIONEN SOM NAV (quests + workshop + handlargrind), 2026-08-31.
-- Gatat bakom SmokeTests-attributet, mock-store, rör aldrig spelarens kropp.
-- (Diskkopia av ServerScriptService.Boot.SmokeTestHub — Studio är sanningen.)

local Players = game:GetService("Players")
local SSS = game:GetService("ServerScriptService")
local RS = game:GetService("ReplicatedStorage")

local EnvConfig = require(SSS.Core.EnvConfig)
if not EnvConfig.useMock then
	return
end
if workspace:GetAttribute("SmokeTests") ~= true then
	return
end

local Items = require(RS.Shared.Config.Items)
local Quests = require(RS.Shared.Config.Quests)
local Recipes = require(RS.Shared.Config.Recipes)
local PlayerDataService = require(SSS.Data.PlayerDataService)
local InventoryService = require(SSS.Data.InventoryService)
local EconomyService = require(SSS.Data.EconomyService)
local WorkshopService = require(SSS.Data.WorkshopService)
local QuestService = require(SSS.Raid.QuestService)
local ProgressionService = require(SSS.Raid.ProgressionService)

local KNOWN_OBJECTIVES = { extract = true, bot_kill = true, player_kill = true }

local function runFor(player: Player)
	-- SEKVENSERING (08-31): vänta ut BÅDE kärn-SmokeTest (exakta belopp på mockprofilen)
	-- och SmokeTestEconomy (båda rör scrap_metal-stacken — de racear annars varandra).
	for _ = 1, 120 do
		if workspace:GetAttribute("SmokeCoreDone") and workspace:GetAttribute("SmokeEconomyDone") then
			break
		end
		task.wait(0.5)
	end
	local pass, fail = 0, 0
	local function check(name: string, cond: boolean, detail: string?)
		if cond then
			pass += 1
		else
			fail += 1
			warn(("[SmokeTestHub] FAIL %s %s"):format(name, detail or ""))
		end
	end

	-- ============ DEL 1: KONFIGURATIONENS INVARIANTER ============
	local badDefs, badReq, badObj = 0, 0, 0
	for _, q in Quests.CHAIN do
		if not KNOWN_OBJECTIVES[q.objective.type] then
			badObj += 1
		end
		if q.reward and q.reward.items then
			for _, it in q.reward.items do
				if not Items.byId[it.def] then
					badDefs += 1
				end
			end
		end
		if q.requires and q.requires.quest and not Quests.byId[q.requires.quest] then
			badReq += 1
		end
	end
	for _, d in Quests.DAILIES do
		if not KNOWN_OBJECTIVES[d.objective.type] then
			badObj += 1
		end
	end
	check("quest_defs_giltiga", badDefs == 0 and badReq == 0 and badObj == 0,
		("defs %d, req %d, obj %d"):format(badDefs, badReq, badObj))

	-- Receptekonomiregeln: sälj(insats) < sälj(produkt) < köp(insats) för VARJE rad.
	local badEcon = {}
	for _, r in Recipes.LIST do
		local sellIn, buyIn = 0, 0
		for _, ing in r.inputs do
			local d = Items.byId[ing.def]
			if not (d and d.stackable) then
				table.insert(badEcon, r.id .. ":ej_stackbar_insats")
			end
			sellIn += EconomyService.sellPriceOf(ing.def) * ing.qty
			buyIn += EconomyService.buyPriceOf(ing.def) * ing.qty
		end
		local sellOut = EconomyService.sellPriceOf(r.output.def) * r.output.qty
		if not (sellIn < sellOut and sellOut < buyIn) then
			table.insert(badEcon, r.id)
		end
	end
	check("recept_ekonomi", #badEcon == 0, table.concat(badEcon, ","))

	-- ============ DEL 2: PROFILFLÖDET ============
	local profile
	for _ = 1, 100 do
		profile = PlayerDataService.get(player)
		if profile then
			break
		end
		task.wait(0.2)
	end
	if not profile then
		warn("[SmokeTestHub] FAIL: profil laddades aldrig")
		return
	end
	local data = profile.Data

	-- handlargrinden STÄNGD innan två quests är klara (färsk profil)
	local doneAtStart = 0
	for _ in data.quests.completed do
		doneAtStart += 1
	end
	local gateOpen = ProgressionService.gate(player, "vendor_unlock_quest")
	check("vendorgrind_speglar_quests", gateOpen == (doneAtStart >= 2),
		(("open=%s done=%d"):format(tostring(gateOpen), doneAtStart)))

	-- aktivering: första questen tänds av sig själv
	QuestService.ensureActive(data)
	check("forsta_questen_aktiv", data.quests.active.q_first_haul == true or data.quests.completed.q_first_haul ~= nil)

	-- extrakt-event => q_first_haul betalas (idempotent även om testet körts förr)
	local softBefore = data.currency.soft
	local wasDone = data.quests.completed.q_first_haul ~= nil
	QuestService.noteEventData(profile, player.UserId, "extract", 1)
	check("q1_klar_efter_extrakt", data.quests.completed.q_first_haul ~= nil)
	if not wasDone then
		check("q1_betalade_soft", data.currency.soft == softBefore + 200,
			tostring(data.currency.soft - softBefore))
		check("kedjan_last_upp", data.quests.active.q_pest_control == true)
	end

	-- 5 botkills => q_pest_control (om aktiv)
	for _ = 1, 5 do
		QuestService.noteEventData(profile, player.UserId, "bot_kill", 1)
	end
	check("q2_klar_efter_kills", data.quests.completed.q_pest_control ~= nil)
	check("vendorgrind_oppen_efter_2", (ProgressionService.gate(player, "vendor_unlock_quest")) == true)

	-- dagliga: båda räknade/klara
	check("daglig_extrakt", data.daily.tasks.d_extract ~= nil)
	check("daglig_bots", data.daily.tasks.d_bots ~= nil)

	-- ============ DEL 3: WORKSHOP ============
	-- RELATIVA asserts: kärn-/economy-testerna kan ha lämnat material i stashen
	-- (nollbaslinjen var 08-31-felet).
	local scrapBase = data.stash.stacks.scrap_metal or 0
	local wireBase = data.stash.stacks.wire_bundle or 0
	InventoryService.addStack(data, "scrap_metal", 2)
	InventoryService.addStack(data, "wire_bundle", 1)
	local ammoBefore = data.stash.stacks.ammo_rifle or 0
	local ok, err, made = WorkshopService.craft(player, "r_ammo_rifle", 1)
	check("craft_ok", ok == true, tostring(err))
	check("craft_output", made == 40 and (data.stash.stacks.ammo_rifle or 0) == ammoBefore + 40,
		tostring(made))
	check("craft_at_materialen", (data.stash.stacks.scrap_metal or 0) == scrapBase
		and (data.stash.stacks.wire_bundle or 0) == wireBase,
		tostring(data.stash.stacks.scrap_metal) .. "/" .. tostring(data.stash.stacks.wire_bundle))
	local ok2, err2 = WorkshopService.craft(player, "r_ammo_rifle", 1)
	check("craft_utan_material_avvisas", ok2 == false and err2 == "missing_materials", tostring(err2))
	local ok3, err3 = WorkshopService.craft(player, "finns_inte", 1)
	check("okant_recept_avvisas", ok3 == false and err3 == "unknown_recipe", tostring(err3))
	-- forensik
	local crafts = 0
	for _, row in data.ledger_tail do
		if row.k == "craft" then
			crafts += 1
		end
	end
	check("ledger_craft", crafts >= 1, tostring(crafts))

	print(("[SmokeTestHub] KLART: %d PASS, %d FAIL"):format(pass, fail))
end

Players.PlayerAdded:Connect(function(p)
	task.spawn(runFor, p)
end)
for _, p in Players:GetPlayers() do
	task.spawn(runFor, p)
end
