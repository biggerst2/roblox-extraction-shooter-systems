--!strict
-- VALUEMODEL (2026-08-31) — VÄRDE och RARITET ur en FORMEL, aldrig handsatt per föremål.
--
-- VARFÖR: base_value och tier var två oberoende handsatta tal i Arsenal/Items. De kunde
-- (och gjorde) säga emot varandra: två ryggsäckar med IDENTISK container (5×6) var prissatta
-- 2900 respektive 4200. Utan en formel finns ingen prissättning, ingen spawn-vikt, ingen
-- epic/legendary-färg och ingen questbelöning som går att härleda.
--
-- KEDJAN: stats -> power -> value -> tier -> {säljpris, raritetsfärg, spawn-vikt, questbelöning}
--   power  = mekanisk styrka räknad UR föremålets egna stats (damage/rpm/spread/ac/hp/container...)
--   value  = CAL[klass].k * power ^ CAL[klass].e      (log-log-kalibrerad, se KALIBRERING nedan)
--   tier   = vilket band `value` faller i (TIER_MIN). Raritetsfärgen i UI:t är samma tal.
--
-- KALIBRERING: konstanterna k/e är minsta-kvadrat-anpassade i log-rummet mot den GAMLA
-- handsatta katalogen, så den totala ekonomiska skalan inte hoppar. R²(log) per klass:
--   gun 0.899 (n=22) | head 0.943 (n=8) | carry 0.832 (n=16) | med 0.886 (n=4)
-- Full residual table: written by calibrate.py to calibration_report.txt
-- The script that computed them: calibrate.py in this folder (plain offline maths).
--
-- INGENTING GÅR FÖRLORAT: apply() sparar de gamla talen som `authored_value`/`authored_tier`
-- på varje def. Sätt ValueModel.ENABLED = false för att köra på de handsatta talen igen.
--
-- BEROENDEN: INGA. Items kräver denna modul — den får aldrig kräva Items (cykel).

local ValueModel = {}

ValueModel.VERSION = 1
ValueModel.ENABLED = true

-- ============================================================================
-- 1. KALIBRERADE KONSTANTER    value = k * power^e
-- ============================================================================
ValueModel.CAL = ({
	gun   = { k = 80.1014, e = 0.6343 }, -- R²(log) 0.899, n=22 skjutvapen
	melee = { k = 10.6800, e = 0.6343 }, -- eget ankare (n=1): knife power 45.35 -> 120
	head  = { k = 32.4460, e = 1.2472 }, -- R²(log) 0.943, n=8 hjälm/mask/headset/nvg
	carry = { k = 6.3728,  e = 1.4196 }, -- R²(log) 0.832, n=16 västar + ryggsäckar
	med   = { k = 0.4201,  e = 1.7664 }, -- R²(log) 0.886, n=4
} :: { [string]: { k: number, e: number } })

-- NYTTOVÄRDE för föremål vars värde INTE är ballistiskt (optik/ljud/filter/plagg).
-- EN dokumenterad ratt per föremål — ersätter TVÅ oberoende handsatta tal (value + tier).
ValueModel.UTIL = ({
	nvg_quad = 46.0,      -- mörkerseende: hela värdet ligger i sikten, noll ac/hp
	headset  = 6.0,       -- riktningshörsel
	mask_gp5 = 2.0,       -- filter (ingen mekanik kopplad ännu)
	suit_jumpsuit = 1.0,  -- kläder: värdet ligger i pocketBonus, se carryPower
} :: { [string]: number })

-- SKROTVÄRDE för rena ekonomi-föremål (mat/key/grenade). De har INGA mekaniska stats att
-- härleda ur — deras värde ÄR ekonomiskt. Enheten är "skrotenheter": 1.0 = en scrap_metal.
-- TODO när craftning byggs: worth ska räknas ur receptets output i stället för sättas här.
ValueModel.WORTH_UNIT = 45 -- scrip per skrotenhet
ValueModel.WORTH = ({
	scrap_metal      = 1.0,
	wire_bundle      = 2.9,
	circuit_core     = 10.7,
	relay_spindle    = 42.0,
	plate_ar500      = 20.0,
	radio_a7b        = 14.4,
	radio_mil        = 40.0,
	site_access_chip = 66.7,
	m67              = 5.8,  -- granat: får riktig power när sprängstats finns
	ammo_box_t1      = 1.35,
} :: { [string]: number })

-- AMMO är en DESIGNREGEL, inte en regression: patronens värde följer PATRONENS egen kraft
-- (skada × pellets^0.5 × penetration) hos de vapen som skjuter den — INTE deras DPS.
-- (Regression mot de gamla ammopriserna gav R² 0.04: de följde ingenting alls. Och en
-- DPS-driven ammoprissättning gjorde magnum/7.92 billigare än 9 mm, vilket är orimligt:
-- en grov patron är dyr även i ett långsamt vapen.)
ValueModel.AMMO = {
	K = 3.0,    -- scrip för en REF-patron (9 mm)
	E = 1.0,
	REF = 23.0, -- referens-patronkraft = 9 mm pistolammo
	FALLBACK_POWER = 23.0, -- ammo utan känd konsument (ammo_t1)
}

-- ============================================================================
-- 2. TIER = VÄRDEBAND. Ett enda tal styr raritetsfärg, säljfaktor och utbudsband.
-- ============================================================================
-- OBS: `tier` betydde tidigare tre olika saker samtidigt — era ("t1 = gammalt" i Arsenal),
-- utbudsband (Economy.VENDOR_SELLS_MAX_TIER) och raritetsfärg (InventoryClient TIER_NAMES).
-- Här blir det ETT: värdeband. Eran försvinner inte — den sitter redan i stats (gamla vapen
-- har sämre spread/bloom/reload) och går därför in i värdet av sig själv.
ValueModel.TIER_MIN = { 0, 600, 1800, 3600 }
ValueModel.TIER_NAMES = { "Common", "Uncommon", "Rare", "Epic" }
-- Representativt värde per band — används för questbelöningar och budgetering.
ValueModel.TIER_REF = { 300, 1000, 2500, 4500 }

-- Ammo tiras på PENETRATION, inte på styckpris: en patron kostar 3–14 scrip och skulle
-- annars alltid hamna i band 1. Pen-stegen är dessutom det Economy.AMMO_PRICE redan nycklar på.
ValueModel.AMMO_TIER_FROM_PEN = true

-- ============================================================================
-- 3. SPAWN-VIKT: sällsynthet = låg vikt. Kallas av lootrullningarna.
-- ============================================================================
ValueModel.SPAWN = {
	REF_VALUE = 300.0,
	E = 0.55,
	CATEGORY = ({
		ammo = 1.00, med = 0.80, mat = 0.70, grenade = 0.50,
		armor = 0.45, weapon = 0.35, key = 0.05,
	} :: { [string]: number }),
}

-- ============================================================================
-- 4. POWER-FUNKTIONER
-- ============================================================================
local function clamp(x: number, lo: number, hi: number): number
	return math.max(lo, math.min(hi, x))
end

-- Skjutvapen/närstrid. Läser def.weapon (Arsenal-formatet).
function ValueModel.weaponPower(w: { [string]: any }): number
	local pellets = math.max(1, (w.pellets :: number?) or 1)
	local rpm = math.max(1, (w.rpm :: number?) or 600)
	local rps = rpm / 60
	local shot = ((w.damage :: number?) or 1) * pellets -- skada per avfyrning, alla pellets
	local mag = math.max(1, (w.magSize :: number?) or 1)
	local reload = (w.reloadTime :: number?) or 2.2

	local burst = shot * rps
	local sustained = shot * mag / ((mag / rps) + reload)
	local dps = 0.35 * burst + 0.65 * sustained

	-- HAGEL: spridningen ÄR vapnet. Straffa konen per pellet, inte som helhet.
	local spreadEff = ((w.spreadDeg :: number?) or 1.0) / (pellets ^ 0.75)
	local acc = 1 / (1 + 0.30 * spreadEff + 0.80 * ((w.bloomAdd :: number?) or 0.3))
	local rng = 1 + 0.30 * math.log(math.max(40, (w.range :: number?) or 300) / 150) / math.log(4)
	local pen = 1 + 0.22 * (((w.ammoPen :: number?) or 1) - 1)
	local sup = w.suppressed and 1.12 or 1.0
	local alpha = 1 + 0.60 * math.min(1, shot / 100) -- engångsdödlighet mot 100 HP

	return math.max(0.01, dps * acc * rng * pen * sup * alpha)
end

-- Huvudutrustning: hjälm/mask/headset/nvg. Skydd dominerar, nytta för icke-ballistiskt.
function ValueModel.headPower(def: { [string]: any }): number
	local a = def.armor
	local ac = (a and a.ac) or def.armor_class or 0
	local hp = (a and a.hp) or 0
	return 1 + 3.2 * (ac ^ 1.6) + 0.55 * hp + (ValueModel.UTIL[def.id] or 0)
end

-- Bärsystem: västar, ryggsäckar, kläder. Kapacitet är superlinjär (den är hela lootekonomin).
function ValueModel.carryPower(def: { [string]: any }): number
	local a = def.armor
	local ac = (a and a.ac) or def.armor_class or 0
	local hp = (a and a.hp) or 0
	local c = def.container
	local area = c and (c.w * c.h) or 0
	local pockets = def.pocketBonus or 0
	return 1 + 8.0 * (ac ^ 1.6) + 0.30 * hp + 0.85 * (area ^ 1.25) + 3.0 * pockets
		+ (ValueModel.UTIL[def.id] or 0)
end

-- Patronens egen kraft, räknad ur ett vapen som skjuter den.
function ValueModel.roundPower(w: { [string]: any }): number
	local pellets = math.max(1, (w.pellets :: number?) or 1)
	local dmg = ((w.damage :: number?) or 1) * math.sqrt(pellets)
	local pen = 1 + 0.35 * (((w.ammoPen :: number?) or 1) - 1)
	return math.max(0.01, dmg * pen)
end

-- Vilken värdekurva föremålet ligger på.
function ValueModel.classOf(def: { [string]: any }): string
	-- Explicit skrotvärde vinner alltid: ammo_box_t1 är en LÅDA, inte en lös patron.
	if ValueModel.WORTH[def.id] ~= nil then
		return "worth"
	end
	local cat = def.category
	if cat == "weapon" then
		local w = def.weapon
		if w and w.melee then
			return "melee"
		end
		return "gun"
	elseif cat == "armor" then
		local slot = def.equip
		if slot == "helmet" or slot == "mask" or slot == "headset" or slot == "nvg" then
			return "head"
		end
		return "carry" -- vest | backpack | clothes
	elseif cat == "med" then
		return "med"
	elseif cat == "ammo" then
		return "ammo"
	end
	return "worth" -- mat | key | grenade | okänt
end

function ValueModel.power(def: { [string]: any }, ctx: { [string]: any }?): number
	local class = ValueModel.classOf(def)
	if class == "gun" or class == "melee" then
		local w = def.weapon
		if not w then
			-- Vapen utan statblock (P0:s smg_t1): rutnätsytan som grov proxy.
			-- Kalibrerad så en 3×1 skrot-SMG landar på ~800 scrip (dess gamla pris).
			local g = def.grid
			return 20 + 6 * ((g and g.w * g.h) or 4)
		end
		return ValueModel.weaponPower(w)
	elseif class == "head" then
		return ValueModel.headPower(def)
	elseif class == "carry" then
		return ValueModel.carryPower(def)
	elseif class == "med" then
		return math.max(1, def.heal or 1)
	elseif class == "ammo" then
		local m = ctx and ctx.ammoPower
		return (m and m[def.id]) or ValueModel.AMMO.FALLBACK_POWER
	end
	return math.max(0.01, ValueModel.WORTH[def.id] or 1.0)
end

-- ============================================================================
-- 5. VÄRDE, TIER, RARITET, SPAWN-VIKT
-- ============================================================================
function ValueModel.valueOf(def: { [string]: any }, ctx: { [string]: any }?): number
	local class = ValueModel.classOf(def)
	local p = ValueModel.power(def, ctx)
	if class == "ammo" then
		local A = ValueModel.AMMO
		return math.max(1, math.floor(A.K * (p / A.REF) ^ A.E + 0.5))
	elseif class == "worth" then
		return math.max(1, math.floor(ValueModel.WORTH_UNIT * p + 0.5))
	end
	local c = ValueModel.CAL[class]
	if not c then
		return math.max(1, math.floor(p + 0.5))
	end
	return math.max(1, math.floor(c.k * p ^ c.e + 0.5))
end

function ValueModel.tierOf(def: { [string]: any }, value: number): number
	if ValueModel.AMMO_TIER_FROM_PEN and def.category == "ammo" then
		return clamp(math.floor(def.ammo_pen or 1), 1, 4)
	end
	local t = 1
	for i, lo in ValueModel.TIER_MIN do
		if value >= lo then
			t = i
		end
	end
	return t
end

function ValueModel.rarityName(tier: number): string
	return ValueModel.TIER_NAMES[clamp(math.floor(tier), 1, 4)] or "Common"
end

-- Relativ sannolikhetsvikt i en lootrullning. Dyrare = sällsyntare.
function ValueModel.spawnWeight(def: { [string]: any }): number
	local S = ValueModel.SPAWN
	local v = math.max(1, def.base_value or 1)
	local catMult = S.CATEGORY[def.category] or 0.4
	return catMult * (S.REF_VALUE / v) ^ S.E
end

-- Väger en lista def-id:n och drar ett. rng valfri (Random-objekt).
function ValueModel.rollWeighted(byId: { [string]: any }, ids: { string }, rng: Random?): string?
	local total = 0
	local weights: { [number]: number } = {}
	for i, id in ids do
		local d = byId[id]
		local w = d and ValueModel.spawnWeight(d) or 0
		weights[i] = w
		total += w
	end
	if total <= 0 then
		return ids[1]
	end
	local pick = (rng and rng:NextNumber() or math.random()) * total
	for i, id in ids do
		pick -= weights[i]
		if pick <= 0 then
			return id
		end
	end
	return ids[#ids]
end

-- Questbelöning i scrip: n föremål av band `tier` värda TIER_REF.
function ValueModel.questScrip(tier: number, n: number?): number
	local ref = ValueModel.TIER_REF[clamp(math.floor(tier), 1, 4)] or 300
	return math.floor(ref * (n or 1) + 0.5)
end

-- ============================================================================
-- 6. APPLY — skriver base_value/tier på hela katalogen. Anropas EN gång ur Items.
-- ============================================================================
-- Returnerar en rapport så avvikelser går att granska i stället för att ske i tysthet.
function ValueModel.apply(defs: { any }): { any }
	local report = { changed = 0, tierMoved = 0, rows = {}, enabled = ValueModel.ENABLED }
	if not ValueModel.ENABLED then
		return report
	end

	-- Pass 1: vapenpower per ammosort (ammo prissätts ur vad som skjuter den).
	local sums: { [string]: number } = {}
	local counts: { [string]: number } = {}
	for _, d in defs do
		local w = d.weapon
		if w and w.ammo and not w.melee then
			local p = ValueModel.roundPower(w)
			sums[w.ammo] = (sums[w.ammo] or 0) + p
			counts[w.ammo] = (counts[w.ammo] or 0) + 1
		end
	end
	local ammoPower: { [string]: number } = {}
	for id, s in sums do
		ammoPower[id] = s / counts[id]
	end
	local ctx = { ammoPower = ammoPower }

	-- Pass 2: skriv värden. De gamla talen sparas — ingenting går förlorat.
	-- IDEMPOTENT: körs apply() två gånger (Studios require-cache kan ge samma defs-tabell
	-- till två requires) jämförs alltid mot authored_*, aldrig mot förra körningens utdata.
	for _, d in defs do
		if d.authored_value == nil then
			d.authored_value = d.base_value
			d.authored_tier = d.tier
		end
		local av, at = d.authored_value, d.authored_tier
		local v = ValueModel.valueOf(d, ctx)
		local t = ValueModel.tierOf(d, v)
		d.base_value = v
		d.tier = t
		if v ~= av then
			report.changed += 1
		end
		if t ~= at then
			report.tierMoved += 1
		end
		table.insert(report.rows, {
			id = d.id, class = ValueModel.classOf(d), power = ValueModel.power(d, ctx),
			was = av, now = v, wasTier = at, nowTier = t,
		})
	end
	return report
end

return ValueModel
