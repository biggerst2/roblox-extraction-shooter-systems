--!strict
-- STATION SOM NAV (08-31): QUESTDEFINITIONER — rader, inte kod. XP-beloppen bor i
-- Progression.XP (quest_complete 150, daily_task 60) och läggs PÅ belöningen här.
-- Objektivtyper (QuestService räknar dem): "extract" | "bot_kill" | "player_kill".
-- Nya typer = ny rad i QuestService.noteEvent-anropen, inga schemaändringar.
--
-- Speltext på ENGELSKA (språkordern 08-22); id/kommentarer svenska.

export type Objective = { type: string, count: number }
export type Reward = { soft: number?, items: { { def: string, qty: number } }? }
export type QuestDef = {
	id: string,
	giver: string,
	name: string,
	desc: string,
	objective: Objective,
	reward: Reward?,
	requires: { quest: string?, level: number? }?,
	order: number,
}
export type DailyDef = { slot: string, name: string, objective: Objective }

local Quests = {}

-- Scrap Mother-kedjan. vendor_unlock_quest = 2 avklarade quests (Progression.GATES) —
-- efter två av dessa öppnar handlaren.
local CHAIN: { QuestDef } = {
	{
		id = "q_first_haul", giver = "Scrap Mother", order = 1,
		name = "First Haul",
		desc = "Get into the yards and extract once. Alive.",
		objective = { type = "extract", count = 1 },
		reward = { soft = 200 },
	},
	{
		id = "q_pest_control", giver = "Scrap Mother", order = 2,
		name = "Pest Control",
		desc = "Put down 5 scrapper bots.",
		objective = { type = "bot_kill", count = 5 },
		reward = { soft = 150, items = { { def = "bandage", qty = 2 } } },
		requires = { quest = "q_first_haul" },
	},
	{
		id = "q_settle_in", giver = "Scrap Mother", order = 3,
		name = "Settle In",
		desc = "Extract 3 more times. Make it a habit.",
		objective = { type = "extract", count = 3 },
		reward = { soft = 400, items = { { def = "medkit_field", qty = 1 } } },
		requires = { quest = "q_first_haul" },
	},
	{
		id = "q_yard_boss", giver = "Scrap Mother", order = 4,
		name = "Yard Boss",
		desc = "Clear 15 bots from the yards.",
		objective = { type = "bot_kill", count = 15 },
		reward = { soft = 800, items = { { def = "m67", qty = 1 } } },
		requires = { quest = "q_pest_control", level = 3 },
	},
}

Quests.CHAIN = CHAIN

-- Dagliga (nollställs per UTC-dygn av ProgressionService.ensureDay). XP = daily_task.
local DAILIES: { DailyDef } = {
	{ slot = "d_extract", name = "Daily: Make it out", objective = { type = "extract", count = 1 } },
	{ slot = "d_bots", name = "Daily: Clear the yard", objective = { type = "bot_kill", count = 3 } },
}

Quests.DAILIES = DAILIES

Quests.byId = {} :: { [string]: QuestDef }
for _, q in Quests.CHAIN do
	Quests.byId[q.id] = q
end

return Quests
