--!strict
-- DEV-ONLY röktest av FAS 1-EKONOMIN (LootTables + EconomyService), 2026-08-31.
-- Samma mönster som SmokeTestProgression: Studio-mock, gatat bakom SmokeTests-attributet,
-- rör aldrig spelarens kropp. Muterar profilen (mock) — körs ALDRIG mot riktiga datastores.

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
local LootTables = require(RS.Shared.Config.LootTables)
local PlayerDataService = require(SSS.Data.PlayerDataService)
local InventoryService = require(SSS.Data.InventoryService)
local EconomyService = require(SSS.Data.EconomyService)

local function runFor(player: Player)
	-- SEKVENSERING (08-31): kärn-SmokeTest asserterar EXAKTA belopp på samma mockprofil
	-- (bandage==1, soft==400). Vänta ut den (bounded 60 s) innan vi muterar något.
	for _ = 1, 120 do
		if workspace:GetAttribute("SmokeCoreDone") then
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
			warn(("[SmokeTestEconomy] FAIL %s %s"):format(name, detail or ""))
		end
	end

	-- ================= DEL 1: LOOTTABELLERNA (rena invarianter) =================
	local R = Random.new(20260831)
	local bad, total = 0, 0
	for _ = 1, 200 do
		for _, e in LootTables.roll("t1_scrapyard", "default", "crate", R) do
			total += 1
			local d = Items.byId[e.def]
			if not (d and d.key and e.qty >= 1) then
				bad += 1
			end
		end
	end
	check("rull_ger_giltiga_defs", bad == 0 and total > 0, ("%d ogiltiga av %d"):format(bad, total))

	-- supply får aldrig innehålla vapen/plagg (ingen prisrulle i specen)
	local supplyPrizes = 0
	for _ = 1, 100 do
		for _, e in LootTables.roll("t1_scrapyard", "default", "supply", R) do
			local d = Items.byId[e.def]
			if d and (d.category == "weapon" or d.equip ~= nil) then
				supplyPrizes += 1
			end
		end
	end
	check("supply_utan_priser", supplyPrizes == 0, tostring(supplyPrizes))

	-- tier-ratten: T1-priser MASTE falla oftare an T4 (55 vs 3 i specen)
	local dist = LootTables.debugDistribution("t1_scrapyard", "default", "crate", 4000)
	check("tierband_faller_ratt", dist.prizeByTier[1] > dist.prizeByTier[4] * 5,
		("T1 %d vs T4 %d"):format(dist.prizeByTier[1], dist.prizeByTier[4]))

	-- zonuppslag: spawngården träffas, utanför ger default
	check("zon_spawn", LootTables.zoneAt("t1_scrapyard", Vector3.new(4024, 95, 544)) == "spawn_yard")
	check("zon_default", LootTables.zoneAt("t1_scrapyard", Vector3.new(3000, 95, 0)) == "default")
	check("formap", LootTables.forMap("sorting_yards") == "t1_scrapyard")

	-- ================= DEL 2: HANDELN (riktig profil, mock-store) =================
	local profile
	for _ = 1, 100 do
		profile = PlayerDataService.get(player)
		if profile then
			break
		end
		task.wait(0.2)
	end
	if not profile then
		warn("[SmokeTestEconomy] FAIL: profil laddades aldrig")
		return
	end
	local data = profile.Data

	-- sälj stack: +pris, det VI lade in är borta (RELATIVT: kärntestets extraktloot
	-- lämnar 1 scrap i stashen — en nollbaslinje här var 08-31-felet)
	local scrapBase = data.stash.stacks.scrap_metal or 0
	InventoryService.addStack(data, "scrap_metal", 5)
	local soft0 = data.currency.soft
	local unit = EconomyService.sellPriceOf("scrap_metal")
	local ok, err, credited = EconomyService.sellStack(player, "scrap_metal", 5)
	check("sell_stack_ok", ok == true, tostring(err))
	check("sell_stack_pris", credited == unit * 5, tostring(credited))
	check("sell_stack_soft", data.currency.soft == soft0 + unit * 5)
	check("sell_stack_borta", (data.stash.stacks.scrap_metal or 0) == scrapBase,
		tostring(data.stash.stacks.scrap_metal))

	-- sälj mer än man har (999 = alltid över, oavsett baslinje)
	local ok2, err2 = EconomyService.sellStack(player, "scrap_metal", 999)
	check("sell_for_mycket_avvisas", ok2 == false and err2 == "not_enough", tostring(err2))

	-- köp stackbart: -pris, stacken inne
	local buyUnit = EconomyService.buyPriceOf("bandage")
	local softB = data.currency.soft
	if softB < buyUnit * 2 then
		data.currency.soft = buyUnit * 2 + 100 -- mock: se till att köpet kan testas
		softB = data.currency.soft
	end
	local bandB = data.stash.stacks.bandage or 0
	local ok3, err3, cost3 = EconomyService.buy(player, "bandage", 2)
	check("buy_ok", ok3 == true, tostring(err3))
	check("buy_kostnad", cost3 == buyUnit * 2 and data.currency.soft == softB - buyUnit * 2)
	check("buy_levererad", (data.stash.stacks.bandage or 0) == bandB + 2)

	-- T3+ är loot-only åt båda hållen
	local ok4, err4 = EconomyService.buy(player, "akm", 1)
	check("buy_t3_avvisas", ok4 == false and err4 == "not_stocked", tostring(err4))

	-- utan pengar
	local saved = data.currency.soft
	data.currency.soft = 0
	local ok5, err5 = EconomyService.buy(player, "bandage", 1)
	check("buy_utan_pengar", ok5 == false and err5 == "no_funds", tostring(err5))
	data.currency.soft = saved

	-- sälj instansföremål: skapas, säljs, borta ur stash
	local guid = InventoryService.createInstance(data, { def = "vest_ac1" }, "ops", nil)
	check("instans_skapad", type(guid) == "string" and guid ~= "stack", tostring(guid))
	if type(guid) == "string" and guid ~= "stack" then
		-- utrustad => vägras
		data.loadout.body = guid
		local ok6, err6 = EconomyService.sellItem(player, guid)
		check("sell_utrustad_avvisas", ok6 == false and err6 == "equipped", tostring(err6))
		data.loadout.body = ""
		local softC = data.currency.soft
		local ok7, err7, credited7 = EconomyService.sellItem(player, guid)
		check("sell_item_ok", ok7 == true, tostring(err7))
		check("sell_item_soft", data.currency.soft == softC + credited7 and credited7 > 0)
		check("sell_item_borta", data.stash.items[guid] == nil)
	end

	-- reparation: vest på 40/100 => target 100, kostnad enligt offert
	local rg = InventoryService.createInstance(data, { def = "vest_ac1", dur = 40 }, "ops", nil)
	if type(rg) == "string" and rg ~= "stack" then
		local quote = EconomyService.repairQuote("vest_ac1", 40)
		local softD = data.currency.soft
		if softD < quote then
			data.currency.soft = quote + 50
			softD = data.currency.soft
		end
		local ok8, err8, cost8 = EconomyService.repair(player, rg)
		check("repair_ok", ok8 == true, tostring(err8))
		check("repair_kostnad", cost8 == quote and data.currency.soft == softD - quote)
		check("repair_dur", data.stash.items[rg].dur == 100, tostring(data.stash.items[rg].dur))
		InventoryService.destroy(data, rg, "smoke_cleanup")
	end

	-- forensiken: ledger_tail ska ha sell/buy/repair-rader
	local kinds = { sell = 0, buy = 0, repair = 0 }
	for _, row in data.ledger_tail do
		if kinds[row.k] ~= nil then
			kinds[row.k] += 1
		end
	end
	check("ledger_sell", kinds.sell >= 2, tostring(kinds.sell))
	check("ledger_buy", kinds.buy >= 1, tostring(kinds.buy))
	check("ledger_repair", kinds.repair >= 1, tostring(kinds.repair))

	print(("[SmokeTestEconomy] KLART: %d PASS, %d FAIL"):format(pass, fail))
	workspace:SetAttribute("SmokeEconomyDone", true) -- sekvensering: SmokeTestHub väntar på denna
end

Players.PlayerAdded:Connect(function(p)
	task.spawn(runFor, p)
end)
for _, p in Players:GetPlayers() do
	task.spawn(runFor, p)
end
