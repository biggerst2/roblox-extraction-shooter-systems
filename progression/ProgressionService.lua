--!strict
-- PROGRESSIONSERVICE (2026-08-31) — DEN ENDA läsaren av Shared.Config.Progression.
--
-- VARFÖR: Progression.lua hade stegen, XP-källorna och ALLA nivågrindar, men bara två av
-- sju XP-källor delades någonsin ut (extract + death_run, via RaidExitService) och INGEN
-- grind lästes av något system. `bot_kill`, `player_kill`, `quest_complete`, `daily_task`,
-- `first_extract_of_day`, `GATES` och `PROTECTED_KILL_XP` var död konfiguration.
-- Utan XP finns ingen skill tree, ingen prestige, ingen matchmaking, ingen upplåsning.
--
-- ARKITEKTUR — VARFÖR XP BANKAS I RAIDEN I STÄLLET FÖR ATT SKRIVAS PER KILL:
-- GrantService kräver en DETERMINISTISK idempotensnyckel och räknare i nycklar är förbjudna
-- (dupe-vektor). En kill har ingen oföränderlig identitet att bygga en nyckel av. Därför
-- ackumuleras kill-XP i RAM under raiden och betalas ut i den REDAN deterministiska
-- settle-granten `raid:<rid>:<uid>:settle`. Ett DataStore-anrop per raid, inte per kill,
-- och noll nya dupe-vektorer. Quest/daily har äkta oföränderliga nycklar och grantas direkt.
--
-- RETENTION-REGELN ur Progression.lua gäller: XP-baren rör sig ALLTID — även en dödsrun
-- betalar ut det som bankats.

local Players = game:GetService("Players")
local SSS = game:GetService("ServerScriptService")
local RS = game:GetService("ReplicatedStorage")

local Progression = require(RS.Shared.Config.Progression)
local Remotes = require(RS.Shared.Net.Remotes)
local Telemetry = require(SSS.Core.Telemetry)

-- Lat require: PlayerDataService/GrantService drar in halva datalagret. Att kräva dem
-- på toppnivå gör ProgressionService omöjlig att requira från RaidExitService utan cykelrisk.
local function PDS()
	return require(SSS.Data.PlayerDataService)
end
local function Grants()
	return require(SSS.Data.GrantService)
end
local function Saves()
	return require(SSS.Data.SaveQueue)
end

local ProgressionService = {}

-- ============================================================================
-- GRINDAR: Progression.GATES blandar TVÅ sorters krav. Det stod ingenstans.
--   *_level          = nivåkrav (jämförs mot progression.level)
--   *_quest          = antal AVKLARADE quests (jämförs mot #quests.completed)
-- protected_below_level är en TAKgräns (man är skyddad UNDER den), inte ett krav.
-- ============================================================================
ProgressionService.GATE_KIND = ({
	protected_below_level = "below",
	insurance_level = "level",
	map2_level = "level",
	market_level = "level",
	vendor_unlock_quest = "quests",
	stash_unlock_quest = "quests",
} :: { [string]: string })

-- ============================================================================
-- IN-RAID-BANK (RAM). Nycklad på userId, inte Player: RaidExitService.finalize får
-- bara (profile, userId, outcome, opts) — ingen Player-instans.
-- ============================================================================
local pending: { [number]: number } = {}
local pendingBreakdown: { [number]: { [string]: number } } = {}
local lastPushed: { [number]: { level: number, xp: number } } = {}

Players.PlayerAdded:Connect(function(p)
	pending[p.UserId] = 0
	pendingBreakdown[p.UserId] = {}
end)
Players.PlayerRemoving:Connect(function(p)
	pending[p.UserId] = nil
	pendingBreakdown[p.UserId] = nil
	lastPushed[p.UserId] = nil
end)

-- ============================================================================
-- LÄSNING
-- ============================================================================
function ProgressionService.xpForLevel(n: number): number
	return Progression.xpForLevel(n)
end

-- Total XP från nivå 1 till nivå n. Behövs för prestige/matchmaking-band.
function ProgressionService.totalXpTo(n: number): number
	local t = 0
	for i = 1, math.min(n, Progression.MAX_LEVEL) - 1 do
		t += Progression.xpForLevel(i)
	end
	return t
end

function ProgressionService.dataOf(player: Player): any?
	local ok, data = pcall(function()
		return PDS().getData(player)
	end)
	return ok and data or nil
end

function ProgressionService.levelOf(player: Player): number
	local d = ProgressionService.dataOf(player)
	return (d and d.progression and d.progression.level) or 1
end

function ProgressionService.xpOf(player: Player): number
	local d = ProgressionService.dataOf(player)
	return (d and d.progression and d.progression.xp) or 0
end

function ProgressionService.snapshot(player: Player): { [string]: any }
	local lvl = ProgressionService.levelOf(player)
	local xp = ProgressionService.xpOf(player)
	local maxed = lvl >= Progression.MAX_LEVEL
	local need = maxed and 0 or Progression.xpForLevel(lvl)
	return {
		level = lvl,
		xp = xp,
		xpNext = need,
		maxLevel = Progression.MAX_LEVEL,
		pct = (need > 0) and math.clamp(xp / need, 0, 1) or 1,
		pending = pending[player.UserId] or 0,
		protected = ProgressionService.isProtected(player),
	}
end

-- Skyddad spelare: kill på honom ger nästan ingenting (anti-pubstomp, Progression-regeln).
function ProgressionService.isProtected(player: Player): boolean
	return ProgressionService.levelOf(player) < Progression.GATES.protected_below_level
end

-- (tillåtet, kravtal). Okänd grind => öppen + telemetri (tyst öppen grind är en bugg som
-- inte syns; tyst STÄNGD grind låser ute spelare — öppen + larm är rätt fel att göra).
function ProgressionService.gate(player: Player, gateKey: string): (boolean, number)
	local need = Progression.GATES[gateKey]
	if type(need) ~= "number" then
		Telemetry.emit("progression_unknown_gate", { gate = gateKey })
		return true, 0
	end
	local kind = ProgressionService.GATE_KIND[gateKey] or "level"
	if kind == "quests" then
		local d = ProgressionService.dataOf(player)
		local done = 0
		if d and d.quests and d.quests.completed then
			for _ in d.quests.completed do
				done += 1
			end
		end
		return done >= need, need
	elseif kind == "below" then
		return ProgressionService.levelOf(player) >= need, need
	end
	return ProgressionService.levelOf(player) >= need, need
end

-- ============================================================================
-- BANKNING (under raid) — inget DataStore-anrop, ingen ny idempotensnyckel
-- ============================================================================
function ProgressionService.addRaidXp(player: Player, sourceKey: string, amountOverride: number?): number
	local amount = amountOverride or Progression.XP[sourceKey]
	if type(amount) ~= "number" or amount <= 0 then
		Telemetry.emit("progression_unknown_source", { source = sourceKey })
		return 0
	end
	local uid = player.UserId
	pending[uid] = (pending[uid] or 0) + amount
	local b = pendingBreakdown[uid]
	if not b then
		b = {}
		pendingBreakdown[uid] = b
	end
	b[sourceKey] = (b[sourceKey] or 0) + amount
	Remotes.fireClient("xp_gain", player, sourceKey, amount, pending[uid])
	ProgressionService.push(player)
	return amount
end

function ProgressionService.pendingXp(userId: number): number
	return pending[userId] or 0
end

function ProgressionService.pendingDetail(userId: number): { [string]: number }
	return pendingBreakdown[userId] or {}
end

-- Anropas av RaidExitService vid settle. Nollar banken och returnerar summan.
function ProgressionService.consumeRaidXp(userId: number): number
	local n = pending[userId] or 0
	pending[userId] = 0
	pendingBreakdown[userId] = {}
	return n
end

-- ============================================================================
-- KILLS — hela anti-pubstomp-regeln på ETT ställe
-- ============================================================================
-- Returnerar (xp, protectedKill). protectedKill = true betyder ALLTID: ingen loot, ingen
-- quest-credit. Anroparen måste respektera det (det står i Progression.lua som en regel
-- utan implementation; här blir den ett returvärde man inte kan missa).
-- DUBBELBETALNINGSSKÖLD: DownService.damage returnerar "killed" ÄVEN för varje extra kula
-- i en redan död kropp (dess rad 393: `if finishing[char] or hum.Health <= 0 then return "killed"`).
-- En hagelsalva mot ett lik hade annars betalat åtta kills. Svaga nycklar => ingen läcka;
-- respawnade botar får nya Humanoids och krediteras därför igen, som de ska.
local credited = (setmetatable({}, { __mode = "k" }) :: any) :: { [Humanoid]: boolean }

function ProgressionService.awardKill(killer: Player, victimHum: Humanoid): (number, boolean)
	if credited[victimHum] then
		return 0, false
	end
	credited[victimHum] = true
	local vchar = victimHum.Parent
	local victim = (vchar and vchar:IsA("Model")) and Players:GetPlayerFromCharacter(vchar) or nil
	local d = ProgressionService.dataOf(killer)
	if not victim then
		if d then
			d.stats.kills_bot += 1
		end
		return ProgressionService.addRaidXp(killer, "bot_kill"), false
	end
	if victim == killer then
		return 0, false -- självmord ger inget
	end
	if d then
		d.stats.kills_player += 1
	end
	if ProgressionService.isProtected(victim) then
		Telemetry.emit("protected_kill", { user_id = killer.UserId, victim = victim.UserId })
		return ProgressionService.addRaidXp(killer, "protected_kill", Progression.PROTECTED_KILL_XP), true
	end
	return ProgressionService.addRaidXp(killer, "player_kill"), false
end

-- ============================================================================
-- DAGENS FÖRSTA EXTRAKT — engångsbonus per UTC-dygn. Läser daily.first_extract_claimed
-- som redan finns i ProfileTemplate men aldrig sattes av något.
-- ============================================================================
function ProgressionService.claimFirstExtractOfDay(data: any): number
	if not data or not data.daily then
		return 0
	end
	local today = os.date("!%Y-%m-%d") :: string
	if data.daily.day_key ~= today then
		data.daily.day_key = today
		data.daily.tasks = {}
		data.daily.first_extract_claimed = false
	end
	if data.daily.first_extract_claimed then
		return 0
	end
	data.daily.first_extract_claimed = true
	return Progression.XP.first_extract_of_day
end

-- ============================================================================
-- DIREKTA GRANTS (quest/daily) — äkta oföränderliga nycklar finns, så de går direkt
-- ============================================================================
-- questId/dagsnyckel ÄR oföränderliga fakta => nyckeln är deterministisk utan räknare.
function ProgressionService.completeQuest(player: Player, questId: string): string
	local d = ProgressionService.dataOf(player)
	if not d then
		return "no_data"
	end
	return ProgressionService.grantNow(player, ("quest:%s:%d"):format(questId, player.UserId),
		"quest", Progression.XP.quest_complete)
end

function ProgressionService.completeDailyTask(player: Player, slot: string): string
	local day = os.date("!%Y-%m-%d") :: string
	return ProgressionService.grantNow(player, ("daily:%s:%s:%d"):format(day, slot, player.UserId),
		"daily", Progression.XP.daily_task)
end

function ProgressionService.grantNow(player: Player, key: string, source: string, xp: number): string
	local pds = PDS()
	local profile = pds.get(player)
	if not profile then
		return "no_profile"
	end
	local before = profile.Data.progression.level
	local status = Grants().apply(profile.Data, player.UserId, {
		key = key,
		source = source,
		created_at = os.time(),
		reason = "xp",
		xp = xp,
	})
	Saves().request(profile, player.UserId, "xp_grant")
	ProgressionService.push(player, before)
	return status
end

-- ============================================================================
-- KLIENTSYNK
-- ============================================================================
local levelUpListeners: { (Player, number, number) -> () } = {}
function ProgressionService.onLevelUp(fn: (Player, number, number) -> ())
	table.insert(levelUpListeners, fn)
end

function ProgressionService.push(player: Player, knownBefore: number?)
	if player.Parent == nil then
		return
	end
	local snap = ProgressionService.snapshot(player)
	local last = lastPushed[player.UserId]
	local before = knownBefore or (last and last.level) or snap.level
	lastPushed[player.UserId] = { level = snap.level, xp = snap.xp }
	Remotes.fireClient("xp_state", player, snap)
	if snap.level > before then
		Telemetry.emit("level_up", { user_id = player.UserId, level = snap.level })
		Remotes.fireClient("xp_levelup", player, snap.level)
		for _, fn in levelUpListeners do
			task.spawn(fn, player, before, snap.level)
		end
	end
end

-- Säkerhetsnät: fångar nivåhöjningar från grants jag inte hakat i (settle sker inne i
-- RaidExitService). Kostar två taljämförelser per spelare varannan sekund.
local started = false
function ProgressionService.start()
	if started then
		return
	end
	started = true
	Remotes.declare("xp_state")
	Remotes.declare("xp_gain")
	Remotes.declare("xp_levelup")
	Remotes.onServer("xp_request", { ratePerSec = 1, burst = 3 }, function(player)
		ProgressionService.push(player)
	end)
	PDS().onLoaded(function(player, _data)
		pending[player.UserId] = pending[player.UserId] or 0
		ProgressionService.push(player)
	end)
	task.spawn(function()
		while true do
			task.wait(2)
			for _, p in Players:GetPlayers() do
				local last = lastPushed[p.UserId]
				if last then
					local d = ProgressionService.dataOf(p)
					if d and d.progression and (d.progression.level ~= last.level or d.progression.xp ~= last.xp) then
						ProgressionService.push(p)
					end
				end
			end
		end
	end)
end

return ProgressionService
