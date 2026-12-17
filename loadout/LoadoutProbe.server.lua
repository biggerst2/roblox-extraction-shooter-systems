--!strict
-- DEV-SOND (2026-09-06): testkommandon mot de LEVANDE modulerna. Bara i Studio (EnvConfig.useMock).
-- Hör hemma i: ServerScriptService.Boot.LoadoutProbe  (Script) -- samma fil i båda platserna.
--
-- VARFÖR: `require` i execute_luau/kommandoraden får en EGEN modulinstans (ProfileStoreLib:s banner
-- skrevs två gånger), så PlayerDataService/GearService därifrån ser ingen profil och ingen rigg.
-- Den här sonden kör inne i spelets skriptmiljö och delar cache med allt annat.
--
-- ServerStorage.LoadoutProbe:Invoke(cmd, a, b, c)  -- alltid för spelare #1
--   "state"            -> textsammanfattning (stash, rig, raid, kropp)
--   "seed_rig"         -> smg_t1 + vest_ac1 i stashen, som rig (smg ammo 10, 25 ammo i västen,
--                         1 bandage i fickan) + 40 ammo hemma
--   "grant", def, qty  -> instans/stack rakt in i stashen
--   "begin"            -> RaidStartService.begin(dev_, RaidSpawn)
--   "loot", def, qty   -> GearService.grantItem (som om man lootat)
--   "ammo", n          -> primary1:s magasin = n (som om man skjutit)
--   "settle"           -> ExtractionSettle.settle (extrakt utan cutscene)
--   "kill"             -> DownService.forceKill
--   "take", uid, dest  -> LoadoutService.takeFromStash (lobbyn)
--   "put", uid         -> LoadoutService.putToStash (lobbyn)
--   "onstation", bool  -> tvinga OnStation-attributet (lobbytest utan att gå in i stationen)

local Players = game:GetService("Players")
local SS = game:GetService("ServerStorage")
local SSS = game:GetService("ServerScriptService")
local RS = game:GetService("ReplicatedStorage")

local EnvConfig = require(SSS.Core.EnvConfig)
if not EnvConfig.useMock then
	return
end

local PlayerDataService = require(SSS.Data.PlayerDataService)
local InventoryService = require(SSS.Data.InventoryService)
local GearService = require(SSS.Raid.GearService)
local LoadoutService = require(SSS.Raid.LoadoutService)
local Items = require(RS.Shared.Config.Items)

local bf = SS:FindFirstChild("LoadoutProbe")
if not bf then
	bf = Instance.new("BindableFunction")
	bf.Name = "LoadoutProbe"
	bf.Parent = SS
end

local function p1(): Player?
	return Players:GetPlayers()[1]
end

local function state(player: Player): string
	local data = PlayerDataService.getData(player)
	if not data then
		return "profil ej laddad (isReady=" .. tostring(PlayerDataService.isReady(player)) .. ")"
	end
	local out = {}
	local items = {}
	for guid, it in data.stash.items do
		table.insert(items, ("%s:%s(in_raid=%q ammo=%s)"):format(string.sub(guid, 1, 8), it.def, it.in_raid, tostring(it.ammo)))
	end
	table.sort(items)
	local stacks = {}
	for d, q in data.stash.stacks do
		table.insert(stacks, d .. "=" .. q)
	end
	table.sort(stacks)
	table.insert(out, ("STASH items[%d]={%s} stacks={%s}"):format(#items, table.concat(items, " "), table.concat(stacks, ",")))
	local rig = data.loadout.rig
	local re, rg = {}, {}
	if type(rig) == "table" then
		for slot, e in rig.equip or {} do
			table.insert(re, ("%s:%s%s"):format(slot, e.def, e.ammo and ("(ammo " .. e.ammo .. ")") or ""))
		end
		for cid, list in rig.grid or {} do
			local t = {}
			for _, e in list do
				table.insert(t, e.def .. "x" .. e.qty)
			end
			table.insert(rg, cid .. "=[" .. table.concat(t, ";") .. "]")
		end
	end
	table.sort(re)
	table.sort(rg)
	table.insert(out, ("RIG(profil) equip={%s} grid={%s}"):format(table.concat(re, ","), table.concat(rg, " ")))
	local bs = {}
	for d, q in data.raid.brought_stacks do
		table.insert(bs, d .. "=" .. q)
	end
	table.insert(out, ("RAID active=%s id=%s outcome=%q brought=%d brought_stacks={%s} InRaid=%s RaidLootCount=%s"):format(
		tostring(data.raid.active), tostring(data.raid.raid_id), tostring(data.raid.outcome), #data.raid.brought,
		table.concat(bs, ","), tostring(player:GetAttribute("InRaid")), tostring(player:GetAttribute("RaidLootCount"))))
	local snap = GearService.snapshot(player)
	local eq = {}
	for slot, it in snap.equip do
		if it then
			table.insert(eq, slot .. ":" .. it.def .. (it.ammo and ("(ammo " .. it.ammo .. ")") or ""))
		end
	end
	table.sort(eq)
	local function contents(c: any): string
		if not c then
			return "-"
		end
		local t = {}
		for _, it in c.items do
			table.insert(t, it.def .. "x" .. it.qty .. "@" .. it.x .. "," .. it.y)
		end
		return table.concat(t, ";")
	end
	table.insert(out, ("KROPP equip={%s} pockets=[%s] vest=[%s] backpack=[%s] OnStation=%s"):format(
		table.concat(eq, ","), contents(snap.pockets), contents(snap.vest), contents(snap.backpack), tostring(player:GetAttribute("OnStation"))))
	return table.concat(out, "\n")
end

bf.OnInvoke = function(cmd: string, a: any, b: any, c: any): any
	local player = p1()
	if not player then
		return "ingen spelare"
	end
	if cmd == "state" then
		return state(player)
	end
	local data = PlayerDataService.getData(player)
	if not data then
		return "profil ej laddad"
	end
	if cmd == "seed_rig" then
		local smg = InventoryService.createInstance(data, { def = "smg_t1" }, "probe", nil)
		local vest = InventoryService.createInstance(data, { def = "vest_ac1" }, "probe", nil)
		InventoryService.setRig(data, {
			v = 1,
			equip = {
				vest = { uid = vest, def = "vest_ac1", qty = 1, x = 0, y = 0, rot = 0, fir = false },
				primary1 = { uid = smg, def = "smg_t1", qty = 1, x = 0, y = 0, rot = 0, fir = false, ammo = 10 },
			},
			grid = {
				vest = { { uid = "", def = "ammo_pistol", qty = 25, x = 0, y = 0, rot = 0, fir = false } },
				pockets = { { uid = "", def = "bandage", qty = 1, x = 0, y = 0, rot = 0, fir = false } },
			},
		})
		InventoryService.addStack(data, "ammo_pistol", 40)
		return ("seed: smg=%s vest=%s vest_ac1 container=%s\n%s"):format(tostring(smg), tostring(vest),
			tostring(Items.containerOf("vest_ac1") ~= nil), state(player))
	elseif cmd == "grant" then
		local id, err = InventoryService.createInstance(data, { def = tostring(a), qty = tonumber(b) or 1 }, "probe", nil)
		return ("grant %s -> %s %s"):format(tostring(a), tostring(id), tostring(err))
	elseif cmd == "begin" then
		local RaidStartService = require(SSS.Raid.RaidStartService)
		-- ingen spawnTag: kroppen står kvar där den är (RaidSpawn-punkterna ligger i Malmmaskens
		-- territorium -- den åt upp testkroppen 09-06, HRP borta, "no_character" i nästa apply)
		local ok, err = RaidStartService.begin(player, "sorting_yards", { idPrefix = "dev_" })
		return ("begin ok=%s err=%s\n%s"):format(tostring(ok), tostring(err), state(player))
	elseif cmd == "loot" then
		local ok, err = GearService.grantItem(player, tostring(a), tonumber(b) or 1, c)
		return ("loot %s ok=%s err=%s"):format(tostring(a), tostring(ok), tostring(err))
	elseif cmd == "ammo" then
		local g = GearService.peek(player)
		local it = g and g.equip.primary1
		if not it then
			return "ingen primary1"
		end
		local anyIt: any = it
		anyIt.ammo = tonumber(a) or 0
		GearService.sync(player)
		return "primary1 ammo=" .. tostring(anyIt.ammo)
	elseif cmd == "settle" then
		local ExtractionSettle = require(SSS.Raid.ExtractionSettle)
		local status = ExtractionSettle.settle(player, { source = "probe" })
		return ("settle -> %s\n%s"):format(tostring(status), state(player))
	elseif cmd == "kill" then
		-- Health = 0 lägger bara NED honom (Dead-tillståndet är avstängt); döden släpps i finishOff,
		-- och forceKill gör bara något om han redan ligger ned.
		local DownService = require(SSS.Raid.DownService)
		local char = player.Character
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		if not (char and hum) then
			return "ingen kropp"
		end
		hum.Health = 0
		task.wait(0.7)
		DownService.forceKill(char)
		return ("kill: downed=%s -> forceKill, health=%s"):format(tostring(char:GetAttribute("Downed")), tostring(hum.Health))
	elseif cmd == "take" then
		local err = LoadoutService.takeFromStash(player, tostring(a), b, nil, nil, nil)
		return ("take %s -> %s\n%s"):format(tostring(a), tostring(err), state(player))
	elseif cmd == "put" then
		local err = LoadoutService.putToStash(player, tostring(a))
		return ("put %s -> %s\n%s"):format(tostring(a), tostring(err), state(player))
	elseif cmd == "onstation" then
		player:SetAttribute("OnStation", a == true)
		return "OnStation=" .. tostring(player:GetAttribute("OnStation"))
	end
	return "okant kommando " .. tostring(cmd)
end

print("[LoadoutProbe] dev-sond aktiv: ServerStorage.LoadoutProbe:Invoke(cmd, ...)")
