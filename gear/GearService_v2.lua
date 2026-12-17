--!strict
-- GearService v2 (LOOT v2, 2026-08-21): UTRUSTNING + RUTNÄT + VAPENSLOTS + AMMO. Servern äger ALLT.
-- Klienten får en ÖGONBLICKSBILD (snapshot) och skickar ÖNSKEMÅL (GearRuntime validerar, anropar hit).
--
-- The container rule (v1, unchanged): VÄST och RYGGSÄCK är föremål du bär och som DEFINIERAR ditt utrymme.
-- Inget förångas någonsin: det som inte ryms hamnar på marken (i sin säck, med innehåll).
--
-- NYTT i v2:
--   * equip-slots: helmet/headset/nvg/mask/vest/backpack/clothes/primary1/primary2/secondary/melee
--   * primary2 kräver ryggsäck (användarorder). Tappar du ryggsäcken åker primary2 till bästa plats/marken.
--   * active = vapenslot i handen (1/2/3/scroll, 1 s cooldown); draw/holster-animation låser skjutning (busyUntil)
--   * vapenföremål bär `ammo` (patroner i magasinet). Reload tar ur ammo-stackar i riggen. Skott dras server-side.
--   * fickor: 4×1 (1-cells), kläder ger +pocketBonus
--   * onChanged-lyssnare (EquipmentVisuals ritar kroppen), onDeath packar ALLT till liket
--
-- PROJEKTION: efter varje mutation skrivs den platta listan till RaidInventoryService.setAll (ENDA skrivaren),
-- så extraktion/settle fortsätter fungera.

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local SSS = game:GetService("ServerScriptService")

local Grid = require(RS.Shared.Util.Grid)
local Items = require(RS.Shared.Config.Items)
local Gear = require(RS.Shared.Config.Gear)
local Guid = require(RS.Shared.Util.Guid)
local Remotes = require(RS.Shared.Net.Remotes)
local Telemetry = require(SSS.Core.Telemetry)
local RaidInventoryService = require(script.Parent.RaidInventoryService)
local LootWorldService = require(script.Parent.LootWorldService)

local GearService = {}

type Item = Grid.Item
type Container = Grid.Container

export type PlayerGear = {
	pockets: Container,
	vest: Container?,
	backpack: Container?,
	equip: { [string]: Item },
	active: string?,
	lastSwitch: number,
	busyUntil: number,
}

local gears: { [Player]: PlayerGear } = {}

-- Lyssnare: (player, g, kind: string, info: any). EquipmentVisuals hakar på.
local listeners: { (Player, PlayerGear, string, any) -> () } = {}
function GearService.onChanged(fn: (Player, PlayerGear, string, any) -> ())
	table.insert(listeners, fn)
end
local function notify(player: Player, g: PlayerGear, kind: string, info: any?)
	for _, fn in listeners do
		task.spawn(fn, player, g, kind, info)
	end
end

local function sizeOf(defId: string): (number, number)
	return Items.sizeOf(defId)
end

-- ============ GRUND ============
local function pocketWidth(g: PlayerGear?): number
	local w = Gear.POCKETS.w
	local clothes = g and g.equip.clothes
	if clothes then
		local def = Items.byId[clothes.def]
		if def and def.pocketBonus then
			w += def.pocketBonus
		end
	end
	return w
end

function GearService.ensure(player: Player): PlayerGear
	local g = gears[player]
	if not g then
		g = {
			pockets = Grid.new("pockets", Gear.POCKETS.w, Gear.POCKETS.h, Gear.POCKETS.maxCells),
			equip = {},
			active = nil,
			lastSwitch = 0,
			busyUntil = 0,
		}
		gears[player] = g
	end
	return g
end

function GearService.peek(player: Player): PlayerGear?
	return gears[player]
end

local function containerById(g: PlayerGear, id: string): Container?
	if id == "pockets" then
		return g.pockets
	elseif id == "vest" then
		return g.vest
	elseif id == "backpack" then
		return g.backpack
	end
	return nil
end
GearService.containerById = containerById

-- Var ligger uid? ("grid", container, item) | ("equip", slotId, item)
local function locate(g: PlayerGear, uid: string): (string?, any, Item?)
	for _, cid in { "pockets", "vest", "backpack" } do
		local c = containerById(g, cid)
		if c and c.items[uid] then
			return "grid", c, c.items[uid]
		end
	end
	for slotId, it in g.equip do
		if it.uid == uid then
			return "equip", slotId, it
		end
	end
	return nil, nil, nil
end
GearService.locate = locate

function GearService.newItem(defId: string, qty: number, fir: boolean): Item
	local it: any = { uid = Guid.newItemGuid(), def = defId, qty = qty, fir = fir, x = 0, y = 0, rot = 0 }
	local w = Items.weaponOf(defId)
	if w and not w.melee then
		it.ammo = w.magSize -- nya vapen spawnar med fullt magasin (dev/test); liket behåller verklig nivå
	end
	return it
end

-- Lyft ut ett föremål ur där det ligger (grid eller slot). Returnerar det.
local function detachUid(g: PlayerGear, uid: string): Item?
	local kind, holder, it = locate(g, uid)
	if not it then
		return nil
	end
	if kind == "grid" then
		Grid.remove(holder :: Container, uid)
	else
		g.equip[holder :: string] = nil
	end
	return it
end

-- ============ PLACERING ("bästa plats") ============
local function fillOrderFor(defId: string): { string }
	local w, h = sizeOf(defId)
	if w * h >= 4 then
		return Gear.FILL_ORDER_BIG
	end
	return Gear.FILL_ORDER
end

-- Slår ihop mot befintlig stack (samma def OCH samma fir), placerar sen resten i fyllnadsordning.
-- false => något är kvar; it.qty är då nedskrivet till exakt det som INTE rymdes.
local function absorb(g: PlayerGear, it: Item): boolean
	if Items.isStackable(it.def) then
		local maxStack = Items.maxStack(it.def)
		for _, cid in Gear.FILL_ORDER do
			local c = containerById(g, cid)
			if c then
				for _, other in c.items do
					if other.def == it.def and other.fir == it.fir and other.qty < maxStack then
						local move = math.min(maxStack - other.qty, it.qty)
						other.qty += move
						it.qty -= move
						if it.qty <= 0 then
							return true
						end
					end
				end
			end
		end
	end
	local iw, ih = sizeOf(it.def)
	for _, cid in fillOrderFor(it.def) do
		local c = containerById(g, cid)
		if c and Grid.allows(c, iw, ih) then
			local x, y, rot = Grid.firstFit(c, sizeOf, iw, ih)
			if x then
				Grid.place(c, it, x :: number, y :: number, rot :: number)
				return true
			end
		end
	end
	return false
end
GearService.absorb = absorb

-- ============ PROJEKTION + REPLIKERING ============
local function flatten(g: PlayerGear): { RaidInventoryService.Entry }
	local out = {}
	local function push(it: Item)
		table.insert(out, { def = it.def, qty = it.qty, fir = it.fir })
	end
	for _, cid in { "pockets", "vest", "backpack" } do
		local c = containerById(g, cid)
		if c then
			for _, it in c.items do
				push(it)
			end
		end
	end
	for _, it in g.equip do
		push(it)
	end
	return out
end

local function contPayload(c: Container, label: string): any
	local list = {}
	for _, it in c.items do
		table.insert(list, LootWorldService.itemPayload(it))
	end
	table.sort(list, function(a, b)
		if a.y ~= b.y then
			return a.y < b.y
		end
		return a.x < b.x
	end)
	return {
		id = c.id, label = label, w = c.w, h = c.h, maxCells = c.maxCells,
		used = Grid.used(c, sizeOf), cap = Grid.capacity(c), items = list,
	}
end

-- Pansar/HP-sammanfattning (Humanoid + CombatServer läser attribut; UI visar)
function GearService.armorSummary(g: PlayerGear): { armorClass: number, headArmorClass: number, bonusHp: number }
	local ac, hac, hp = 0, 0, 0
	local vest = g.equip.vest
	if vest then
		local a = Items.armorOf(vest.def)
		if a then
			ac = a.ac
			hp += a.hp
		end
	end
	local helm = g.equip.helmet
	if helm then
		local a = Items.armorOf(helm.def)
		if a then
			hac = a.ac
			hp += a.hp
		end
	end
	return { armorClass = ac, headArmorClass = hac, bonusHp = hp }
end

function GearService.snapshot(player: Player): any
	local g = GearService.ensure(player)
	local equip = {}
	for _, s in Gear.EQUIP_SLOTS do
		local it = g.equip[s.id]
		equip[s.id] = it and LootWorldService.itemPayload(it) or false
	end
	local avail = {}
	for _, s in Gear.EQUIP_SLOTS do
		avail[s.id] = (s.requires == nil) or (g.equip[s.requires] ~= nil)
	end
	return {
		v = 2,
		pockets = contPayload(g.pockets, Gear.POCKETS.label),
		vest = g.vest and contPayload(g.vest, Items.displayName((g.equip.vest :: Item).def)) or false,
		backpack = g.backpack and contPayload(g.backpack, Items.displayName((g.equip.backpack :: Item).def)) or false,
		equip = equip,
		slotsAvailable = avail,
		active = g.active or false,
		busyUntil = g.busyUntil,
		armor = GearService.armorSummary(g),
	}
end

function GearService.sync(player: Player)
	local g = GearService.ensure(player)
	RaidInventoryService.setAll(player, flatten(g)) -- ENDA skrivaren av projektionen
	if player.Parent then
		Remotes.fireClient("gear_state", player, GearService.snapshot(player))
	end
	notify(player, g, "sync", nil)
end

-- ============ DROPP ============
local function dropPos(player: Player): Vector3?
	local char = player.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if not root then
		return nil
	end
	local r = root :: BasePart
	return r.Position + r.CFrame.LookVector * Gear.DROP_FORWARD + Vector3.new(0, 0.5, 0)
end
GearService.dropPos = dropPos

local function dropLoose(player: Player, it: Item, pos: Vector3)
	local iw, ih = sizeOf(it.def)
	LootWorldService.spawn(pos, {
		w = iw, h = ih, kind = "ground", label = Items.displayName(it.def), defId = it.def,
		source = "player:" .. player.UserId, items = { it },
	})
	Telemetry.emit("gear_drop", { user_id = player.UserId, def = it.def, qty = it.qty, kind = "loose" })
end

-- En tappad väst/ryggsäck BEHÅLLER sitt innehåll och blir en markbehållare med samma rutnät.
local function dropGearItem(player: Player, bag: Item, contents: { Item }, pos: Vector3)
	local box = Items.containerOf(bag.def)
	if not box or #contents == 0 then
		dropLoose(player, bag, pos)
		for _, c in contents do
			dropLoose(player, c, pos)
		end
		return
	end
	local packed = { bag }
	for _, c in contents do
		table.insert(packed, c)
	end
	local bw, bh = sizeOf(bag.def)
	LootWorldService.spawn(pos, {
		w = math.max(box.w, bw), h = box.h + bh,
		kind = "gear", label = Items.displayName(bag.def), defId = bag.def,
		source = "player:" .. player.UserId, items = packed,
	})
	Telemetry.emit("gear_drop", {
		user_id = player.UserId, def = bag.def, qty = 1, kind = "container", n_contents = #contents,
	})
end

-- ============ TA EMOT ============
function GearService.acceptItem(player: Player, it: Item): boolean
	local g = GearService.ensure(player)
	local ok = absorb(g, it)
	GearService.sync(player) -- även vid false: delvis instackat är redan spelarens
	return ok
end

function GearService.receiveEntries(player: Player, entries: { RaidInventoryService.Entry }): { RaidInventoryService.Entry }
	local g = GearService.ensure(player)
	local leftovers = {}
	for _, e in entries do
		local qty = e.qty
		local fir = e.fir ~= false
		local stackable = Items.isStackable(e.def)
		local maxStack = Items.maxStack(e.def)
		while qty > 0 do
			local put = stackable and math.min(maxStack, qty) or 1
			local it = GearService.newItem(e.def, put, fir)
			if absorb(g, it) then
				qty -= put
			else
				qty -= (put - it.qty)
				table.insert(leftovers, { def = e.def, qty = qty, fir = fir })
				qty = 0
			end
		end
	end
	GearService.sync(player)
	return leftovers
end

-- Tar emot ett föremål till en EXAKT plats (drag-drop från låda). dest = container eller slot.
function GearService.acceptItemAt(player: Player, it: Item, destId: string, x: number?, y: number?, rot: number?): (boolean, string?)
	local g = GearService.ensure(player)
	if Gear.isEquipSlot(destId) then
		-- lägg in tillfälligt i riggen som "svävande" och använd equip-vägen
		local ok, err = GearService.equipItem(player, it, destId)
		return ok, err
	end
	local dest = containerById(g, destId)
	if not dest then
		return false, "no_container"
	end
	local iw, ih = sizeOf(it.def)
	if not Grid.allows(dest, iw, ih) then
		return false, "too_big"
	end
	local useRot = (rot == 1) and 1 or 0
	if x and y then
		local w, h = Grid.dims(iw, ih, useRot)
		if not Grid.fits(dest, sizeOf, w, h, x, y) then
			return false, "no_space"
		end
		Grid.place(dest, it, x, y, useRot)
	else
		local px, py, prot = Grid.firstFit(dest, sizeOf, iw, ih)
		if not px then
			return false, "no_space"
		end
		Grid.place(dest, it, px :: number, py :: number, prot :: number)
	end
	GearService.sync(player)
	return true, nil
end

-- ============ FLYTT (inom riggen) ============
function GearService.moveTo(player: Player, uid: string, destId: string, x: number?, y: number?, rot: number?): (boolean, string?)
	local g = GearService.ensure(player)
	local kind, holder, it = locate(g, uid)
	if not it then
		return false, "not_found"
	end
	if Gear.isEquipSlot(destId) then
		return GearService.equip(player, uid, destId)
	end
	local dest = containerById(g, destId)
	if not dest then
		return false, "no_container"
	end
	-- en bärd säck kan inte läggas i sig själv
	if kind == "equip" and (holder == "vest" or holder == "backpack") and holder == destId then
		return false, "unequip_first"
	end
	local iw, ih = sizeOf(it.def)
	if not Grid.allows(dest, iw, ih) then
		return false, "too_big"
	end
	local useRot = (rot == 1) and 1 or 0
	local skip = (kind == "grid" and holder == dest) and uid or nil
	local px, py, prot
	if x and y then
		local w, h = Grid.dims(iw, ih, useRot)
		if not Grid.fits(dest, sizeOf, w, h, x, y, skip) then
			-- stackning: släpps den på en stack av samma sort slås de ihop
			if Items.isStackable(it.def) then
				local occ = Grid.occupancy(dest, sizeOf, skip)
				local targetUid = occ[y * dest.w + x]
				local target = targetUid and dest.items[targetUid]
				if target and target.def == it.def and target.fir == it.fir and target.uid ~= it.uid then
					local maxStack = Items.maxStack(it.def)
					local move = math.min(maxStack - target.qty, it.qty)
					if move > 0 then
						target.qty += move
						it.qty -= move
						if it.qty <= 0 then
							detachUid(g, uid)
						end
						GearService.sync(player)
						return true, nil
					end
				end
			end
			return false, "no_space"
		end
		px, py, prot = x, y, useRot
	else
		px, py, prot = Grid.firstFit(dest, sizeOf, iw, ih, skip)
		if not px then
			return false, "no_space"
		end
	end
	-- en bärd säck som flyttas in i en container: innehållet måste först ut (rehome), annars dupe/förlust
	if kind == "equip" and (holder == "vest" or holder == "backpack") then
		local ok, err = GearService.unequip(player, holder :: string, true)
		if not ok then
			return false, err
		end
		-- unequip kan ha placerat säcken någonstans (eller på marken) — hitta den igen
		local k2, h2 = locate(g, uid)
		if k2 ~= "grid" then
			GearService.sync(player)
			return true, nil
		end
		Grid.remove(h2 :: Container, uid)
		if not Grid.fits(dest, sizeOf, Grid.dims(iw, ih, prot :: number), px :: number, py :: number) then
			px, py, prot = Grid.firstFit(dest, sizeOf, iw, ih)
			if not px then
				absorb(g, it)
				GearService.sync(player)
				return true, nil
			end
		end
		Grid.place(dest, it, px :: number, py :: number, prot :: number)
		GearService.sync(player)
		return true, nil
	end
	if kind == "equip" then
		-- vapen/hjälm ur slot till grid
		if g.active == holder then
			g.active = nil
		end
		g.equip[holder :: string] = nil
		GearService.reconcileSlots(player, g)
	else
		Grid.remove(holder :: Container, uid)
	end
	Grid.place(dest, it, px :: number, py :: number, prot :: number)
	GearService.sync(player)
	notify(player, g, "equip", nil)
	return true, nil
end

-- ============ UTRUSTA / TA AV ============
-- Gamla säckens innehåll försöker flytta in i det NYA utrymmet; resten hamnar på marken i säcken.
local function rehomeOld(player: Player, g: PlayerGear, bag: Item?, oldContents: { Item }, pos: Vector3)
	local orphans: { Item } = {}
	for _, oit in oldContents do
		if not absorb(g, oit) then
			table.insert(orphans, oit)
		end
	end
	if not bag then
		for _, o in orphans do
			dropLoose(player, o, pos)
		end
		return
	end
	if #orphans > 0 then
		dropGearItem(player, bag, orphans, pos)
	elseif not absorb(g, bag) then
		dropGearItem(player, bag, {}, pos)
	end
end

-- Explicit if/else på nilbara värden (dupe-läxan v1)
local function detachBag(g: PlayerGear, slot: string): (Item?, { Item })
	local bag: Item? = g.equip[slot]
	local cont: Container? = nil
	if slot == "vest" then
		cont = g.vest
		g.vest = nil
	else
		cont = g.backpack
		g.backpack = nil
	end
	g.equip[slot] = nil
	local contents: { Item } = {}
	if cont then
		for _, it in cont.items do
			table.insert(contents, it)
		end
	end
	return bag, contents
end

-- Slots vars krav inte längre uppfylls (primary2 utan ryggsäck) töms till bästa plats / marken
function GearService.reconcileSlots(player: Player, g: PlayerGear)
	for _, s in Gear.EQUIP_SLOTS do
		if s.requires and g.equip[s.id] and not g.equip[s.requires] then
			local it = g.equip[s.id]
			g.equip[s.id] = nil
			if g.active == s.id then
				g.active = nil
			end
			if not absorb(g, it) then
				local pos = dropPos(player)
				if pos then
					dropLoose(player, it, pos)
				end
			end
		end
	end
	-- fickbredd följer kläderna
	local want = pocketWidth(g)
	if g.pockets.w ~= want then
		local old = g.pockets
		local np = Grid.new("pockets", want, Gear.POCKETS.h, Gear.POCKETS.maxCells)
		local spill = {}
		for _, it in old.items do
			local x, y, rot = Grid.firstFit(np, sizeOf, 1, 1)
			if x then
				Grid.place(np, it, x :: number, y :: number, rot :: number)
			else
				table.insert(spill, it)
			end
		end
		g.pockets = np
		for _, it in spill do
			if not absorb(g, it) then
				local pos = dropPos(player)
				if pos then
					dropLoose(player, it, pos)
				end
			end
		end
	end
end

-- Sätter ett föremål (som INTE ligger i riggen, t.ex. lyft ur en låda) i en slot. Gammalt i sloten → bästa plats/marken.
function GearService.equipItem(player: Player, it: Item, slotId: string?): (boolean, string?)
	local g = GearService.ensure(player)
	local def = Items.byId[it.def]
	local want = def and def.equip
	if not want then
		return false, "not_equippable"
	end
	-- slot väljs: angiven eller första lediga som accepterar (primary1 före primary2)
	local slot: any = nil
	if slotId then
		slot = Gear.SLOT_BY_ID[slotId]
		if not slot or slot.accepts ~= want then
			return false, "wrong_slot"
		end
	else
		for _, s in Gear.EQUIP_SLOTS do
			if s.accepts == want and (s.requires == nil or g.equip[s.requires] ~= nil) then
				if g.equip[s.id] == nil then
					slot = s
					break
				end
				slot = slot or s
			end
		end
	end
	if not slot then
		return false, "no_slot"
	end
	if slot.requires and not g.equip[slot.requires] then
		return false, "needs_" .. slot.requires
	end
	local pos = dropPos(player)
	if not pos then
		return false, "no_character"
	end
	local box = Items.containerOf(it.def)
	if slot.id == "vest" or slot.id == "backpack" then
		if not box then
			return false, "not_equippable"
		end
		local oldBag, oldContents = detachBag(g, slot.id)
		it.x, it.y, it.rot = 0, 0, 0
		g.equip[slot.id] = it
		local maxCells = Gear.CONTAINER_MAXCELLS[slot.id]
		if slot.id == "vest" then
			g.vest = Grid.new("vest", box.w, box.h, maxCells)
		else
			g.backpack = Grid.new("backpack", box.w, box.h, maxCells)
		end
		rehomeOld(player, g, oldBag, oldContents, pos)
	else
		local old = g.equip[slot.id]
		it.x, it.y, it.rot = 0, 0, 0
		g.equip[slot.id] = it
		if old then
			if not absorb(g, old) then
				dropLoose(player, old, pos)
			end
		end
		if g.active == slot.id then
			g.active = nil -- nytt vapen i handen-sloten: håll tills spelaren drar det
		end
	end
	GearService.reconcileSlots(player, g)
	Telemetry.emit("gear_equip", { user_id = player.UserId, def = it.def, slot = slot.id })
	GearService.sync(player)
	notify(player, g, "equip", { slot = slot.id, def = it.def })
	return true, nil
end

function GearService.equip(player: Player, uid: string, slotId: string?): (boolean, string?)
	local g = GearService.ensure(player)
	local kind, holder, it = locate(g, uid)
	if not it then
		return false, "not_found"
	end
	local def = Items.byId[it.def]
	if not (def and def.equip) then
		return false, "not_equippable"
	end
	if slotId then
		local s = Gear.SLOT_BY_ID[slotId]
		if not s or s.accepts ~= def.equip then
			return false, "wrong_slot"
		end
		if s.requires and not g.equip[s.requires] then
			return false, "needs_" .. s.requires
		end
	end
	if kind == "equip" then
		if holder == slotId or slotId == nil then
			return false, "already_equipped"
		end
		-- byte mellan två slots av samma typ (primary1 <-> primary2)
		local other = g.equip[slotId :: string]
		g.equip[slotId :: string] = it
		g.equip[holder :: string] = other
		if g.active == holder then
			g.active = slotId
		elseif g.active == slotId then
			g.active = holder :: string
		end
		GearService.sync(player)
		notify(player, g, "equip", { slot = slotId, def = it.def })
		return true, nil
	end
	-- 1) lyft ut ur rutnätet FÖRST (kan ligga i den säck som byts ut)
	Grid.remove(holder :: Container, uid)
	local ok, err = GearService.equipItem(player, it, slotId)
	if not ok then
		-- tillbaka där det låg (eller bästa plats)
		if not absorb(g, it) then
			local pos = dropPos(player)
			if pos then
				dropLoose(player, it, pos)
			end
		end
		GearService.sync(player)
	end
	return ok, err
end

-- Tar av: till bästa plats; ryms inte → marken (säck MED innehåll)
function GearService.unequip(player: Player, slot: string, keepInRig: boolean?): (boolean, string?)
	local g = GearService.ensure(player)
	if not Gear.isEquipSlot(slot) then
		return false, "bad_slot"
	end
	local has = g.equip[slot]
	if not has then
		return false, "empty_slot"
	end
	local pos = dropPos(player)
	if not pos then
		return false, "no_character"
	end
	if slot == "vest" or slot == "backpack" then
		local bag, contents = detachBag(g, slot)
		GearService.reconcileSlots(player, g)
		rehomeOld(player, g, bag, contents, pos)
	else
		g.equip[slot] = nil
		if g.active == slot then
			g.active = nil
		end
		if not absorb(g, has) then
			dropLoose(player, has, pos)
		end
	end
	GearService.sync(player)
	notify(player, g, "equip", { slot = slot })
	return true, nil
end

-- ============ SLÄPPA ============
function GearService.dropUid(player: Player, uid: string): (boolean, string?)
	local g = GearService.ensure(player)
	local kind, holder, it = locate(g, uid)
	if not it then
		return false, "not_found"
	end
	local pos = dropPos(player)
	if not pos then
		return false, "no_character"
	end
	if kind == "equip" then
		local slot = holder :: string
		if slot == "vest" or slot == "backpack" then
			local bag, contents = detachBag(g, slot)
			GearService.reconcileSlots(player, g)
			dropGearItem(player, bag :: Item, contents, pos) -- BEHÅLLER innehållet
		else
			g.equip[slot] = nil
			if g.active == slot then
				g.active = nil
			end
			dropLoose(player, it, pos)
		end
	else
		Grid.remove(holder :: Container, uid)
		dropLoose(player, it, pos)
	end
	GearService.sync(player)
	notify(player, g, "equip", nil)
	return true, nil
end

-- Lyfter ut ett föremål ur riggen (för att lägga i en öppnad världsbehållare). Anroparen MÅSTE placera
-- eller ge tillbaka (GearService.acceptItem) utan yield — samma atomregel som LootWorldService.
function GearService.takeOut(player: Player, uid: string): (Item?, string?)
	local g = GearService.ensure(player)
	local kind, holder, it = locate(g, uid)
	if not it then
		return nil, "not_found"
	end
	if kind == "equip" then
		local slot = holder :: string
		if (slot == "vest" and g.vest and next(g.vest.items) ~= nil) or (slot == "backpack" and g.backpack and next(g.backpack.items) ~= nil) then
			return nil, "empty_it_first"
		end
		if slot == "vest" or slot == "backpack" then
			detachBag(g, slot)
			GearService.reconcileSlots(player, g)
		else
			g.equip[slot] = nil
			if g.active == slot then
				g.active = nil
			end
		end
	else
		Grid.remove(holder :: Container, uid)
	end
	return it, nil
end

-- ============ AKTIVT VAPEN ============
function GearService.activeWeapon(player: Player): (string?, Item?, any?)
	local g = gears[player]
	if not g or not g.active then
		return nil, nil, nil
	end
	local it = g.equip[g.active]
	if not it then
		g.active = nil
		return nil, nil, nil
	end
	return g.active, it, Items.weaponOf(it.def)
end

function GearService.isBusy(player: Player): boolean
	local g = gears[player]
	return g ~= nil and os.clock() < g.busyUntil
end

-- Välj vapen i handen (nil = händerna fria). Returnerar (ok, err, animInfo)
function GearService.setActive(player: Player, slotId: string?): (boolean, string?, any?)
	local g = GearService.ensure(player)
	local now = os.clock()
	if slotId ~= nil and not Gear.WEAPON_SLOT_SET[slotId] then
		return false, "bad_slot", nil
	end
	if slotId ~= nil and not g.equip[slotId] then
		return false, "empty_slot", nil
	end
	if slotId == g.active then
		return true, nil, nil
	end
	if now - g.lastSwitch < Gear.SWITCH_COOLDOWN or now < g.busyUntil then
		return false, "cooldown", nil
	end
	local prev = g.active
	g.active = slotId
	g.lastSwitch = now
	-- tidsprofil: hölstra gamla (om någon) + dra nya; busyUntil sätts av EquipmentVisuals via setBusy (känner timings)
	GearService.sync(player)
	notify(player, g, "active", { prev = prev, slot = slotId })
	return true, nil, { prev = prev, slot = slotId }
end

function GearService.setBusy(player: Player, untilTime: number)
	local g = GearService.ensure(player)
	g.busyUntil = math.max(g.busyUntil, untilTime)
end

-- Skott: drar en patron ur det aktiva vapnets magasin. Returnerar (ok, weaponDef, item)
function GearService.consumeShot(player: Player): (boolean, any?, Item?)
	local slot, it, w = GearService.activeWeapon(player)
	if not (slot and it and w) then
		return false, nil, nil
	end
	if w.melee then
		return true, w, it
	end
	local a = (it :: any).ammo or 0
	if a <= 0 then
		return false, w, it
	end
	(it :: any).ammo = a - 1
	return true, w, it
end

-- Reload: fyller magasinet ur ammo-stackar i riggen (väst → fickor → ryggsäck). Returnerar antal laddade.
function GearService.reloadActive(player: Player): (number, string?)
	local g = GearService.ensure(player)
	local slot, it, w = GearService.activeWeapon(player)
	if not (slot and it and w) or w.melee then
		return 0, "no_weapon"
	end
	local need = w.magSize - ((it :: any).ammo or 0)
	if need <= 0 then
		return 0, "full"
	end
	local loaded = 0
	for _, cid in { "vest", "pockets", "backpack" } do
		local c = containerById(g, cid)
		if c then
			for uid, st in c.items do
				if st.def == w.ammo and need > 0 then
					local take = math.min(st.qty, need)
					st.qty -= take
					need -= take
					loaded += take
					if st.qty <= 0 then
						Grid.remove(c, uid)
					end
				end
			end
		end
	end
	if loaded == 0 then
		return 0, "no_ammo"
	end
	(it :: any).ammo = ((it :: any).ammo or 0) + loaded
	GearService.sync(player)
	return loaded, nil
end

-- Förbrukning (ration/bandage): helar. Returnerar (ok, err)
function GearService.useUid(player: Player, uid: string): (boolean, string?)
	local g = GearService.ensure(player)
	local kind, holder, it = locate(g, uid)
	if not it or kind ~= "grid" then
		return false, "not_found"
	end
	local def = Items.byId[it.def]
	local heal = def and (def :: any).heal
	if not heal then
		return false, "not_usable"
	end
	local char = player.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not hum then
		return false, "no_character"
	end
	hum.Health = math.min(hum.MaxHealth, hum.Health + heal)
	it.qty -= 1
	if it.qty <= 0 then
		Grid.remove(holder :: Container, uid)
	end
	GearService.sync(player)
	return true, nil
end

-- ============ DÖD ============
-- Packar ALLT spelaren bar (slots + innehåll) till en lista och nollar riggen. Anroparen bygger liket.
function GearService.takeEverything(player: Player): { Item }
	local g = gears[player]
	if not g then
		return {}
	end
	local out: { Item } = {}
	for _, cid in { "pockets", "vest", "backpack" } do
		local c = containerById(g, cid)
		if c then
			for _, it in c.items do
				table.insert(out, it)
			end
		end
	end
	for _, it in g.equip do
		table.insert(out, it)
	end
	gears[player] = nil
	RaidInventoryService.setAll(player, {})
	if player.Parent then
		Remotes.fireClient("gear_state", player, GearService.snapshot(player))
	end
	notify(player, GearService.ensure(player), "cleared", nil)
	return out
end

-- ============ LIVSCYKEL ============
function GearService.clearPlayer(player: Player)
	gears[player] = nil
	RaidInventoryService.setAll(player, {}) -- projektionen får ALDRIG överleva riggen
	if player.Parent then
		Remotes.fireClient("gear_state", player, GearService.snapshot(player))
	end
	notify(player, GearService.ensure(player), "cleared", nil)
end

-- DEV/starter: ger en rigg utan att röra stashen.
function GearService.grantRig(player: Player, vestDef: string?, packDef: string?)
	local g = GearService.ensure(player)
	if vestDef and Items.containerOf(vestDef) then
		GearService.equipItem(player, GearService.newItem(vestDef, 1, true), "vest")
	end
	if packDef and Items.containerOf(packDef) then
		GearService.equipItem(player, GearService.newItem(packDef, 1, true), "backpack")
	end
	GearService.sync(player)
	local _ = g
end

-- DEV: ge ett föremål direkt (admin/test). Equippar om slot anges.
function GearService.grantItem(player: Player, defId: string, qty: number?, slotId: string?): (boolean, string?)
	if not Items.byId[defId] then
		return false, "unknown_def"
	end
	local it = GearService.newItem(defId, qty or 1, true)
	if slotId then
		return GearService.equipItem(player, it, slotId)
	end
	local ok = GearService.acceptItem(player, it)
	return ok, ok and nil or "no_space"
end

-- ============ TESTSTÖD ============
function GearService.debugFindUid(player: Player, defId: string): string?
	local g = GearService.ensure(player)
	for _, cid in { "pockets", "vest", "backpack" } do
		local c = containerById(g, cid)
		if c then
			for uid, it in c.items do
				if it.def == defId then
					return uid
				end
			end
		end
	end
	for _, it in g.equip do
		if it.def == defId then
			return it.uid
		end
	end
	return nil
end

function GearService.debugContainers(player: Player): { Container }
	local g = GearService.ensure(player)
	local out: { Container } = {}
	for _, cid in { "pockets", "vest", "backpack" } do
		local c = containerById(g, cid)
		if c then
			table.insert(out, c)
		end
	end
	return out
end

function GearService.debugQty(player: Player): number
	local g = GearService.ensure(player)
	local n = 0
	for _, e in flatten(g) do
		n += e.qty
	end
	return n
end

function GearService.start()
	local LootContainerService = require(script.Parent.LootContainerService)
	LootContainerService.receiver = function(player: Player, entries)
		return GearService.receiveEntries(player, entries)
	end
	-- Raidens slut (extrakt ELLER död) nollar riggen via InRaid-attributet (båda vägarna läser projektionen först).
	-- OBS: liket byggs av CorpseService i Humanoid.Died INNAN InRaid nollas (DevRaidFlow), så ingen dubbelhantering.
	local function hook(player: Player)
		player:GetAttributeChangedSignal("InRaid"):Connect(function()
			if player:GetAttribute("InRaid") == nil then
				GearService.clearPlayer(player)
			end
		end)
	end
	Players.PlayerAdded:Connect(hook)
	for _, p in Players:GetPlayers() do
		hook(p)
	end
	Players.PlayerRemoving:Connect(function(p)
		gears[p] = nil
	end)
end

return GearService
