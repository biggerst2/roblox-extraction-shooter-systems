--!strict
-- FAS 5 SKINS (09-01): KOSMETIK, ALDRIG STATS — ett skin är ETT FÄRG/MATERIAL-LAGER som
-- läggs på redan normaliserade modeller (Root-konventionen), aldrig en ny modell och
-- ALDRIG en siffra. layer får ENDAST innehålla visuella fält (röktestet vaktar det).
--
-- SAMMA SYSTEM, TRE YTOR: vapen/utrustning (Worn_*-modellerna), droppodden (mallklonen
-- vid deploy) och karaktären (kroppsdelarna, ej huvudet). "station" väntar på eget-skepp
-- (platsdelningen) — bytbara paneler i en DELAD station vore allas paneler.
--
-- KÄLLOR: shop (prestige-tokens — enda valutan som köper skins), quest, prestige.
-- Speltext på engelska; id/kommentarer svenska.

export type Layer = {
	color: Color3,
	blend: number,          -- 0..1: hur hårt färgen dras över originalets (Lerp-faktor)
	material: Enum.Material?,
}
export type SkinDef = {
	id: string,
	name: string,
	source: string,         -- "shop" | "quest" | "prestige"
	cost: number?,          -- prestige-tokens (endast source == "shop")
	layer: Layer,
}

local SkinsConfig = {}

local LIST: { SkinDef } = {
	{
		id = "skin_arctic", name = "Arctic", source = "shop", cost = 5,
		layer = { color = Color3.fromRGB(226, 234, 240), blend = 0.6 },
	},
	{
		id = "skin_toxin", name = "Toxin", source = "shop", cost = 5,
		layer = { color = Color3.fromRGB(96, 192, 64), blend = 0.55 },
	},
	{
		id = "skin_void", name = "Void", source = "shop", cost = 8,
		layer = { color = Color3.fromRGB(24, 24, 30), blend = 0.75 },
	},
	{
		id = "skin_ember", name = "Ember", source = "quest",
		layer = { color = Color3.fromRGB(214, 84, 42), blend = 0.6 },
	},
	{
		id = "skin_prestige_gold", name = "Prestige Gold", source = "prestige",
		layer = { color = Color3.fromRGB(212, 175, 55), blend = 0.65, material = Enum.Material.Metal },
	},
}
SkinsConfig.LIST = LIST

SkinsConfig.byId = {} :: { [string]: SkinDef }
for _, s in LIST do
	SkinsConfig.byId[s.id] = s
end

-- Giltiga equip-mål utöver def-id:n (vapen/utrustning valideras mot Items.byId)
SkinsConfig.SURFACE_TARGETS = { droppod = true, character = true }

return SkinsConfig
