--!strict
-- FAS 1 EKONOMI (08-31): SPAWN-TABELLER — viktad lootfördelning per KARTA (loot_table_id
-- ur Config.Maps), ZON (AABB i världskoordinater) och BEHÅLLARTYP (crate/chest/supply).
--
-- Modellen: en rullning väljer först BUCKET (kategori, viktad), sedan föremål INOM
-- kategorin via ValueModel.rollWeighted (dyrt = sällsynt). Prisrullen (vapen/plagg)
-- väljer först TIERBAND enligt explicita procent — HÄR sitter ratten för hur ofta
-- epic (T3) och legendary (T4) faller — och sedan föremål inom bandet, viktat.
-- Tomt band faller nedåt (T4-önskan utan T4-pool ger T3 osv), aldrig tyst ingenting.
--
-- Nya kartor/zoner är RADER här, aldrig ny kod i tjänsterna. CrateService och
-- WorldItemService anropar roll(); LootWorldService förblir en ren renderare av
-- vad anroparen ger den (medvetet — den ska inte veta något om sannolikheter).

local RS = game:GetService("ReplicatedStorage")
local Items = require(script.Parent.Items)

local LootTables = {}

export type Entry = { def: string, qty: number }
export type Bucket = { w: number, cat: string, qty: { number }? } -- qty = {min, max}
export type RollSpec = {
	rolls: { number },                         -- {min, max} grundrullar
	buckets: { Bucket },
	prize: { chance: number, tiers: { number } }?, -- tiers = {T1, T2, T3, T4} vikter (summerar fritt)
}

-- Tills matchmakern sätter karta per raid är EN karta live.
LootTables.ACTIVE = "t1_scrapyard"

-- =============================== TABELLERNA =================================
-- qty-intervallen speglar CrateServices gamla beteende (ammo 10..40, smått 1..2, granat 1).
local CRATE_DEFAULT: RollSpec = {
	rolls = { 2, 4 },
	buckets = {
		{ w = 50, cat = "ammo", qty = { 10, 40 } },
		{ w = 28, cat = "med", qty = { 1, 2 } },
		{ w = 12, cat = "mat", qty = { 1, 1 } },
		{ w = 10, cat = "grenade", qty = { 1, 1 } },
	},
	-- 30 % pris som förut; banden är ratten: T3 (epic) 12 %, T4 (legendary) 3 % av prisen.
	prize = { chance = 0.30, tiers = { 55, 30, 12, 3 } },
}

local CHEST_DEFAULT: RollSpec = {
	rolls = { 3, 5 },
	buckets = {
		{ w = 45, cat = "ammo", qty = { 15, 40 } },
		{ w = 30, cat = "med", qty = { 1, 2 } },
		{ w = 15, cat = "mat", qty = { 1, 2 } },
		{ w = 10, cat = "grenade", qty = { 1, 1 } },
	},
	prize = { chance = 0.40, tiers = { 50, 32, 14, 4 } },
}

-- Försyningslåda (spawnens ammolåda): ammotung, ingen prisrulle.
local SUPPLY_DEFAULT: RollSpec = {
	rolls = { 5, 7 },
	buckets = {
		{ w = 75, cat = "ammo", qty = { 20, 60 } },
		{ w = 18, cat = "med", qty = { 1, 3 } },
		{ w = 7, cat = "grenade", qty = { 1, 2 } },
	},
}

export type Zone = { box: { min: { number }, max: { number } }, [string]: any }
export type Table = { default: { [string]: RollSpec }, zones: { [string]: Zone } }

local TABLES: { [string]: Table } = {
	t1_scrapyard = {
		default = { crate = CRATE_DEFAULT, chest = CHEST_DEFAULT, supply = SUPPLY_DEFAULT },
		zones = {
			-- Spawngården (spawnplattan + Crates_0821 + testlådan): snällare, mer med/ammo,
			-- lite lägre prischans — nybörjarytan ska inte vara den bästa lootrundan.
			spawn_yard = {
				box = { min = { 3940, 400 }, max = { 4120, 660 } }, -- {x, z}
				crate = {
					rolls = { 2, 4 },
					buckets = {
						{ w = 55, cat = "ammo", qty = { 10, 40 } },
						{ w = 35, cat = "med", qty = { 1, 2 } },
						{ w = 10, cat = "mat", qty = { 1, 1 } },
					},
					prize = { chance = 0.22, tiers = { 65, 27, 7, 1 } },
				} :: RollSpec,
			},
		},
	},
	-- P12-kartorna ärver default tills de tunas: rader, inte kod.
	t2_substation = {
		default = { crate = CRATE_DEFAULT, chest = CHEST_DEFAULT, supply = SUPPLY_DEFAULT },
		zones = {},
	},
	t3_deepsite = {
		default = { crate = CRATE_DEFAULT, chest = CHEST_DEFAULT, supply = SUPPLY_DEFAULT },
		zones = {},
	},
}

-- =============================== POOLER =====================================
-- Byggs en gång ur katalogen. Endast defs med modellnyckel (key) kan visas i världen.
local catPools: { [string]: { string } }? = nil
local tierPools: { [number]: { string } }? = nil

local function buildPools()
	if catPools and tierPools then
		return
	end
	local cats: { [string]: { string } } = {}
	local tiers: { [number]: { string } } = { {}, {}, {}, {} }
	for _, d in Items.defs do
		if not d.key then
			continue
		end
		local c = d.category or "?"
		if not cats[c] then
			cats[c] = {}
		end
		table.insert(cats[c], d.id)
		-- prispoolen: vapen och bärbart (samma urval som CrateServices gamla prizes())
		if d.category == "weapon" or d.equip ~= nil then
			local t = math.clamp(d.tier or 1, 1, 4)
			table.insert(tiers[t], d.id)
		end
	end
	catPools = cats
	tierPools = tiers
end

local function pickIn(pool: { string }?, rng: Random): string?
	if not pool or #pool == 0 then
		return nil
	end
	local VM = (Items :: any).ValueModel
	if VM then
		local id = VM.rollWeighted(Items.byId, pool, rng)
		if id then
			return id
		end
	end
	return pool[rng:NextInteger(1, #pool)]
end

-- ============================== UPPSLAG =====================================
function LootTables.forMap(mapId: string): string
	local Maps = require(script.Parent.Maps) :: any
	local m = Maps[mapId]
	return (m and m.loot_table_id) or LootTables.ACTIVE
end

-- Zon ur världsposition (XZ-AABB). Okänd tabell eller ingen träff => "default".
function LootTables.zoneAt(tableId: string, pos: Vector3): string
	local t = TABLES[tableId]
	if not t then
		return "default"
	end
	for name, z in t.zones do
		local mn, mx = z.box.min, z.box.max
		if pos.X >= mn[1] and pos.X <= mx[1] and pos.Z >= mn[2] and pos.Z <= mx[2] then
			return name
		end
	end
	return "default"
end

local function specFor(tableId: string, zone: string, kind: string): RollSpec?
	local t = TABLES[tableId] or TABLES[LootTables.ACTIVE]
	if not t then
		return nil
	end
	local z = t.zones[zone]
	local spec = z and (z :: any)[kind]
	return (spec :: RollSpec?) or t.default[kind]
end

-- =============================== RULLEN =====================================
local function pickBucket(buckets: { Bucket }, rng: Random): Bucket
	local total = 0
	for _, b in buckets do
		total += b.w
	end
	local r = rng:NextNumber() * total
	for _, b in buckets do
		r -= b.w
		if r <= 0 then
			return b
		end
	end
	return buckets[#buckets]
end

local function pickPrizeTier(tiers: { number }, rng: Random): number
	local total = 0
	for _, w in tiers do
		total += w
	end
	local r = rng:NextNumber() * total
	for t, w in tiers do
		r -= w
		if r <= 0 then
			return t
		end
	end
	return 1
end

function LootTables.roll(tableId: string, zone: string, kind: string, rng: Random?): { Entry }
	buildPools()
	local R = rng or Random.new()
	local spec = specFor(tableId, zone, kind)
	local out: { Entry } = {}
	if not spec then
		return out
	end
	for _ = 1, R:NextInteger(spec.rolls[1], spec.rolls[2]) do
		local b = pickBucket(spec.buckets, R)
		local id = pickIn((catPools :: any)[b.cat], R)
		if id then
			local q = b.qty and R:NextInteger(b.qty[1], b.qty[2]) or 1
			-- granater stackar inte upp av en slump högre än maxstacken
			q = math.min(q, Items.maxStack(id))
			table.insert(out, { def = id, qty = q })
		end
	end
	local prize = spec.prize
	if prize and R:NextNumber() < prize.chance then
		local want = pickPrizeTier(prize.tiers, R)
		-- tomt band faller nedåt — en T4-önskan utan T4-pool ger T3, aldrig ingenting
		for t = want, 1, -1 do
			local id = pickIn((tierPools :: any)[t], R)
			if id then
				table.insert(out, { def = id, qty = 1 })
				break
			end
		end
	end
	return out
end

-- Monte Carlo-hjälpare för tuning/röktest: från n rullningar, hur föll defs/tiers ut?
function LootTables.debugDistribution(tableId: string, zone: string, kind: string, n: number, seed: number?)
	buildPools()
	local R = Random.new(seed or 20260831)
	local byDef: { [string]: number } = {}
	local byTier: { [number]: number } = { 0, 0, 0, 0 }
	local entries = 0
	for _ = 1, n do
		for _, e in LootTables.roll(tableId, zone, kind, R) do
			entries += 1
			byDef[e.def] = (byDef[e.def] or 0) + 1
			local d = Items.byId[e.def]
			if d and (d.category == "weapon" or d.equip ~= nil) then
				byTier[math.clamp(d.tier or 1, 1, 4)] += 1
			end
		end
	end
	return { byDef = byDef, prizeByTier = byTier, entries = entries }
end

return LootTables
