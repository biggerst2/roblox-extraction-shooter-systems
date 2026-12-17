--!strict
-- COSMETICSSERVICE (09-01, FAS 5): äga/köpa/utrusta skins + MÅLNINGEN av de tre ytorna.
-- (Diskkopia av SSS.Raid.CosmeticsService — Studio är sanningen.)
--
-- HÅRDA REGLER:
--   * ETT LAGER, ALDRIG EN SIFFRA: paint rör ENDAST Color/Material/SurfaceAppearance på
--     KLONER (Worn_*, poddklonen, kroppsdelar). ItemModels-mallarna rörs ALDRIG.
--   * prestige-tokens är den ENDA valutan här, och detta är den ENDA debiteraren av den.
--   * SurfaceAppearance TAS BORT på målade delar — PBR vinner annars över Color
--     (läxan från KitRow 08-22). Klonerna byggs om från mallen vid avutrustning,
--     så inget original behöver återställas.
--
-- YTOR: vapen/utrustning (equipped[defId], målas av EquipmentVisuals bygge),
-- droppodden (equipped.droppod, målas av DropPodService vid deploy),
-- karaktären (equipped.character, målas här på CharacterAdded/Standardized).
-- Stationen väntar på eget-skepp (platsdelningen) — dokumenterat i SkinsConfig.

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local SSS = game:GetService("ServerScriptService")

local Skins = require(RS.Shared.Config.SkinsConfig)
local Items = require(RS.Shared.Config.Items)
local Remotes = require(RS.Shared.Net.Remotes)
local Telemetry = require(SSS.Core.Telemetry)

local function PDS()
	return require(SSS.Data.PlayerDataService)
end
local function Ledger()
	return require(SSS.Data.LedgerService)
end
local function Config()
	return require(SSS.Core.ConfigService)
end

local CosmeticsService = {}

-- Kroppsdelarna som får målas (aldrig huvudet, aldrig roten)
local BODY_PARTS = {
	UpperTorso = true, LowerTorso = true, Torso = true,
	LeftUpperArm = true, LeftLowerArm = true, LeftHand = true,
	RightUpperArm = true, RightLowerArm = true, RightHand = true,
	LeftUpperLeg = true, LeftLowerLeg = true, LeftFoot = true,
	RightUpperLeg = true, RightLowerLeg = true, RightFoot = true,
}

-- ============================ MÅLNINGEN =====================================
local function paintPart(p: BasePart, layer: any)
	for _, c in p:GetChildren() do
		if c:IsA("SurfaceAppearance") then
			c:Destroy() -- PBR vinner över Color; lagret ska synas
		end
	end
	p.Color = p.Color:Lerp(layer.color, layer.blend)
	if layer.material then
		p.Material = layer.material
	end
end

-- Målar en KLON (Worn_-modell / poddklon). Rör aldrig Root (osynlig) eller helt osynliga delar.
function CosmeticsService.paintModel(model: Model, skinId: string?)
	local skin = skinId and Skins.byId[skinId]
	if not skin then
		return
	end
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") and d.Name ~= "Root" and d.Transparency < 0.95 then
			paintPart(d, skin.layer)
		end
	end
	model:SetAttribute("SkinApplied", skin.id)
end

-- Karaktärens yta: direkta kroppsdelar, aldrig Worn_* (de målas per def), aldrig huvudet.
function CosmeticsService.paintCharacter(player: Player)
	local data = PDS().getData(player)
	local char = player.Character
	if not (data and char) then
		return
	end
	local skin = Skins.byId[data.cosmetics.equipped.character or ""]
	if not skin then
		return
	end
	for _, c in char:GetChildren() do
		if c:IsA("BasePart") and BODY_PARTS[c.Name] then
			paintPart(c, skin.layer)
		end
	end
	char:SetAttribute("CharacterSkin", skin.id)
end

-- Uppslag åt EquipmentVisuals/DropPodService
function CosmeticsService.skinFor(player: Player, target: string): string?
	local data = PDS().getData(player)
	return data and data.cosmetics.equipped[target] or nil
end

-- ============================ ÄGANDE =======================================
-- Belöningsvägen (quest/prestige). Idempotent; bokför bara första gången.
function CosmeticsService.own(data: any, userId: number, skinId: string): boolean
	if not Skins.byId[skinId] then
		return false
	end
	if data.cosmetics.owned[skinId] then
		return false
	end
	data.cosmetics.owned[skinId] = os.time()
	Ledger().record(data, "skin_award", { skin = skinId })
	Telemetry.emit("skin_award", { user_id = userId, skin = skinId })
	return true
end

function CosmeticsService.buy(player: Player, skinId: string): (boolean, string?)
	if Config().isKilled("all_writes") or Config().isKilled("econ") then
		return false, "disabled"
	end
	local data = PDS().getData(player)
	if not data then
		return false, "not_ready"
	end
	local skin = Skins.byId[skinId]
	if not skin then
		return false, "unknown_skin"
	end
	if skin.source ~= "shop" or type(skin.cost) ~= "number" then
		return false, "not_for_sale"
	end
	if data.cosmetics.owned[skinId] then
		return false, "already_owned"
	end
	if (data.currency.prestige or 0) < skin.cost then
		return false, "no_tokens"
	end
	data.currency.prestige -= skin.cost
	data.cosmetics.owned[skinId] = os.time()
	Ledger().record(data, "skin_buy", { skin = skinId, tokens = -skin.cost })
	return true, nil
end

-- ============================ UTRUSTNING ====================================
local function validTarget(target: string): boolean
	return Skins.SURFACE_TARGETS[target] == true or Items.byId[target] ~= nil
end

-- Riv målade Worn_-kloner för ett def — EquipmentVisuals 1 s-vakt bygger om dem rent
-- från mallen (med eller utan nytt skin). Enklare och säkrare än att återställa färger.
local function invalidateWorn(player: Player, defId: string)
	local char = player.Character
	if not char then
		return
	end
	for _, m in char:GetChildren() do
		if m:IsA("Model") and m.Name:sub(1, 5) == "Worn_" and m:GetAttribute("Def") == defId then
			m:Destroy()
		end
	end
end

function CosmeticsService.equip(player: Player, skinId: string, target: string): (boolean, string?)
	local data = PDS().getData(player)
	if not data then
		return false, "not_ready"
	end
	if not Skins.byId[skinId] then
		return false, "unknown_skin"
	end
	if not data.cosmetics.owned[skinId] then
		return false, "not_owned"
	end
	if not validTarget(target) then
		return false, "bad_target"
	end
	data.cosmetics.equipped[target] = skinId
	if target == "character" then
		CosmeticsService.paintCharacter(player)
	elseif target ~= "droppod" then
		invalidateWorn(player, target)
	end
	return true, nil
end

function CosmeticsService.unequip(player: Player, target: string): (boolean, string?)
	local data = PDS().getData(player)
	if not data then
		return false, "not_ready"
	end
	if data.cosmetics.equipped[target] == nil then
		return false, "nothing_equipped"
	end
	data.cosmetics.equipped[target] = nil
	if target == "character" then
		-- kroppen målas om av CharacterStandardizer först vid nästa spawn; tills dess
		-- ligger tonen kvar — medvetet (ingen originalfärgbok förs här).
		local char = player.Character
		if char then
			char:SetAttribute("CharacterSkin", nil)
		end
	elseif target ~= "droppod" then
		invalidateWorn(player, target)
	end
	return true, nil
end

-- ============================ KLIENTSYNK ====================================
function CosmeticsService.snapshot(player: Player): any?
	local data = PDS().getData(player)
	if not data then
		return nil
	end
	local catalog = {}
	for _, s in Skins.LIST do
		table.insert(catalog, {
			id = s.id, name = s.name, source = s.source, cost = s.cost,
			owned = data.cosmetics.owned[s.id] ~= nil,
		})
	end
	return {
		catalog = catalog,
		equipped = data.cosmetics.equipped,
		tokens = data.currency.prestige or 0,
	}
end

function CosmeticsService.push(player: Player)
	if player.Parent == nil then
		return
	end
	local snap = CosmeticsService.snapshot(player)
	if snap then
		Remotes.fireClient("cosmetic_state", player, snap)
	end
end

local started = false
function CosmeticsService.start()
	if started then
		return
	end
	started = true
	Remotes.declare("cosmetic_state")
	local function isStr(v: any): boolean
		return type(v) == "string" and #v <= 64
	end
	Remotes.onServer("cosmetic_request", { ratePerSec = 1, burst = 3 }, function(player)
		CosmeticsService.push(player)
	end)
	Remotes.onServer("cosmetic_buy", {
		ratePerSec = 2, burst = 4,
		validate = function(skinId)
			return isStr(skinId)
		end,
	}, function(player, skinId: string)
		local ok = CosmeticsService.buy(player, skinId)
		if ok then
			CosmeticsService.push(player)
		end
	end)
	Remotes.onServer("cosmetic_equip", {
		ratePerSec = 4, burst = 8,
		validate = function(skinId, target)
			return isStr(skinId) and isStr(target)
		end,
	}, function(player, skinId: string, target: string)
		local ok = CosmeticsService.equip(player, skinId, target)
		if ok then
			CosmeticsService.push(player)
		end
	end)
	Remotes.onServer("cosmetic_unequip", {
		ratePerSec = 4, burst = 8,
		validate = function(target)
			return isStr(target)
		end,
	}, function(player, target: string)
		local ok = CosmeticsService.unequip(player, target)
		if ok then
			CosmeticsService.push(player)
		end
	end)
	PDS().onLoaded(function(player, _data)
		CosmeticsService.push(player)
		CosmeticsService.paintCharacter(player)
	end)
	local function hook(p: Player)
		p.CharacterAdded:Connect(function(char)
			task.wait(0.5) -- låt CharacterStandardizer bygga klart första passet
			CosmeticsService.paintCharacter(p)
			-- ApplyDescription byter kroppsdelarna => måla om (samma mönster som EquipmentVisuals)
			char:GetAttributeChangedSignal("Standardized"):Connect(function()
				task.defer(CosmeticsService.paintCharacter, p)
			end)
		end)
	end
	Players.PlayerAdded:Connect(hook)
	for _, p in Players:GetPlayers() do
		hook(p)
	end
end

return CosmeticsService
