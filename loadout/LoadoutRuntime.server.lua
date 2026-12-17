--!strict
-- LOADOUT-RUNTIME (2026-09-06): lobbyns remotes för stash <-> kropp, riggen byggs ur profilen vid
-- inloggning och skrivs tillbaka vid varje ändring.
-- Hör hemma i: ServerScriptService.Raid.LoadoutRuntime  (Script) -- SAMMA fil i båda platserna;
-- i raidplatsen (placeRole "raid") gör den ingenting: där äger RaidStartService/ExtractionSettle
-- riggen och loadouten är fryst från entry till settle.
--
-- Klienten ÖNSKAR, servern AVGÖR (samma ordning som GearRuntime): typ/format (Net-validatorn),
-- ombord (OnStation, satt av StationRuntime), ägandeskap (uid i stashen / i riggen), utrymme.

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local SSS = game:GetService("ServerScriptService")

local Remotes = require(RS.Shared.Net.Remotes)
local Gear = require(RS.Shared.Config.Gear)
local EnvConfig = require(SSS.Core.EnvConfig)
local PlayerDataService = require(SSS.Data.PlayerDataService)
local GearService = require(SSS.Raid.GearService)
local StashService = require(SSS.Raid.StashService)
local LoadoutService = require(SSS.Raid.LoadoutService)

local ROLE = EnvConfig.placeRole()
if ROLE == "raid" then
	print("[Loadout] AV i raidplatsen: riggen ags av RaidStartService/ExtractionSettle")
	return
end

pcall(function()
	Remotes.declare("stash_state") -- StationRuntime deklarerar den; harmlöst om redan gjort
end)
pcall(function()
	Remotes.declare("gear_msg")
end)

local function isId(v: any): boolean
	return type(v) == "string" and #v > 0 and #v <= 64
end
local function isCell(v: any): boolean
	return v == nil or (type(v) == "number" and v == math.floor(v) and v >= 0 and v <= 63)
end
local function isRot(v: any): boolean
	return v == nil or v == 0 or v == 1
end
local function isDestOpt(v: any): boolean
	return v == nil or Gear.isDest(v)
end

local function msg(player: Player, text: string)
	Remotes.fireClient("gear_msg", player, text)
end

local function pushStash(player: Player)
	if player.Parent ~= Players then
		return
	end
	local snap = StashService.snapshot(player)
	Remotes.fireClient("stash_state", player, snap or false)
end

-- ============ REMOTES ============
-- loadout_take(uid, destId?, x?, y?, rot?): stash -> kropp. uid = GUID eller "stack:<def>:<n>".
Remotes.onServer("loadout_take", {
	ratePerSec = 8, burst = 12,
	validate = function(uid, destId, x, y, rot)
		return isId(uid) and isDestOpt(destId) and isCell(x) and isCell(y) and isRot(rot)
	end,
}, function(player, uid, destId, x, y, rot)
	local err = LoadoutService.takeFromStash(player, uid, destId, x, y, rot)
	if err then
		msg(player, err)
	end
	pushStash(player)
end)

-- loadout_put(uid): kropp -> stash.
Remotes.onServer("loadout_put", {
	ratePerSec = 8, burst = 12,
	validate = function(uid)
		return isId(uid)
	end,
}, function(player, uid)
	local err = LoadoutService.putToStash(player, uid)
	if err then
		msg(player, err)
	end
	pushStash(player)
end)

-- ============ RIGGEN FÖLJER PROFILEN ============
-- Varje riggändring i lobbyn (flytt, på/av, förbrukning) skrivs till loadout.rig. "cleared"
-- hoppas över: det är apply()/städning, inte spelarens val.
GearService.onChanged(function(player, _g, kind, _info)
	if kind == "cleared" then
		return
	end
	LoadoutService.capture(player)
end)

-- Vid inloggning: bygg kroppen ur loadout.rig så snart det finns en kropp att bygga på.
PlayerDataService.onLoaded(function(player, data)
	task.spawn(function()
		local char = player.Character or player.CharacterAdded:Wait()
		char:WaitForChild("HumanoidRootPart", 10)
		task.wait(0.5) -- GearRuntime.onChar hinner synka den tomma riggen först
		if player.Parent ~= Players then
			return
		end
		local placed, dropped = LoadoutService.apply(player, function(guid)
			local inst = data.stash.items[guid]
			return inst ~= nil and inst.in_raid == ""
		end)
		if placed + dropped > 0 then
			print(("[Loadout] %s: riggen byggd ur profilen (%d pa plats, %d foll bort)"):format(player.Name, placed, dropped))
		end
		pushStash(player)
	end)
end)

print(("[Loadout] PA (roll=%s): stash <-> kropp i stationen, riggen foljer profilen"):format(ROLE))
