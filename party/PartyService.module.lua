--!nocheck
-- PARTY / SQUAD (2026-09-06). SAMMA fil i BADA platserna: ServerScriptService.Raid.PartyService (ModuleScript),
-- startad av Raid.PartyRuntime (Script). Repo: party/PartyService.module.lua
--
-- Design brief: "make a party system where teammates teleport to the same server, see each other in-game, cannot
-- hurt each other and can revive each other; a squad comes back to the person who owns the thing they entered the
-- match together in; friends always land together".
--
-- LOBBYN: bilda squad (party_invite / party_respond / party_leave / party_kick), max 4. Nar nagon i squaden hoppar
--   (DropPodService) hoppar ALLA narvarande medlemmar i ETT TeleportAsync (launchGroup) -> samma raidserver.
--   Hemservern (denna JobId) skrivs i MemoryStore per party (setHome) och foljer med i TeleportData (home_job).
-- RAIDEN: partyt aterskapas ur TeleportData (party_id, leader_id, home_job) nar medlemmarna ansluter. same(a,b)
--   stanger eld inom squaden (CombatServer, CrowbarMeleeService). landingHint/setLanding: poddarna landar nara
--   varandra. homeJobFor(player): hemservern (MemoryStore, annars TeleportData) -> Extract/DeathReturn siktar dit.
-- ATERKOMST TILL LOBBYN: intake laser party_id; ar squadens hem (MemoryStore, farskt) en ANNAN levande server
--   skickas spelaren vidare dit (converge) -- annars blir denna server hemmet. Sa landar squaden ihop.
-- KLIENTEN (PartyClient): party_state efter varje andring: {role, partyId, leaderId, members, invites, max}.
-- TeleportDataSchema: party_id / leader_id / home_job ar vitlistade strangar (inget ekonomiskt fardas).
-- Revive kraver inget har: ReviveService later vem som helst resa vem som helst.

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local SSS = game:GetService("ServerScriptService")
local HttpService = game:GetService("HttpService")
local MemoryStoreService = game:GetService("MemoryStoreService")
local TeleportService = game:GetService("TeleportService")

local EnvConfig = require(SSS.Core.EnvConfig)
local Remotes = require(RS.Shared.Net.Remotes)
local TeleportDataSchema = require(RS.Shared.TeleportDataSchema)

local PartyService = {}

local ROLE = EnvConfig.placeRole()
local MAX_MEMBERS = 4
local INVITE_TTL = 60          -- s
local LAUNCH_WINDOW = 90       -- s: en medlem har redan hoppat med gruppen -> de andra hoppar inte igen
local HOME_TTL = 3600          -- s i MemoryStore
local HOME_FRESH = 900         -- s: aldre hem raknas inte (servern ar troligen borta)
local PARTY_IDLE = 1800        -- s utan narvarande medlem -> partyt glams
local CONVERGE_WAIT = 25       -- s: vantan pa ett vidarehopp innan vi ger upp och stannar har

local parties = {}     -- id -> Party {id, leader, members{userId}, names{[uid]=name}, homeJob, landing, landingAt, launchedAt, lastSeen}
local byUser = {}      -- userId -> partyId
local invites = {}     -- target userId -> { [partyId] = {from, t} }
local converging = {}  -- Player -> true medan ett vidarehopp pagar

local homeMap = nil
pcall(function()
	homeMap = MemoryStoreService:GetSortedMap(EnvConfig.memName("PartyHome"))
end)

local function now() return os.clock() end

local function newParty(id, leader, homeJob)
	local p = {
		id = id or HttpService:GenerateGUID(false), leader = leader, members = {}, names = {},
		homeJob = homeJob or "", landing = nil, landingAt = 0, launchedAt = 0, lastSeen = now(),
	}
	parties[p.id] = p
	return p
end

local function addMember(p, userId, name)
	if not table.find(p.members, userId) then table.insert(p.members, userId) end
	if name then p.names[userId] = name end
	byUser[userId] = p.id
	p.lastSeen = now()
end

local function removeMember(p, userId)
	local i = table.find(p.members, userId)
	if i then table.remove(p.members, i) end
	if byUser[userId] == p.id then byUser[userId] = nil end
	if p.leader == userId then p.leader = p.members[1] or 0 end
	if #p.members == 0 then parties[p.id] = nil end
end

function PartyService.partyOf(player)
	local id = byUser[player.UserId]
	return id and parties[id] or nil
end

function PartyService.partyById(id)
	return parties[id]
end

function PartyService.isLeader(player)
	local p = PartyService.partyOf(player)
	return p ~= nil and p.leader == player.UserId
end

function PartyService.same(a, b)
	if a == b then return true end
	local ia, ib = byUser[a.UserId], byUser[b.UserId]
	return ia ~= nil and ia == ib
end

function PartyService.inPartyWith(player, userId)
	local id = byUser[player.UserId]
	return id ~= nil and id == byUser[userId]
end

function PartyService.leaderIdOf(player)
	local p = PartyService.partyOf(player)
	return p and p.leader or 0
end

function PartyService.membersHere(p)
	local list = {}
	for _, uid in ipairs(p.members) do
		local pl = Players:GetPlayerByUserId(uid)
		if pl then table.insert(list, pl) end
	end
	return list
end

-- MemoryStore: hemservern per party -------------------------------------------------------------------
function PartyService.setHome(partyId, jobId)
	local p = parties[partyId]
	if p then p.homeJob = jobId end
	if not homeMap or jobId == "" then return end
	task.spawn(function()
		pcall(function()
			homeMap:SetAsync(partyId, { job = jobId, t = os.time() }, HOME_TTL)
		end)
	end)
end

function PartyService.getHome(partyId)
	if homeMap then
		local ok, v = pcall(function() return homeMap:GetAsync(partyId) end)
		if ok and type(v) == "table" and type(v.job) == "string" and v.job ~= "" and (os.time() - (tonumber(v.t) or 0)) < HOME_FRESH then
			return v.job
		end
	end
	local p = parties[partyId]
	if p and p.homeJob ~= "" then return p.homeJob end
	return nil
end

function PartyService.homeJobFor(player)
	local p = PartyService.partyOf(player)
	if not p then return nil end
	return PartyService.getHome(p.id)
end

-- TeleportData: bas + partyfalten (vitlistade i TeleportDataSchema)
function PartyService.teleportData(player, base)
	local out = {}
	for k, v in pairs(base) do out[k] = v end
	local p = PartyService.partyOf(player)
	if p then
		out.party_id = p.id
		out.leader_id = tostring(p.leader)
		out.home_job = (ROLE == "lobby") and game.JobId or p.homeJob
	end
	return out
end

-- Lobbyn: vem hoppar med? Forsta medlemmen som nar hoppet tar med alla narvarande; de andra far nil
-- (de ar redan med i gruppen). Ingen squad -> nil (anroparen hoppar ensam).
function PartyService.launchGroup(player)
	local p = PartyService.partyOf(player)
	if not p then return nil end
	if p.launchedAt > 0 and now() - p.launchedAt < LAUNCH_WINDOW then return nil end
	p.launchedAt = now()
	if ROLE == "lobby" then PartyService.setHome(p.id, game.JobId) end
	return PartyService.membersHere(p)
end

-- Raiden: landa nara squaden
function PartyService.landingHint(player)
	local p = PartyService.partyOf(player)
	if p and p.landing and now() - p.landingAt < 600 then return p.landing end
	return nil
end

function PartyService.setLanding(player, pos)
	local p = PartyService.partyOf(player)
	if p and not (p.landing and now() - p.landingAt < 600) then
		p.landing = pos
		p.landingAt = now()
	end
end

-- Klientstate ----------------------------------------------------------------------------------------
local function snapshotFor(player)
	local p = PartyService.partyOf(player)
	local members = {}
	if p then
		for _, uid in ipairs(p.members) do
			local pl = Players:GetPlayerByUserId(uid)
			table.insert(members, { id = uid, name = p.names[uid] or (pl and pl.DisplayName) or ("#" .. uid), here = pl ~= nil })
		end
	end
	local inv = {}
	for pid, e in pairs(invites[player.UserId] or {}) do
		local fp = parties[pid]
		if fp and now() - e.t < INVITE_TTL then
			table.insert(inv, { partyId = pid, fromId = e.from, fromName = fp.names[e.from] or ("#" .. e.from) })
		end
	end
	return { role = ROLE, partyId = p and p.id or "", leaderId = p and p.leader or 0, members = members, invites = inv, max = MAX_MEMBERS }
end

local function push(player)
	if player.Parent == Players then
		Remotes.fireClient("party_state", player, snapshotFor(player))
	end
end

local function pushParty(p)
	for _, pl in ipairs(PartyService.membersHere(p)) do push(pl) end
end

local function msg(player, text)
	pcall(function() Remotes.fireClient("gear_msg", player, text) end)
end

function PartyService.leave(player)
	local p = PartyService.partyOf(player)
	if not p then return end
	removeMember(p, player.UserId)
	msg(player, "You left the squad")
	push(player)
	if parties[p.id] then
		for _, m in ipairs(PartyService.membersHere(p)) do msg(m, player.DisplayName .. " left the squad") end
		pushParty(p)
	end
end

-- Intake: TeleportData -> party --------------------------------------------------------------------------
local function intake(player)
	local expected = nil
	if ROLE == "raid" then expected = EnvConfig.lobbyPlaceId() elseif ROLE == "lobby" then expected = EnvConfig.raidPlaceId() end
	if expected == 0 then expected = nil end
	local data = TeleportDataSchema.validate(player:GetJoinData(), expected)
	local pid = data.party_id
	if type(pid) ~= "string" or pid == "" then
		push(player)
		return
	end
	local leader = tonumber(data.leader_id) or 0
	local p = parties[pid] or newParty(pid, (leader ~= 0) and leader or player.UserId, data.home_job)
	if leader ~= 0 and p.leader == 0 then p.leader = leader end
	if p.homeJob == "" and type(data.home_job) == "string" then p.homeJob = data.home_job end
	addMember(p, player.UserId, player.DisplayName)

	if ROLE == "lobby" then
		local home = PartyService.getHome(pid)
		if home and home ~= game.JobId and game.JobId ~= "" then
			converging[player] = true
			msg(player, "Rejoining your squad...")
			local opts = Instance.new("TeleportOptions")
			opts.ServerInstanceId = home
			opts:SetTeleportData(TeleportDataSchema.build(PartyService.teleportData(player,
				{ ui_hint = data.ui_hint or "extract", reason_code = "party_converge" })))
			local ok = pcall(function()
				TeleportService:TeleportAsync(EnvConfig.lobbyPlaceId(), { player }, opts)
			end)
			if ok then
				print(("[Party] %s -> vidare till squadens hem %s"):format(player.Name, home))
				task.delay(CONVERGE_WAIT, function()
					if converging[player] and player.Parent == Players then
						converging[player] = nil
						PartyService.setHome(pid, game.JobId)
						push(player)
					end
				end)
				return
			end
			converging[player] = nil
		end
		PartyService.setHome(pid, game.JobId)
	end
	pushParty(p)
end

function PartyService.isConverging(player)
	return converging[player] == true
end

-- Remotes --------------------------------------------------------------------------------------------
local started = false
function PartyService.start()
	if started then return end
	started = true
	Remotes.declare("party_state")
	pcall(function() Remotes.declare("gear_msg") end)

	Remotes.onServer("party_hello", { ratePerSec = 1, burst = 3 }, function(player)
		push(player)
	end)

	Remotes.onServer("party_invite", {
		ratePerSec = 2, burst = 4,
		validate = function(uid) return type(uid) == "number" end,
	}, function(player, uid)
		if ROLE == "raid" then msg(player, "Form squads in the station") return end
		local target = Players:GetPlayerByUserId(uid)
		if not target or target == player then return end
		local p = PartyService.partyOf(player)
		if p and p.leader ~= player.UserId then msg(player, "Only the squad leader can invite") return end
		if p and #p.members >= MAX_MEMBERS then msg(player, "Squad is full") return end
		if PartyService.partyOf(target) then msg(player, target.DisplayName .. " is already in a squad") return end
		if not p then
			p = newParty(nil, player.UserId)
			addMember(p, player.UserId, player.DisplayName)
			if ROLE == "lobby" then PartyService.setHome(p.id, game.JobId) end
		end
		invites[uid] = invites[uid] or {}
		invites[uid][p.id] = { from = player.UserId, t = now() }
		msg(player, "Invite sent to " .. target.DisplayName)
		msg(target, player.DisplayName .. " invited you to a squad  (P)")
		push(player)
		push(target)
	end)

	Remotes.onServer("party_respond", {
		ratePerSec = 2, burst = 4,
		validate = function(pid, accept) return type(pid) == "string" and #pid <= 64 and type(accept) == "boolean" end,
	}, function(player, pid, accept)
		local inv = invites[player.UserId] and invites[player.UserId][pid]
		if not inv then return end
		invites[player.UserId][pid] = nil
		local p = parties[pid]
		if not accept then push(player) return end
		if not p or now() - inv.t > INVITE_TTL then msg(player, "Invite expired") push(player) return end
		if #p.members >= MAX_MEMBERS then msg(player, "Squad is full") push(player) return end
		if PartyService.partyOf(player) then PartyService.leave(player) end
		addMember(p, player.UserId, player.DisplayName)
		invites[player.UserId] = nil
		for _, m in ipairs(PartyService.membersHere(p)) do
			if m ~= player then msg(m, player.DisplayName .. " joined the squad") end
		end
		msg(player, "You joined " .. (p.names[p.leader] or "the") .. "'s squad")
		pushParty(p)
	end)

	Remotes.onServer("party_leave", { ratePerSec = 1, burst = 2 }, function(player)
		PartyService.leave(player)
	end)

	Remotes.onServer("party_kick", {
		ratePerSec = 1, burst = 3,
		validate = function(uid) return type(uid) == "number" end,
	}, function(player, uid)
		local p = PartyService.partyOf(player)
		if not p or p.leader ~= player.UserId or uid == player.UserId then return end
		if not table.find(p.members, uid) then return end
		local target = Players:GetPlayerByUserId(uid)
		removeMember(p, uid)
		if target then msg(target, "You were removed from the squad") push(target) end
		if parties[p.id] then pushParty(p) end
	end)

	TeleportService.TeleportInitFailed:Connect(function(player, result, m)
		if converging[player] then
			converging[player] = nil
			local p = PartyService.partyOf(player)
			if p then PartyService.setHome(p.id, game.JobId) end
			warn(("[Party] vidarehopp misslyckades for %s: %s (%s) -- stannar har"):format(player.Name, tostring(result), tostring(m)))
			push(player)
		end
	end)

	Players.PlayerAdded:Connect(function(pl) task.spawn(intake, pl) end)
	for _, pl in ipairs(Players:GetPlayers()) do task.spawn(intake, pl) end
	Players.PlayerRemoving:Connect(function(pl)
		converging[pl] = nil
		invites[pl.UserId] = nil
		local p = PartyService.partyOf(pl)
		if p then
			p.lastSeen = now()
			task.defer(function() if parties[p.id] then pushParty(p) end end)
		end
	end)
	-- Gamla partyn utan narvarande medlemmar glams (lobbyn: squaden ar i raiden i upp till PARTY_IDLE s).
	task.spawn(function()
		while true do
			task.wait(60)
			for id, p in pairs(parties) do
				if #PartyService.membersHere(p) == 0 and now() - p.lastSeen > PARTY_IDLE then
					for _, uid in ipairs(p.members) do if byUser[uid] == id then byUser[uid] = nil end end
					parties[id] = nil
				end
			end
		end
	end)
	print(("[Party] PA (roll=%s, MemoryStore=%s, JobId=%s)"):format(ROLE, tostring(homeMap ~= nil), game.JobId ~= "" and game.JobId or "(studio)"))
end

return PartyService
