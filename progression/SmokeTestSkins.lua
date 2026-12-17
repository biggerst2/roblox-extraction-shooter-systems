--!strict
-- DEV-ONLY röktest av FAS 5 SKINS, 2026-09-01. Gatat bakom SmokeTests, mock-store.
-- Kör EFTER Depth (prestigetestet där ger tokens + prestige-skinet som vi asserterar).
-- VIKTIGAST HÄR: noll-stats-garantin — skins får aldrig röra en enda siffra.
-- (Diskkopia av SSS.Boot.SmokeTestSkins — Studio är sanningen.)

local Players = game:GetService("Players")
local SSS = game:GetService("ServerScriptService")
local RS = game:GetService("ReplicatedStorage")

local EnvConfig = require(SSS.Core.EnvConfig)
if not EnvConfig.useMock then
	return
end
if workspace:GetAttribute("SmokeTests") ~= true then
	return
end

local Skins = require(RS.Shared.Config.SkinsConfig)
local Items = require(RS.Shared.Config.Items)
local PlayerDataService = require(SSS.Data.PlayerDataService)
local CosmeticsService = require(SSS.Raid.CosmeticsService)

local SKIN_KEYS = { id = true, name = true, source = true, cost = true, layer = true }
local LAYER_KEYS = { color = true, blend = true, material = true }

local function runFor(player: Player)
	for _ = 1, 240 do
		if workspace:GetAttribute("SmokeCoreDone") and workspace:GetAttribute("SmokeEconomyDone")
			and workspace:GetAttribute("SmokeDepthDone") then
			break
		end
		task.wait(0.5)
	end
	local pass, fail = 0, 0
	local function check(name: string, cond: boolean, detail: string?)
		if cond then
			pass += 1
		else
			fail += 1
			warn(("[SmokeTestSkins] FAIL %s %s"):format(name, detail or ""))
		end
	end

	-- ============ DEL 1: NOLL-STATS-GARANTIN (strukturellt) ============
	local badKeys = {}
	for _, s in Skins.LIST do
		for k in s :: any do
			if not SKIN_KEYS[k] then
				table.insert(badKeys, s.id .. "." .. tostring(k))
			end
		end
		for k in s.layer :: any do
			if not LAYER_KEYS[k] then
				table.insert(badKeys, s.id .. ".layer." .. tostring(k))
			end
		end
		if s.source == "shop" and type(s.cost) ~= "number" then
			table.insert(badKeys, s.id .. ":shop_utan_pris")
		end
	end
	check("skins_ar_bara_visuella", #badKeys == 0, table.concat(badKeys, ","))

	-- ============ DEL 2: MÅLNINGEN (klon målas, mallen rörs ALDRIG) ============
	local tmpl = RS.ItemModels:FindFirstChild("akm")
	if tmpl and tmpl:IsA("Model") then
		local function visibleParts(m: Model): { BasePart }
			local out = {}
			for _, d in m:GetDescendants() do
				if d:IsA("BasePart") and d.Name ~= "Root" and d.Transparency < 0.95 then
					table.insert(out, d)
				end
			end
			return out
		end
		local before = {}
		for _, p in visibleParts(tmpl :: Model) do
			before[p.Name] = p.Color
		end
		local defBefore = Items.byId.akm.base_value * 10 + Items.byId.akm.tier
		local weaponRef = Items.byId.akm.weapon

		local clone = (tmpl :: Model):Clone()
		clone.Parent = workspace
		CosmeticsService.paintModel(clone, "skin_void")
		local skin = Skins.byId.skin_void
		local changed, saLeft = 0, 0
		for _, p in visibleParts(clone) do
			local orig = before[p.Name]
			if orig and (p.Color.R ~= orig.R or p.Color.G ~= orig.G or p.Color.B ~= orig.B) then
				changed += 1
			end
			for _, c in p:GetChildren() do
				if c:IsA("SurfaceAppearance") then
					saLeft += 1
				end
			end
		end
		check("klonen_malades", changed > 0 and clone:GetAttribute("SkinApplied") == "skin_void",
			tostring(changed))
		check("pbr_strippad_pa_klonen", saLeft == 0, tostring(saLeft))
		-- mallen orörd
		local drift = 0
		for _, p in visibleParts(tmpl :: Model) do
			local orig = before[p.Name]
			if orig and (p.Color.R ~= orig.R or p.Color.G ~= orig.G or p.Color.B ~= orig.B) then
				drift += 1
			end
		end
		check("mallen_orord", drift == 0 and tmpl:GetAttribute("SkinApplied") == nil, tostring(drift))
		-- katalogen orörd (noll stats-påverkan även i praktiken)
		check("items_orord", Items.byId.akm.base_value * 10 + Items.byId.akm.tier == defBefore
			and Items.byId.akm.weapon == weaponRef)
		clone:Destroy()
		local _ = skin
	else
		check("itemmodels_akm_finns", false)
	end

	-- ============ DEL 3: ÄGANDE/KÖP/UTRUSTNING ============
	local profile
	for _ = 1, 100 do
		profile = PlayerDataService.get(player)
		if profile then
			break
		end
		task.wait(0.2)
	end
	if not profile then
		warn("[SmokeTestSkins] FAIL: profil laddades aldrig")
		return
	end
	local data = profile.Data

	-- Depth körde prestige => märkes-skinet ska vara ägt därifrån
	check("prestige_skin_agd", data.cosmetics.owned.skin_prestige_gold ~= nil)

	-- own är idempotent
	data.cosmetics.owned.skin_ember = nil
	check("own_forsta", CosmeticsService.own(data, player.UserId, "skin_ember") == true)
	check("own_andra_nekas", CosmeticsService.own(data, player.UserId, "skin_ember") == false)

	-- köp: fel vägar först
	local ok1, err1 = CosmeticsService.buy(player, "finns_inte")
	check("okant_skin_avvisas", ok1 == false and err1 == "unknown_skin", tostring(err1))
	local ok2, err2 = CosmeticsService.buy(player, "skin_ember")
	check("questskin_ej_till_salu", ok2 == false and (err2 == "not_for_sale" or err2 == "already_owned"), tostring(err2))
	local savedTokens = data.currency.prestige
	data.currency.prestige = 0
	local ok3, err3 = CosmeticsService.buy(player, "skin_arctic")
	check("kop_utan_tokens", ok3 == false and err3 == "no_tokens", tostring(err3))
	data.currency.prestige = 20
	local ok4, err4 = CosmeticsService.buy(player, "skin_arctic")
	check("kop_ok", ok4 == true, tostring(err4))
	check("kop_debiterade", data.currency.prestige == 20 - (Skins.byId.skin_arctic.cost :: number))
	local ok5, err5 = CosmeticsService.buy(player, "skin_arctic")
	check("dubbelkop_nekas", ok5 == false and err5 == "already_owned", tostring(err5))
	data.currency.prestige = savedTokens

	-- utrustning
	local ok6, err6 = CosmeticsService.equip(player, "skin_void", "akm")
	check("oagt_skin_nekas", ok6 == false and err6 == "not_owned", tostring(err6))
	local ok7 = CosmeticsService.equip(player, "skin_arctic", "akm")
	check("equip_vapen", ok7 == true and data.cosmetics.equipped.akm == "skin_arctic")
	local ok8 = CosmeticsService.equip(player, "skin_arctic", "droppod")
	check("equip_droppod", ok8 == true and data.cosmetics.equipped.droppod == "skin_arctic")
	local ok9, err9 = CosmeticsService.equip(player, "skin_arctic", "finns_inte")
	check("fel_yta_nekas", ok9 == false and err9 == "bad_target", tostring(err9))
	local ok10 = CosmeticsService.unequip(player, "akm")
	check("unequip", ok10 == true and data.cosmetics.equipped.akm == nil)

	-- forensiken
	local kinds = { skin_award = 0, skin_buy = 0 }
	for _, row in data.ledger_tail do
		if kinds[row.k] ~= nil then
			kinds[row.k] += 1
		end
	end
	check("ledger_award", kinds.skin_award >= 1, tostring(kinds.skin_award))
	check("ledger_buy", kinds.skin_buy >= 1, tostring(kinds.skin_buy))

	print(("[SmokeTestSkins] KLART: %d PASS, %d FAIL"):format(pass, fail))
end

Players.PlayerAdded:Connect(function(p)
	task.spawn(runFor, p)
end)
for _, p in Players:GetPlayers() do
	task.spawn(runFor, p)
end
