--!strict
-- WORKSHOP (08-31): tillverkningsrecept — rader, inte kod. EKONOMIREGELN varje rad
-- måste uppfylla (röktestet vaktar den):
--   sälj(insats) < sälj(produkt) < köp(insats)
-- Vänster olikhet: crafta lootat material ska löna sig. Höger: köp-crafta-sälj får
-- ALDRIG gå plus (annars är verkstaden en sedelpress). Priser ur EconomyService.
-- Insatser MÅSTE vara stackbara defs (konsumeras via InventoryService.removeStack).

export type Ingredient = { def: string, qty: number }
export type Recipe = {
	id: string,
	name: string,
	inputs: { Ingredient },
	output: Ingredient,
}

local Recipes = {}

local LIST: { Recipe } = {
	{
		id = "r_ammo_rifle", name = "Handload rifle rounds",
		inputs = { { def = "scrap_metal", qty = 2 }, { def = "wire_bundle", qty = 1 } },
		output = { def = "ammo_rifle", qty = 40 },
	},
	{
		id = "r_ammo_pistol", name = "Handload pistol rounds",
		inputs = { { def = "scrap_metal", qty = 1 }, { def = "wire_bundle", qty = 1 } },
		output = { def = "ammo_pistol", qty = 60 },
	},
	{
		id = "r_medkit", name = "Assemble field medkit",
		inputs = { { def = "bandage", qty = 4 }, { def = "scrap_metal", qty = 1 } },
		output = { def = "medkit_field", qty = 1 },
	},
	{
		id = "r_m67", name = "Rig fragmentation grenade",
		inputs = { { def = "scrap_metal", qty = 2 }, { def = "wire_bundle", qty = 1 } },
		output = { def = "m67", qty = 1 },
	},
	-- circuit_core/relay_spindle är reserverade för kommande recept (radio/keycard) —
	-- WORTH-tabellen i ValueModel ersätts då av receptens output (WORKLOG [7] p4).
}

Recipes.LIST = LIST

Recipes.byId = {} :: { [string]: Recipe }
for _, r in Recipes.LIST do
	Recipes.byId[r.id] = r
end

return Recipes
