--!strict
-- PROGRESSIONSDJUP (08-31): SKILLTRÄDET — fyra grenar, allt är MULTIPLIKATORER på
-- värden som redan finns (användarens spec). Poäng: 1 per nivå över 1 (29 vid taket 30).
-- Summan av grenarnas cap (40) > poängen man kan ha — man MÅSTE välja; prestige nollar.
--
-- Effekternas KONSUMENTER (var multiplikatorn faktiskt biter):
--   endurance.stamina   -> SprintClient (drain skalas med SkillStaminaMult)
--   weapons.reload      -> GearRuntime combat_reload (reloadTime * SkillReloadMult)
--   weapons.recoil      -> CombatClient kamerarekyl (kick * SkillRecoilMult)
--   survival.hp         -> EquipmentVisuals (MaxHealth = 100 + pansar + SkillHpBonus)
--   survival.damage     -> CombatServer träffloopen (dmg * SkillDamageTakenMult)
--   scavenging.search   -> attribut SkillSearchMult — ÄNNU EJ KOPPLAD (ProximityPrompt
--                          HoldDuration är delad per prompt, inte per spelare; kräver egen lösning)
--   scavenging.cells    -> attribut SkillExtraCells — ÄNNU EJ KOPPLAD (GearService-kirurgi;
--                          samma öppna koppling som GearStats.extraCells från 08-22)
-- Speltext på engelska; id/kommentarer svenska.

export type Branch = {
	id: string,
	name: string,
	desc: string,
	max: number,
}

local Skills = {}

Skills.POINTS_PER_LEVEL = 1 -- poäng = (nivå - 1) * denna
Skills.RESPEC_COST = 500    -- scrip; en sänka, inte en grind

local BRANCHES: { Branch } = {
	{ id = "endurance", name = "Endurance", desc = "Longer sprints, steadier legs.", max = 10 },
	{ id = "weapons", name = "Weapon Handling", desc = "Faster reloads, tamer recoil.", max = 10 },
	{ id = "scavenging", name = "Scavenging", desc = "Quicker searches, deeper pockets.", max = 10 },
	{ id = "survival", name = "Survival", desc = "More health, thicker skin.", max = 10 },
}
Skills.BRANCHES = BRANCHES

Skills.byId = {} :: { [string]: Branch }
for _, b in BRANCHES do
	Skills.byId[b.id] = b
end

-- Per-poäng-steg. Capade totaleffekter vid 10 poäng står i kommentaren.
local STEP = {
	staminaPerPt = 0.05,  -- +5 %/pt uthållighet (10 pt = +50 % sprinttid)
	reloadPerPt = 0.025,  -- −2.5 %/pt omladdningstid (10 pt = −25 %)
	recoilPerPt = 0.03,   -- −3 %/pt kamerarekyl (10 pt = −30 %)
	searchPerPt = 0.03,   -- −3 %/pt söktid (EJ kopplad än)
	cellsPer5Pt = 1,      -- +1 fickcell per 5 pt (EJ kopplad än)
	hpPerPt = 3,          -- +3 max-HP/pt (10 pt = +30)
	damagePerPt = 0.02,   -- −2 %/pt tagen skada (10 pt = −20 %)
}
Skills.STEP = STEP

-- spent = { [branchId] = poäng }. Returnerar de färdiga multiplikatorerna/bonusarna.
function Skills.effects(spent: { [string]: number }): { [string]: number }
	local e = (spent.endurance or 0)
	local w = (spent.weapons or 0)
	local sc = (spent.scavenging or 0)
	local su = (spent.survival or 0)
	return {
		staminaMult = 1 + e * STEP.staminaPerPt,
		reloadMult = math.max(0.5, 1 - w * STEP.reloadPerPt),
		recoilMult = math.max(0.5, 1 - w * STEP.recoilPerPt),
		searchMult = math.max(0.5, 1 - sc * STEP.searchPerPt),
		extraCells = math.floor(sc / 5) * STEP.cellsPer5Pt,
		hpBonus = su * STEP.hpPerPt,
		damageTakenMult = math.max(0.5, 1 - su * STEP.damagePerPt),
	}
end

return Skills
