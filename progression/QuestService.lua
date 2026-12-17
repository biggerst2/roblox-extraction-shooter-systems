--!strict
-- QUESTSERVICE (08-31, STATION SOM NAV): spårning + utbetalning av Config.Quests.
--
-- MODELL:
--   * Quests AKTIVERAS automatiskt när kraven (föregående quest, nivå) är uppfyllda —
--     ingen accept-knapp; questtavlan i stationen är en VY, inte en grind.
--   * Färdiga quests BETALAS AUTOMATISKT: belöningen går genom GrantService med den
--     oföränderliga nyckeln quest:<id>:<uid> (source "quest") — XP (Progression.XP.
--     quest_complete) + soft + items i EN grant. Dagliga: daily:<dag>:<slot>:<uid>.
--   * Räkning sker MOT PROFILDATA (quests.counters / daily.tasks) så settle-vägen
--     (som bara har profile+userId, ingen Player) kan rapportera händelser.
--   * protectedKill => INGEN quest-credit (regeln är ett returvärde från awardKill).
--
-- profildelar som används (fanns redan i ProfileTemplate, skrevs aldrig av något):
--   quests.active[id] = true, quests.counters[id] = n, quests.completed[id] = os.time()
--   daily.tasks[slot] = { n = number, done = boolean }

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local SSS = game:GetService("ServerScriptService")

local Quests = require(RS.Shared.Config.Quests)
local Progression = require(RS.Shared.Config.Progression)
local Remotes = require(RS.Shared.Net.Remotes)
local Telemetry = require(SSS.Core.Telemetry)
local ProgressionService = require(SSS.Raid.ProgressionService)

-- Lat require (samma mönster som ProgressionService — cykelrisk mot datalagret)
local function PDS()
	return require(SSS.Data.PlayerDataService)
end
local function Grants()
	return require(SSS.Data.GrantService)
end
local function Saves()
	return require(SSS.Data.SaveQueue)
end

local QuestService = {}

-- ============================ AKTIVERING ====================================
local function levelOf(data: any): number
	return (data.progression and data.progression.level) or 1
end

local function requirementsMet(data: any, q: any): boolean
	local r = q.requires
	if not r then
		return true
	end
	if r.quest and not data.quests.completed[r.quest] then
		return false
	end
	if r.level and levelOf(data) < r.level then
		return false
	end
	return true
end

-- Aktiverar allt som är upplåst och varken aktivt eller klart. Returnerar antal nya.
function QuestService.ensureActive(data: any): number
	local n = 0
	for _, q in Quests.CHAIN do
		if not data.quests.completed[q.id] and not data.quests.active[q.id]
			and requirementsMet(data, q) then
			data.quests.active[q.id] = true
			data.quests.counters[q.id] = data.quests.counters[q.id] or 0
			n += 1
		end
	end
	return n
end

-- ============================ UTBETALNING ===================================
local function claimQuest(profile: any, userId: number, q: any): boolean
	local data = profile.Data
	local items = nil
	if q.reward and q.reward.items then
		items = {}
		for _, it in q.reward.items do
			table.insert(items, { def = it.def, qty = it.qty })
		end
	end
	local status = Grants().apply(data, userId, {
		key = ("quest:%s:%d"):format(q.id, userId),
		source = "quest",
		created_at = os.time(),
		reason = "quest_reward",
		xp = Progression.XP.quest_complete,
		soft = q.reward and q.reward.soft or nil,
		items = items,
	})
	-- DUPLICATE = redan betald (t.ex. efter en krasch mellan grant och flaggan) —
	-- då ska questen ÄNDÅ markeras klar, annars betalvägras den för evigt.
	if status == "applied" or status == "stash_full" or status == "duplicate" then
		data.quests.completed[q.id] = os.time()
		data.quests.active[q.id] = nil
		data.quests.counters[q.id] = nil
		Telemetry.emit("quest_complete", { user_id = userId, quest = q.id })
		QuestService.ensureActive(data) -- kedjan: nästa quest låses upp direkt
		return true
	end
	return false
end

local function claimDaily(profile: any, userId: number, slot: string): boolean
	local data = profile.Data
	local day = data.daily.day_key
	local status = Grants().apply(data, userId, {
		key = ("daily:%s:%s:%d"):format(day, slot, userId),
		source = "daily",
		created_at = os.time(),
		reason = "daily_task",
		xp = Progression.XP.daily_task,
	})
	if status == "applied" or status == "duplicate" then
		local t = data.daily.tasks[slot]
		if t then
			t.done = true
		end
		Telemetry.emit("daily_complete", { user_id = userId, slot = slot })
		return true
	end
	return false
end

-- ============================ RÄKNING ======================================
-- Kärnan: händelse mot PROFILEN (ingen Player krävs). Betalar färdiga direkt.
-- Returnerar true om något ändrades (anroparen avgör om klienten ska pushas).
function QuestService.noteEventData(profile: any, userId: number, kind: string, n: number?): boolean
	local data = profile.Data
	if not (data and data.quests) then
		return false
	end
	local add = n or 1
	local changed = false
	QuestService.ensureActive(data)
	for id in data.quests.active do
		local q = Quests.byId[id]
		if q and q.objective.type == kind then
			local c = (data.quests.counters[id] or 0) + add
			data.quests.counters[id] = c
			changed = true
			if c >= q.objective.count then
				claimQuest(profile, userId, q)
			end
		end
	end
	-- dagliga
	ProgressionService.ensureDay(data)
	for _, dl in Quests.DAILIES do
		if dl.objective.type == kind then
			local t = data.daily.tasks[dl.slot]
			if not t then
				t = { n = 0, done = false }
				data.daily.tasks[dl.slot] = t
			end
			if not t.done then
				t.n += add
				changed = true
				if t.n >= dl.objective.count then
					claimDaily(profile, userId, dl.slot)
				end
			end
		end
	end
	if changed then
		Saves().request(profile, userId, "quest_progress")
		local player = Players:GetPlayerByUserId(userId)
		if player then
			QuestService.push(player)
		end
	end
	return changed
end

-- Bekvämlighetsskal när en Player finns (kills i CombatServer).
function QuestService.noteEvent(player: Player, kind: string, n: number?): boolean
	local profile = PDS().get(player)
	if not profile then
		return false
	end
	return QuestService.noteEventData(profile, player.UserId, kind, n)
end

-- Kill-kroken. Regeln ur Progression.lua: skyddad-kill ger ALDRIG quest-credit,
-- och awardedXp == 0 betyder dedupad kill (redan krediterad Humanoid).
function QuestService.noteKill(killer: Player, victimHum: Humanoid, awardedXp: number, protectedKill: boolean)
	if protectedKill or awardedXp <= 0 then
		return
	end
	local vchar = victimHum.Parent
	local victim = (vchar and vchar:IsA("Model")) and Players:GetPlayerFromCharacter(vchar :: Model) or nil
	QuestService.noteEvent(killer, victim and "player_kill" or "bot_kill")
end

-- ============================ KLIENTSYNK ====================================
function QuestService.snapshot(player: Player): any?
	local profile = PDS().get(player)
	if not profile then
		return nil
	end
	local data = profile.Data
	QuestService.ensureActive(data)
	ProgressionService.ensureDay(data)
	local active = {}
	for id in data.quests.active do
		local q = Quests.byId[id]
		if q then
			table.insert(active, {
				id = q.id, name = q.name, giver = q.giver, desc = q.desc,
				goal = q.objective.count, progress = data.quests.counters[id] or 0,
				order = q.order,
			})
		end
	end
	table.sort(active, function(a, b)
		return a.order < b.order
	end)
	local completedCount = 0
	for _ in data.quests.completed do
		completedCount += 1
	end
	local dailies = {}
	for _, dl in Quests.DAILIES do
		local t = data.daily.tasks[dl.slot]
		table.insert(dailies, {
			slot = dl.slot, name = dl.name, goal = dl.objective.count,
			progress = t and t.n or 0, done = t and t.done or false,
		})
	end
	return { active = active, completed = completedCount, dailies = dailies }
end

function QuestService.push(player: Player)
	if player.Parent == nil then
		return
	end
	local snap = QuestService.snapshot(player)
	if snap then
		Remotes.fireClient("quest_state", player, snap)
	end
end

local started = false
function QuestService.start()
	if started then
		return
	end
	started = true
	Remotes.declare("quest_state")
	Remotes.onServer("quest_request", { ratePerSec = 1, burst = 3 }, function(player)
		QuestService.push(player)
	end)
	PDS().onLoaded(function(player, _data)
		QuestService.push(player) -- snapshot kör ensureActive => första questen tänds här
	end)
end

return QuestService
