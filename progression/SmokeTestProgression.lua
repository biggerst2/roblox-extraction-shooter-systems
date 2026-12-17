--!strict
-- DEV-ONLY röktest av VÄRDE/RARITET (ValueModel) + XP/NIVÅ (ProgressionService), 2026-08-31.
-- Samma mönster som SmokeTest: Studio-mock, gatat bakom workspace-attributet SmokeTests,
-- skriker högt vid fel. Rör INTE spelarens kropp (ingen teleport, ingen död).
--
-- Ordningen spelar roll: SmokeTest kör sina fyra raider på SAMMA profil. Vi väntar ut den
-- (raid.active == false, bounded 25 s) innan vi startar vår egen raid, annars krockar
-- raid_already_active och båda testerna ljuger.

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
local Progression = require(RS.Shared.Config.Progression)
local Enums = require(RS.Shared.Enums)
local PlayerDataService = require(SSS.Data.PlayerDataService)
local RaidEntryService = require(SSS.Raid.RaidEntryService)
local RaidExitService = require(SSS.Raid.RaidExitService)
local ProgressionService = require(SSS.Raid.ProgressionService)

local VM = (Items :: any).ValueModel

local function runFor(player: Player)
	local pass, fail = 0, 0
	local function check(name: string, cond: boolean, detail: string?)
		if cond then
			pass += 1
		else
			fail += 1
			warn(("[SmokeTestProgression] FAIL %s %s"):format(name, detail or ""))
		end
	end

	-- ================= DEL 1: VÄRDE & RARITET (rena invarianter) =================
	check("valuemodel_exists", VM ~= nil)
	if VM then
		local badValue, badTier, lostAuthored = 0, 0, 0
		for _, d in Items.defs do
			if type(d.base_value) ~= "number" or d.base_value < 1 then
				badValue += 1
			end
			if type(d.tier) ~= "number" or d.tier < 1 or d.tier > 4 then
				badTier += 1
			end
			if d.authored_value == nil then
				lostAuthored += 1
			end
		end
		check("alla_har_varde", badValue == 0, tostring(badValue) .. " defs utan giltigt base_value")
		check("alla_har_tier", badTier == 0, tostring(badTier) .. " defs utan giltig tier")
		check("originaltal_bevarade", lostAuthored == 0, tostring(lostAuthored) .. " defs saknar authored_value")

		-- tier MÅSTE följa value för allt utom ammo (som tieras på penetration)
		local tierMismatch = {}
		for _, d in Items.defs do
			if d.category ~= "ammo" then
				local expect = VM.tierOf(d, d.base_value)
				if expect ~= d.tier then
					table.insert(tierMismatch, d.id)
				end
			end
		end
		check("tier_foljer_varde", #tierMismatch == 0, table.concat(tierMismatch, ","))

		-- idempotens: en andra apply får inte flytta ett enda tal
		local before = {}
		for _, d in Items.defs do
			before[d.id] = d.base_value * 10 + d.tier
		end
		VM.apply(Items.defs)
		local drift = 0
		for _, d in Items.defs do
			if before[d.id] ~= d.base_value * 10 + d.tier then
				drift += 1
			end
		end
		check("apply_idempotent", drift == 0, tostring(drift) .. " defs flyttade sig vid omkorning")

		-- samma stats => samma pris. Det var precis det som INTE gällde förut:
		-- pack_tactical och pack_bargningsok har identisk container (5x6) men låg på 2900 vs 4200.
		local a, b = Items.byId.pack_tactical, Items.byId.pack_bargningsok
		if a and b then
			check("identiska_stats_samma_pris", a.base_value == b.base_value,
				("%d vs %d"):format(a.base_value, b.base_value))
		end

		-- spawn-vikt: dyrare föremål MÅSTE vara sällsyntare inom samma kategori
		local w1 = VM.spawnWeight(Items.byId.honey_badger)
		local w2 = VM.spawnWeight(Items.byId.navy_colt)
		check("dyrt_ar_sallsyntare", w1 < w2, ("honey_badger %.3f vs navy_colt %.3f"):format(w1, w2))

		-- rollWeighted får aldrig returnera nil för en icke-tom pool
		check("rollweighted_svarar", VM.rollWeighted(Items.byId, { "bandage", "akm" }) ~= nil)
	end

	-- ================= DEL 2: XP & NIVÅ =================
	local profile
	for _ = 1, 100 do
		profile = PlayerDataService.get(player)
		if profile then
			break
		end
		task.wait(0.2)
	end
	if not profile then
		warn("[SmokeTestProgression] FAIL: profil laddades aldrig")
		return
	end
	local data = profile.Data

	-- Nivåstegen: EN stege, inga egna trösklar någon annanstans
	check("xpForLevel_matchar_config", ProgressionService.xpForLevel(4) == Progression.xpForLevel(4))
	check("totalXpTo_summerar", ProgressionService.totalXpTo(4)
		== Progression.xpForLevel(1) + Progression.xpForLevel(2) + Progression.xpForLevel(3))

	-- Grindarna: både nivå- och quest-varianten svarar (de lästes av INGEN förut)
	local okMap2, needMap2 = ProgressionService.gate(player, "map2_level")
	check("gate_map2_svarar", type(okMap2) == "boolean" and needMap2 == Progression.GATES.map2_level,
		tostring(needMap2))
	local _, needVendor = ProgressionService.gate(player, "vendor_unlock_quest")
	check("gate_quest_svarar", needVendor == Progression.GATES.vendor_unlock_quest, tostring(needVendor))
	check("okand_grind_ar_oppen", (ProgressionService.gate(player, "finns_inte")) == true)

	-- Bankning
	ProgressionService.consumeRaidXp(player.UserId) -- nolla först
	local got = ProgressionService.addRaidXp(player, "bot_kill")
	check("bankar_bot_kill", got == Progression.XP.bot_kill, tostring(got))
	check("okand_kalla_ger_noll", ProgressionService.addRaidXp(player, "finns_inte") == 0)
	check("pending_speglar_banken", ProgressionService.pendingXp(player.UserId) == Progression.XP.bot_kill,
		tostring(ProgressionService.pendingXp(player.UserId)))

	-- Kill-dedupe: DownService.damage returnerar "killed" för VARJE extra kula i ett lik
	local dummyChar = Instance.new("Model")
	local hum = Instance.new("Humanoid")
	hum.Parent = dummyChar
	local first = ProgressionService.awardKill(player, hum)
	local second = ProgressionService.awardKill(player, hum)
	check("kill_krediteras", first == Progression.XP.bot_kill, tostring(first))
	check("kill_dedupas", second == 0, tostring(second) .. " (dubbelbetalning!)")
	dummyChar:Destroy()

	-- Dagens första extrakt: en gång per UTC-dygn
	local mock = { daily = { day_key = "", tasks = {}, first_extract_claimed = false } }
	check("first_extract_en_gang",
		ProgressionService.claimFirstExtractOfDay(mock) == Progression.XP.first_extract_of_day
		and ProgressionService.claimFirstExtractOfDay(mock) == 0)

	-- ===== Utbetalningen: bankad XP MÅSTE landa i settle-granten =====
	-- Vänta ut SmokeTests raider (bounded) så vi inte krockar på raid_already_active.
	local waited = 0
	while data.raid.active and waited < 25 do
		task.wait(0.5)
		waited += 0.5
	end
	if data.raid.active then
		warn("[SmokeTestProgression] HOPPAR OVER settle-testet: en raid var aktiv i 25 s")
	else
		local function totalXp(): number
			return ProgressionService.totalXpTo(data.progression.level) + data.progression.xp
		end
		ProgressionService.consumeRaidXp(player.UserId)
		local banked = 0
		banked += ProgressionService.addRaidXp(player, "bot_kill")
		banked += ProgressionService.addRaidXp(player, "player_kill")
		local xpBefore = totalXp()
		local capRoom = math.huge
		local ok = RaidEntryService.commit(profile, player.UserId, "r_prog_smoke", "sorting_yards", {}, {})
		check("prog_entry_ok", ok == true)
		local status = RaidExitService.finalize(profile, player.UserId, Enums.RaidOutcome.DIED)
		check("prog_death_settled", status == "settled", status)
		local delta = totalXp() - xpBefore
		local expect = Progression.XP.death_run + banked
		check("bankad_xp_betalas_vid_dod", delta == expect,
			("fick %d, vantade %d (death_run %d + bankat %d); dagens xp_granted %d")
				:format(delta, expect, Progression.XP.death_run, banked, data.caps.xp_granted))
		check("banken_ar_tom_efter_settle", ProgressionService.pendingXp(player.UserId) == 0,
			tostring(ProgressionService.pendingXp(player.UserId)))
		local _ = capRoom
	end

	print(("[SmokeTestProgression] KLART: %d PASS, %d FAIL"):format(pass, fail))
end

Players.PlayerAdded:Connect(function(p)
	task.spawn(runFor, p)
end)
for _, p in Players:GetPlayers() do
	task.spawn(runFor, p)
end
