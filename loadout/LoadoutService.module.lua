--!strict
-- LOADOUT (2026-09-06): det man tar PÅ SIG i stationen är det man spawnar med i raiden, och allt
-- man har på kroppen vid extraktet går ner i stashen.
-- Hör hemma i: ServerScriptService.Raid.LoadoutService  (ModuleScript) -- SAMMA fil i båda platserna.
--
-- TRE SANNINGAR, en per lager:
--   * profile.Data.stash        = vad man ÄGER. Data.InventoryService är enda skrivaren.
--   * profile.Data.loadout.rig  = vad man BÄR mellan raider: utrustningsslots + rutnätsinnehåll.
--                                 Skrivs HÄR (InventoryService.setRig) varje gång riggen i lobbyn
--                                 ändras. Instanser refererar stashens GUID (de ligger kvar i
--                                 stash.items men döljs i stashvyn); stackbara ligger som def+qty och
--                                 är då INTE längre i stash.stacks.
--   * GearService (live-riggen) = kroppen just nu. Byggs ur loadout.rig när profilen laddats i
--                                 lobbyn (LoadoutRuntime) och när raiden startar (RaidStartService).
--
-- VÄGAR:
--   lobby : stash -> rigg (takeFromStash), rigg -> stash (putToStash), varje riggändring -> capture.
--   raid  : entryParts = escrow (rig-GUID:er markeras in_raid, stackar bokförs som brought_stacks
--           utan att dras ur stashen igen) -> apply bygger riggen. Extrakt: rigExport = allt på
--           kroppen -> stashen (ExtractionSettle). Död: medhavt förstörs (RaidExitService), och
--           loadout.rig nollas i VARJE settle -- efter en raid står man alltid tom i stationen.
--
-- Magasinet följer med: rig-poster och stash-instanser bär `ammo` för skjutvapen. Ett vapen utan
-- ammo-fält (köpt/byggt) laddas fullt när det tas ur stashen, precis som GearService.newItem.

local RS = game:GetService("ReplicatedStorage")
local SSS = game:GetService("ServerScriptService")

local Items = require(RS.Shared.Config.Items)
local Gear = require(RS.Shared.Config.Gear)
local Guid = require(RS.Shared.Util.Guid)
local InventoryService = require(SSS.Data.InventoryService)
local PlayerDataService = require(SSS.Data.PlayerDataService)
local GearService = require(SSS.Raid.GearService)

local LoadoutService = {}

local CONTAINERS = { "pockets", "vest", "backpack" }
local CARRIERS = { "clothes", "vest", "backpack" } -- definierar utrymmet: tas på först
local STACK_ROW = "^stack:([%w_]+):(%d+)$"        -- StashService:s stackrader i payloaden

local applying: { [Player]: boolean } = {}

-- ---------------------------------------------------------------------------
-- Serialisering: live-rigg -> rig-post
-- ---------------------------------------------------------------------------
local function entryOf(it: any): any
	local e: any = {
		uid = Items.isStackable(it.def) and "" or (it.uid or ""),
		def = it.def, qty = it.qty or 1,
		x = it.x or 0, y = it.y or 0, rot = it.rot or 0,
		fir = it.fir == true,
	}
	if type(it.ammo) == "number" then
		e.ammo = it.ammo
	end
	return e
end

function LoadoutService.serialize(player: Player): any
	local rig = InventoryService.emptyRig()
	local g = GearService.peek(player)
	if not g then
		return rig
	end
	for slotId, it in g.equip do
		rig.equip[slotId] = entryOf(it)
	end
	for _, cid in CONTAINERS do
		local c = GearService.containerById(g, cid)
		if c then
			local list = {}
			for _, it in c.items do
				table.insert(list, entryOf(it))
			end
			table.sort(list, function(a, b)
				if a.y ~= b.y then
					return a.y < b.y
				end
				return a.x < b.x
			end)
			rig.grid[cid] = list
		end
	end
	return rig
end

-- Skriver live-riggen till profilen. Nej-svar: profilen saknas, raiden är aktiv (riggen är då
-- raidens, inte hemmets) eller apply() håller på att bygga.
function LoadoutService.capture(player: Player): boolean
	if applying[player] then
		return false
	end
	local data = PlayerDataService.getData(player)
	if not data or data.raid.active then
		return false
	end
	InventoryService.setRig(data, LoadoutService.serialize(player))
	return true
end

-- ---------------------------------------------------------------------------
-- apply: rig-post -> live-rigg
-- ---------------------------------------------------------------------------
-- `allow(guid)` avgör vilka instanser som får byggas (lobbyn: finns i stashen och är inte ute i
-- raid; raiden: markerad in_raid = just denna raid). Det som inte får/inte ryms räknas som dropped
-- och försvinner ur riggen -- det ligger då kvar i stashen (instans) eller är borta (stack som
-- inte rymdes: läggs tillbaka i stash.stacks).
-- Kräver en kropp (GearService.equipItem behöver dropPos).
function LoadoutService.apply(player: Player, allow: ((string) -> boolean)?): (number, number)
	local data = PlayerDataService.getData(player)
	if not data then
		return 0, 0
	end
	local rig = data.loadout and data.loadout.rig
	if type(rig) ~= "table" then
		return 0, 0
	end
	applying[player] = true
	local placed, dropped = 0, 0

	local function mk(e: any): any?
		local def = Items.byId[e.def]
		if not def then
			dropped += 1
			return nil
		end
		local it: any = { uid = "", def = e.def, qty = e.qty or 1, fir = e.fir == true, x = 0, y = 0, rot = 0 }
		if Items.isStackable(e.def) then
			it.uid = Guid.newItemGuid()
		else
			local guid = e.uid
			local inst = (type(guid) == "string" and guid ~= "") and data.stash.items[guid] or nil
			if not inst or (allow and not allow(guid)) then
				dropped += 1
				return nil
			end
			it.uid = guid
			it.qty = 1
		end
		local w = Items.weaponOf(e.def)
		if w and not w.melee then
			it.ammo = (type(e.ammo) == "number") and e.ammo or w.magSize
		end
		return it
	end

	local function stackBack(it: any)
		-- en stack som inte rymdes: tillbaka i förrådet, aldrig förångad
		if Items.isStackable(it.def) and (it.qty or 0) > 0 then
			InventoryService.addStack(data, it.def, it.qty)
		end
	end

	GearService.clearPlayer(player)

	-- 1. bärarna först (kläder/väst/ryggsäck definierar utrymmet)
	local doneSlots: { [string]: boolean } = {}
	for _, slot in CARRIERS do
		local e = rig.equip[slot]
		if e then
			doneSlots[slot] = true
			local it = mk(e)
			if it then
				if GearService.equipItem(player, it, slot) then
					placed += 1
				else
					dropped += 1
				end
			end
		end
	end
	for slot, e in rig.equip do
		if not doneSlots[slot] then
			local it = mk(e)
			if it then
				if GearService.equipItem(player, it, slot) then
					placed += 1
				else
					dropped += 1
				end
			end
		end
	end
	-- 2. rutnäten: exakt plats, annars bästa plats
	for _, cid in CONTAINERS do
		for _, e in rig.grid[cid] or {} do
			local it = mk(e)
			if it then
				local ok = GearService.acceptItemAt(player, it, cid, e.x, e.y, e.rot)
				if not ok then
					ok = GearService.acceptItem(player, it)
				end
				if ok then
					placed += 1
				else
					stackBack(it)
					dropped += 1
				end
			end
		end
	end

	applying[player] = nil
	GearService.sync(player)
	-- Riggen är nu sanningen igen: det som föll bort ska inte ligga kvar som löfte i profilen.
	if not data.raid.active then
		InventoryService.setRig(data, LoadoutService.serialize(player))
	end
	return placed, dropped
end

-- ---------------------------------------------------------------------------
-- Lobbyn: stash <-> rigg
-- ---------------------------------------------------------------------------
local function guard(player: Player): (any?, string?)
	local data = PlayerDataService.getData(player)
	if not data then
		return nil, "not_ready"
	end
	if data.raid.active then
		return nil, "in_raid"
	end
	if player:GetAttribute("OnStation") ~= true then
		return nil, "not_aboard"
	end
	if not player.Character then
		return nil, "no_character"
	end
	return data, nil
end

-- uid = stash-GUID eller en stackrad "stack:<def>:<n>" ur StashService-payloaden.
-- destId nil => bästa plats (tom matchande slot om det finns, annars rutnätet), annars exakt plats.
function LoadoutService.takeFromStash(player: Player, uid: string, destId: string?, x: number?, y: number?, rot: number?): string?
	local data, gerr = guard(player)
	if not data then
		return gerr
	end
	local it: any
	local stackDef, stackTake = nil, 0
	local rowDef, rowN = string.match(uid, STACK_ROW)
	if rowDef then
		local total = data.stash.stacks[rowDef] or 0
		if total <= 0 or not Items.byId[rowDef] then
			return "not_found"
		end
		local maxStack = Items.maxStack(rowDef)
		local nth = tonumber(rowN) or 1
		local qty = math.min(maxStack, total - (nth - 1) * maxStack)
		if qty <= 0 then
			return "not_found"
		end
		it = GearService.newItem(rowDef, qty, false)
		stackDef, stackTake = rowDef, qty
	else
		local inst = data.stash.items[uid]
		if not inst then
			return "not_found"
		end
		if inst.in_raid ~= "" then
			return "in_raid"
		end
		if InventoryService.rigGuids(data)[uid] then
			return "already_worn"
		end
		it = { uid = uid, def = inst.def, qty = 1, fir = inst.fir == true, x = 0, y = 0, rot = 0 }
		local w = Items.weaponOf(inst.def)
		if w and not w.melee then
			it.ammo = (type(inst.ammo) == "number") and inst.ammo or w.magSize
		end
	end

	local ok, err = false, nil
	if destId then
		ok, err = GearService.acceptItemAt(player, it, destId, x, y, rot)
	else
		local def = Items.byId[it.def]
		local want = def and def.equip
		if want then
			local g = GearService.ensure(player)
			for _, s in Gear.EQUIP_SLOTS do
				if s.accepts == want and g.equip[s.id] == nil and (s.requires == nil or g.equip[s.requires] ~= nil) then
					ok = GearService.equipItem(player, it, s.id)
					break
				end
			end
		end
		if not ok then
			local before = it.qty
			ok = GearService.acceptItem(player, it)
			if not ok and stackTake > 0 and it.qty < before then
				-- delvis instackat (absorb skriver ner it.qty till resten): det som gick in är spelarens
				stackTake = before - it.qty
				ok = true
			end
		end
	end
	if not ok then
		return err or "no_space"
	end
	if stackDef and stackTake > 0 then
		InventoryService.removeStack(data, stackDef, stackTake)
	end
	LoadoutService.capture(player)
	return nil
end

-- Av med det: instanser är redan stashens (GUID) och syns igen så fort riggen inte bär dem;
-- stackar läggs tillbaka i stash.stacks; en instans utan stash-identitet (dev/admin) skapas.
function LoadoutService.putToStash(player: Player, uid: string): string?
	local data, gerr = guard(player)
	if not data then
		return gerr
	end
	local it, terr = GearService.takeOut(player, uid)
	if not it then
		return terr or "not_found"
	end
	local item: any = it
	if Items.isStackable(item.def) then
		InventoryService.addStack(data, item.def, item.qty or 1)
	elseif data.stash.items[item.uid] then
		if type(item.ammo) == "number" then
			InventoryService.setAmmo(data, item.uid, item.ammo)
		end
	else
		local id, cerr = InventoryService.createInstance(data, { def = item.def, fir = item.fir, ammo = item.ammo }, "loadout_put", nil)
		if not id then
			-- stashen full: tillbaka på kroppen, aldrig borta
			if not GearService.acceptItem(player, it) then
				GearService.equipItem(player, it, nil)
			end
			return cerr or "stash_full"
		end
	end
	GearService.sync(player)
	LoadoutService.capture(player)
	return nil
end

-- ---------------------------------------------------------------------------
-- Raiden
-- ---------------------------------------------------------------------------
-- ENTRY: instanser (GUID:er som finns i stashen och inte redan är ute) + stackar per def.
-- Stackarna är redan ute ur stash.stacks sedan påtagningen -> "held" i RaidEntryService.commit.
function LoadoutService.entryParts(data: any): ({ string }, { [string]: number })
	local guids: { string } = {}
	local held: { [string]: number } = {}
	local rig = data.loadout and data.loadout.rig
	if type(rig) ~= "table" then
		return guids, held
	end
	local seen: { [string]: boolean } = {}
	local function visit(e: any)
		if Items.isStackable(e.def) then
			held[e.def] = (held[e.def] or 0) + (e.qty or 1)
		elseif type(e.uid) == "string" and e.uid ~= "" and not seen[e.uid] then
			local inst = data.stash.items[e.uid]
			if inst and inst.in_raid == "" then
				seen[e.uid] = true
				table.insert(guids, e.uid)
			end
		end
	end
	for _, e in rig.equip or {} do
		visit(e)
	end
	for _, cid in CONTAINERS do
		for _, e in (rig.grid and rig.grid[cid]) or {} do
			visit(e)
		end
	end
	return guids, held
end

-- EXTRAKT: allt på kroppen just nu, med uid (medhavda instanser har stashens GUID).
function LoadoutService.rigExport(player: Player): { any }
	local out: { any } = {}
	local g = GearService.peek(player)
	if not g then
		return out
	end
	local function push(it: any)
		table.insert(out, { uid = it.uid, def = it.def, qty = it.qty or 1, fir = it.fir == true, ammo = it.ammo })
	end
	for _, cid in CONTAINERS do
		local c = GearService.containerById(g, cid)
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

return LoadoutService
