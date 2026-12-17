--!strict
-- ==========================================================================================
-- OKENKARTAN GLAS-KOPIA 2026-09-14                     (doors_glass/CrowbarMeleeService.glass.lua)
-- Ersätter ServerScriptService.Raid.CrowbarMeleeService i en KOPIA av platsen, som
-- CombatServer.glass_hook.lua ersätter CombatServer. Basen är den levande tjänsten ur
-- the game's place file of 2026-09-11, kept unchanged in
-- tests/fixtures/CrowbarMeleeService.original.lua.
-- Ändringar; allt annat är ordagrant (tests/run_tests.mjs kontrollerar diffen):
--   1 hitSweep: svingens strålsolfjäder krossar BreakableGlass via
--     ServerScriptService.Okenkartan.GlassService (throughGlass nedan)
--   2 draw(): väntan på busy har ett hårt varvtak (DRAW_WAIT_ROUNDS) ovanpå tidsgränsen 2,5 s
--   3 guard(): hårt varvtak (GUARD_ROUNDS), sedan en ny begränsad runda om kofoten är kvar framme
-- ==========================================================================================
local PartyService = require(game:GetService("ServerScriptService").Raid.PartyService)   -- SQUAD (09-06): ingen skada inom squaden
-- CrowbarMeleeService — KOFOTEN som närstridsvapen (09-06, användarorder: "make button 3 be
-- able to take ur crowbar and use it as a melee swinging it from side to side").
--
--   * Knapp 3 (CombatClient) -> crowbar_draw(true/false). Servern hölstrar ett ev. aktivt vapen
--     (GearService.setActive nil => EquipmentVisuals spelar Holster*), väntar ut busy, spelar
--     DrawBack (samma klipp som ryggvapnen: handen över axeln) och vid grab-tiden göms
--     ryggkofoten medan en RIKTIG kofot svetsas i höger hand med MELEE-greppet (näven om
--     mejseländen, kroken 2,7 studs ut som slagända). Attributet CrowbarDrawn på Player = sanningen.
--   * Vänsterklick -> crowbar_swing(dir, side). Klienten animerar sin egen sving direkt;
--     servern ekar den till de andra (crowbar_swing_fx) och gör TRÄFFEN strax före IMPACT_T:
--     en solfjäder av strålar från HUVUDET (som kniven: aldrig från kameran) över ±ARC_DEG.
--     Alla humanoider i svepet tar skada — samma väg som CombatServer (Balance -> DownService
--     -> kill-kredit -> combat_hit-kvitto -> HitRouter för maskiner).
--   * Kofoten går tillbaka på ryggen när: 3 trycks igen (HolsterBack), ett vapen dras
--     (GearService.onChanged active), en låda bänds (Prying), spelaren slås ned eller dör.
--
-- Ryggkofoten ägs av CrateService och rörs ALDRIG härifrån — bara dess synlighet (samma regel
-- som pry-scenen). Geometrin är CrowbarBuild (kopia av CrateService.buildCrowbar).

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local Debris = game:GetService("Debris")

local Shared = RS:WaitForChild("Shared")
local Remotes = require(Shared:WaitForChild("Net"):WaitForChild("Remotes"))
local Balance = require(Shared:WaitForChild("Config"):WaitForChild("Balance"))
local CrowbarSwing = require(Shared:WaitForChild("Util"):WaitForChild("CrowbarSwing"))
local CrowbarBuild = require(script.Parent.CrowbarBuild)
local GearService = require(script.Parent.GearService)
local DownService = require(script.Parent.DownService)
local ProgressionService = require(script.Parent.ProgressionService)
local QuestService = require(script.Parent.QuestService)
local HitRouter = require(script.Parent.HitRouter)
-- 09-14 OKENKARTAN GLAS: rutor med taggen BreakableGlass (InstallOkenkartanBlender.lua). Saknas
-- ServerScriptService.Okenkartan.GlassService (lobbyn, äldre platser) stoppar glaset slaget som
-- förut och ingenting krossas. Ingen WaitForChild: ingen boot får hänga (KANON par. 4).
local CollectionService = game:GetService("CollectionService")
local GLASS_TAG = "BreakableGlass"
local GLASS_MAX_PANES = 3
local GLASS_SKIN = 0.05 -- studs bakom rutans träffpunkt där strålen fortsätter
local GlassService: any = nil
do
	local okenFolder = game:GetService("ServerScriptService"):FindFirstChild("Okenkartan")
	local glassMod = okenFolder and okenFolder:FindFirstChild("GlassService")
	if glassMod and glassMod:IsA("ModuleScript") then
		local okReq, modOrErr = pcall(require, glassMod)
		if okReq then
			GlassService = modOrErr
		else
			warn("[CrowbarMeleeService] Okenkartan.GlassService kunde inte laddas: " .. tostring(modOrErr))
		end
	end
end
-- 09-14 varvtak (Studio-Luau-regeln: ingen loop utan hårt tak)
local DRAW_WAIT_ROUNDS = 100 -- 2,5 s / 0,05 s = 50 varv; tidsgränsen styr, taket skyddar
local GUARD_ROUNDS = 7200    -- 1 h à 0,5 s; är kofoten kvar framme startar en ny begränsad runda

Remotes.declare("crowbar_swing_fx") -- (who, side) till de ANDRA klienterna
Remotes.declare("gear_anim")        -- deklareras även av GearRuntime/EquipmentVisuals; idempotent

-- MELEE-GREPP (C0 i RightHand-rymd): höger näve om MEJSELÄNDEN (grip-X = -1,0), kroken ut som
-- slagända. Skaftet lämnar näven bort från armen (-Y i handrymd) med bara 12° lutning framåt
-- (-Z): i tvåhandsgreppet (CrowbarSwing: båda händerna möts på skaftet) ska hackan fortsätta
-- ur de knutna händerna som ett slagträ. Kroken kröker åt vänster (-X) = in i huggets riktning.
local TILT = math.rad(12)
local MX = Vector3.new(0, -math.cos(TILT), -math.sin(TILT))
local MY = Vector3.new(-1, 0, 0)
local MELEE_C0 = CFrame.fromMatrix(MX * 1.0, MX, MY, MX:Cross(MY))

-- Klipptider: ActionTimings om den finns (samma läsning som EquipmentVisuals), annars reserv.
local DEFAULT_T: { [string]: { [string]: number } } = {
	DrawBack = { len = 0.9, grab = 0.4 },
	HolsterBack = { len = 0.9, release = 0.5 },
}
local function timing(name: string): { [string]: number }
	local e: { [string]: number } = {}
	for k, v in DEFAULT_T[name] do
		e[k] = v
	end
	local anim = RS:FindFirstChild("Animations")
	local mod = anim and anim:FindFirstChild("ActionTimings")
	if mod and mod:IsA("ModuleScript") then
		local ok, got = pcall(require, mod)
		local from = (ok and type(got) == "table") and (got :: any)[name] or nil
		if type(from) == "table" then
			for k, v in from do
				if type(v) == "number" and v >= 0 then
					e[k] = v
				end
			end
		end
	end
	return e
end

-- ============ TILLSTÅND ============
type St = { drawn: boolean, pending: boolean, gen: number, lastSwing: number }
local states: { [Player]: St } = {}
local function st(p: Player): St
	local s = states[p]
	if not s then
		s = { drawn = false, pending = false, gen = 0, lastSwing = 0 }
		states[p] = s
	end
	return s
end

-- ============ MODELLERNA ============
local function setBackHidden(char: Model, hidden: boolean)
	local bar = char:FindFirstChild("Crowbar")
	if not bar then
		return
	end
	for _, d in ipairs(bar:GetChildren()) do
		if d:IsA("BasePart") and d.Name ~= "Grip" then
			d.Transparency = hidden and 1 or 0
		end
	end
end

local function removeMelee(char: Model?)
	local m = char and char:FindFirstChild("CrowbarMelee")
	if m then
		m:Destroy()
	end
end

local function spawnMelee(char: Model): Model?
	local rh = char:FindFirstChild("RightHand")
	if not (rh and rh:IsA("BasePart")) then
		return nil
	end
	removeMelee(char)
	local bar = CrowbarBuild.build("CrowbarMelee")
	local grip = bar.PrimaryPart :: Part
	-- PivotTo flyttar HELA modellen (läxan 08-21: grip.CFrame flyttade bara gripen)
	bar:PivotTo(rh.CFrame * MELEE_C0)
	local weld = Instance.new("Weld")
	weld.Name = "HandWeld"
	weld.Part0 = rh
	weld.Part1 = grip
	weld.C0 = MELEE_C0
	weld.Parent = grip
	bar.Parent = char
	return bar
end

-- Svetsen kan leva kvar med DÖD Part0 (ApplyDescription byter kroppsdelar) — kolla Part0.
local function meleeHealthy(char: Model): boolean
	local m = char:FindFirstChild("CrowbarMelee")
	local grip = m and m:FindFirstChild("Grip")
	local weld = grip and grip:FindFirstChild("HandWeld")
	if not (weld and weld:IsA("Weld")) then
		return false
	end
	local p0 = (weld :: Weld).Part0
	return p0 ~= nil and p0.Parent ~= nil and p0:IsDescendantOf(char)
end

local function broadcastAnim(player: Player, name: string, len: number)
	for _, p in Players:GetPlayers() do
		Remotes.fireClient("gear_anim", p, player, name, len)
	end
end

local function blocked(player: Player): boolean
	local char = player.Character
	return char == nil
		or char:GetAttribute("Downed") == true
		or player:GetAttribute("Prying") == true
		or player:GetAttribute("Reviving") == true
end

-- ============ FRAM / TILLBAKA ============
-- Vakt medan kofoten är framme: ryggen hålls dold (CrateServices vakt bygger om den synlig)
-- och handkofoten svetsas om ifall handen bytts ut. Avslutas av gen-räknaren vid stow.
local function guard(player: Player, char: Model, s: St, myGen: number)
	task.spawn(function()
		for _ = 1, GUARD_ROUNDS do
			if not (s.drawn and s.gen == myGen and player.Character == char and char.Parent ~= nil) then
				return
			end
			setBackHidden(char, true)
			if not meleeHealthy(char) then
				spawnMelee(char)
			end
			task.wait(0.5)
		end
		guard(player, char, s, myGen) -- taket nått med kofoten framme: en ny begränsad runda
	end)
end

local function stow(player: Player, animated: boolean)
	local s = st(player)
	s.gen += 1 -- avbryter en väntande dragning
	s.pending = false
	if not s.drawn then
		return
	end
	s.drawn = false
	player:SetAttribute("CrowbarDrawn", false)
	local char = player.Character
	if animated and char and not blocked(player) then
		local T = timing("HolsterBack")
		broadcastAnim(player, "HolsterBack", T.len)
		GearService.setBusy(player, os.clock() + T.len)
		local myGen = s.gen
		task.delay(math.min(T.release, T.len), function()
			-- ny dragning hann starta? då äger den modellerna
			if s.gen ~= myGen or s.drawn then
				return
			end
			removeMelee(char)
			setBackHidden(char :: Model, false)
		end)
	else
		removeMelee(char)
		if char then
			setBackHidden(char, false)
		end
	end
end

local function draw(player: Player)
	local s = st(player)
	if s.drawn or s.pending then
		return
	end
	if blocked(player) or GearService.isBusy(player) then
		return -- klienten får trycka igen (samma tysta regel som gear_active vid cooldown)
	end
	local slot = GearService.activeWeapon(player)
	if slot then
		local ok = GearService.setActive(player, nil) -- EquipmentVisuals spelar Holster* och sätter busy
		if not ok then
			return
		end
	end
	s.pending = true
	s.gen += 1
	local myGen = s.gen
	task.spawn(function()
		-- vänta ut hölstringen (busy) — hårt tak så en trasig busy aldrig låser dragningen
		local deadline = os.clock() + 2.5
		for _ = 1, DRAW_WAIT_ROUNDS do
			if not (GearService.isBusy(player) and os.clock() < deadline) then
				break
			end
			task.wait(0.05)
		end
		if s.gen ~= myGen or not player.Parent or blocked(player) then
			s.pending = false
			return
		end
		local T = timing("DrawBack")
		broadcastAnim(player, "DrawBack", T.len)
		GearService.setBusy(player, os.clock() + T.len)
		task.delay(math.min(T.grab, T.len), function()
			if s.gen ~= myGen then
				s.pending = false
				return
			end
			s.pending = false
			local char = player.Character
			if not char or blocked(player) then
				return
			end
			setBackHidden(char, true)
			if not spawnMelee(char) then
				setBackHidden(char, false)
				return
			end
			s.drawn = true
			player:SetAttribute("CrowbarDrawn", true)
			guard(player, char, s, myGen)
		end)
	end)
end

Remotes.onServer("crowbar_draw", {
	ratePerSec = 3, burst = 3, kickAfter = 80,
	validate = function(want)
		return type(want) == "boolean"
	end,
}, function(player, want)
	if want then
		draw(player)
	else
		stow(player, true)
	end
end)

-- ============ SVINGEN ============
local function bodyPartOf(partName: string): string
	if partName == "Head" then
		return "Head"
	end
	if partName == "Torso" or partName == "UpperTorso" or partName == "LowerTorso"
		or partName == "HumanoidRootPart" or partName == "Core" then
		return "Torso"
	end
	return "Limb"
end

local function acFor(model: Model, bodyPart: string): number
	if bodyPart == "Torso" then
		local ac = model:GetAttribute("armorClass")
		return (typeof(ac) == "number") and ac or 0
	elseif bodyPart == "Head" then
		local hac = model:GetAttribute("headArmorClass")
		if typeof(hac) == "number" then
			return hac
		end
		if model:GetAttribute("helmet") == true then
			local ac = model:GetAttribute("armorClass")
			return (typeof(ac) == "number") and ac or 0
		end
	end
	return 0
end

local function thud(part: BasePart, head: boolean)
	local t = Shared:FindFirstChild("SFX_Bolt")
	if not (t and t:IsA("Sound")) then
		return
	end
	local snd = (t :: Sound):Clone()
	snd.PlaybackSpeed = head and 0.42 or 0.55
	snd.Volume = 0.5
	snd.RollOffMinDistance = 6
	snd.RollOffMaxDistance = 50
	snd.Parent = part
	snd:Play()
	Debris:AddItem(snd, 3)
end

type Hit = { dmg: number, pos: Vector3, head: boolean, part: BasePart, model: Model }

-- 09-14 OKENKARTAN GLAS. En stråle i svingens solfjäder som träffar en BreakableGlass-ruta slår
-- GlassService.hit med kofotens skada (CrowbarSwing.DAMAGE), EN gång per ruta per sving: fjorton
-- strålar ska inte bli fjorton slag. Strålen fortsätter strax bakom rutan bara om rutan KROSSADES,
-- med rutan utesluten (filtret ACKUMULERAS) och resten av räckvidden; högst GLASS_MAX_PANES rutor
-- per stråle. En hel, skadad, strypt ("limited") eller ohanterad ruta stoppar slaget som en vägg.
-- -> RaycastResult bakom glaset | nil (slaget stannade i glaset)
local function throughGlass(player: Player, char: Model, origin: Vector3, d: Vector3, range: number,
	res: RaycastResult, struck: { [Instance]: string }): RaycastResult?
	local filter: { Instance } = { char :: Instance }
	local castOrigin, castRange = origin, range
	local r: RaycastResult? = res
	for _ = 1, GLASS_MAX_PANES do
		if not (r and CollectionService:HasTag((r :: RaycastResult).Instance, GLASS_TAG)) then
			return r
		end
		local hitRes = r :: RaycastResult
		local pane = hitRes.Instance
		local outcome = struck[pane]
		if outcome == nil then
			outcome = "absent"
			if GlassService then
				outcome = GlassService.hit(pane, hitRes.Position, d, CrowbarSwing.DAMAGE, player)
			end
			struck[pane] = outcome
		end
		if outcome ~= "broken" then
			return nil
		end
		table.insert(filter, pane)
		castRange -= (hitRes.Position - castOrigin).Magnitude + GLASS_SKIN
		if castRange <= 0 then
			return nil
		end
		castOrigin = hitRes.Position + d * GLASS_SKIN
		local p = RaycastParams.new()
		p.FilterType = Enum.RaycastFilterType.Exclude
		p.FilterDescendantsInstances = filter
		r = workspace:Raycast(castOrigin, d * castRange, p)
	end
	if r and CollectionService:HasTag((r :: RaycastResult).Instance, GLASS_TAG) then
		return nil -- rutan efter den sista tillåtna stoppar slaget
	end
	return r
end

local function hitSweep(player: Player, char: Model, dir: Vector3)
	local head = char:FindFirstChild("Head")
	if not (head and head:IsA("BasePart")) then
		return
	end
	local origin = (head :: BasePart).Position
	local range = CrowbarSwing.RANGE
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { char :: Instance }
	-- SLAGET ANNONSERAS (maskiner reagerar på att någon svingar MOT dem)
	-- 09-06c: ett SVING ar inget avlossat skott. Utan melee-flaggan hade Beras "Quiet Run"
	-- och Rutas "utan ett enda skott" gatt sonder av att man bande upp en lada.
	HitRouter.fireShot({ origin = origin, dir = dir, range = range, shooter = player, melee = true, def = "crowbar" })

	local base = CFrame.lookAt(origin, origin + dir)
	local arc = CrowbarSwing.ARC_DEG
	local hits: { [Humanoid]: Hit } = {}
	local order: { Humanoid } = {}
	local struck: { [Instance]: string } = {} -- 09-14 glas: varje ruta tar högst ETT slag per sving
	for _, yawDeg in { -arc, -arc * 0.6, -arc * 0.3, 0, arc * 0.3, arc * 0.6, arc } do
		for _, pitchDeg in { 0, -14 } do -- andra raden lägre: hukande/nedslagna mål
			local d = (base * CFrame.Angles(math.rad(pitchDeg), math.rad(yawDeg), 0)).LookVector
			local res = workspace:Raycast(origin, d * range, params)
			-- 09-14 OKENKARTAN GLAS: rutan tar slaget; strålen går vidare bara om den krossades
			if res and CollectionService:HasTag(res.Instance, GLASS_TAG) then
				res = throughGlass(player, char, origin, d, range, res, struck)
			end
			if res then
				local model = res.Instance:FindFirstAncestorOfClass("Model")
				local hum = model and model:FindFirstChildOfClass("Humanoid")
				if hum and hum.Health > 0 and not hits[hum] then
					local bp = bodyPartOf(res.Instance.Name)
					hits[hum] = {
						dmg = Balance.damage(CrowbarSwing.DAMAGE, CrowbarSwing.PEN, acFor(model :: Model, bp), bp),
						pos = res.Position, head = bp == "Head", part = res.Instance :: BasePart, model = model :: Model,
					}
					table.insert(order, hum)
				end
			end
		end
	end

	local n = 0
	for _, hum in order do
		n += 1
		if n > 3 then
			break -- en kofot sveper ett par kroppar, inte en folkmassa
		end
		local acc = hits[hum]
		local vchar = acc.model
		local vplayer = Players:GetPlayerFromCharacter(vchar)
		-- SAFEZONE: ingen ombord på stationen tar smäll
		if vplayer and vplayer:GetAttribute("OnStation") == true then
			continue
		end
		-- SQUAD (09-06): squadkamrater kan inte skada varandra.
		if vplayer and vplayer ~= player and PartyService.same(player, vplayer) then
			continue
		end
		local dmg = acc.dmg
		if vplayer then
			local sMult = vchar:GetAttribute("SkillDamageTakenMult")
			if typeof(sMult) == "number" and sMult > 0 and sMult < 1 then
				dmg *= sMult
			end
			local gMult = vchar:GetAttribute("GearDamageTakenMult")
			if typeof(gMult) == "number" and gMult > 0 and gMult <= 1 then
				dmg *= gMult
			end
		end
		local outcome = DownService.damage(hum, dmg, acc.head)
		if outcome == "killed" then
			local awardedXp, protectedKill = ProgressionService.awardKill(player, hum)
			-- 09-06c ANNEKES "CROWBAR AGAINST STEEL". Kofoten gar INTE genom CombatServers
			-- vapenvag, sa bragden maste stamplas har -- annars finns ingen plats i spelet
			-- som vet att just den har maskinen dog av en kofot.
			QuestService.noteKill(player, hum, awardedXp, protectedKill, {
				def = "crowbar", melee = true, pos = acc.pos,
			})
		end
		thud(acc.part, acc.head)
		Remotes.fireClient("combat_hit", player, acc.pos, acc.head, outcome)
		if not vplayer and acc.part then
			HitRouter.fire({
				model = vchar, part = acc.part, damage = dmg, position = acc.pos, head = acc.head, shooter = player,
			})
		end
	end
end

Remotes.onServer("crowbar_swing", {
	ratePerSec = 3, burst = 3, kickAfter = 80,
	validate = function(dir, side)
		return typeof(dir) == "Vector3" and (side == 1 or side == -1)
	end,
}, function(player, dir: Vector3, side: number)
	local s = st(player)
	if not s.drawn then
		return
	end
	if dir.Magnitude < 0.9 or dir.Magnitude > 1.1 then
		return
	end
	local now = os.clock()
	if now - s.lastSwing < CrowbarSwing.COOLDOWN * 0.85 then
		return -- lite nätslack, men ingen dubbelsving
	end
	if blocked(player) then
		return
	end
	s.lastSwing = now
	local char = player.Character :: Model
	for _, p in Players:GetPlayers() do
		if p ~= player then
			Remotes.fireClient("crowbar_swing_fx", p, player, side)
		end
	end
	-- STATION = SAFEZONE: svingen syns men biter inte
	if player:GetAttribute("OnStation") == true then
		return
	end
	local unit = dir.Unit
	-- klientens paket är redan ~50-100 ms gammalt när det landar: slå lite före klippets träffbild
	task.delay(math.max(0, CrowbarSwing.IMPACT_T - 0.06), function()
		if s.drawn and player.Character == char and char.Parent ~= nil then
			hitSweep(player, char, unit)
		end
	end)
end)

-- ============ TILLBAKA PÅ RYGGEN NÄR ... ============
-- ... ett vapen dras (vilken väg som helst: 1/2/4, hjulet, inventoryt)
GearService.onChanged(function(player: Player, _g: any, kind: string, info: any)
	if kind == "active" and type(info) == "table" and info.slot ~= nil then
		stow(player, false) -- vapnets egen Draw*-animation täcker bytet
	end
end)

local function hookPlayer(player: Player)
	-- ... en låda bänds (CrateService spawnar sin egen handkofot med pry-greppet)
	player:GetAttributeChangedSignal("Prying"):Connect(function()
		if player:GetAttribute("Prying") == true then
			stow(player, false)
		end
	end)
	player.CharacterAdded:Connect(function(char)
		-- ny kropp = kofoten sitter på ryggen igen (CrateService bygger den)
		local s = st(player)
		s.gen += 1
		s.pending = false
		s.drawn = false
		player:SetAttribute("CrowbarDrawn", false)
		-- ... spelaren slås ned eller dör
		char:GetAttributeChangedSignal("Downed"):Connect(function()
			if char:GetAttribute("Downed") == true then
				stow(player, false)
			end
		end)
		task.spawn(function()
			local hum = char:WaitForChild("Humanoid", 10)
			if hum and hum:IsA("Humanoid") then
				(hum :: Humanoid).Died:Connect(function()
					stow(player, false)
				end)
			end
		end)
	end)
end

Players.PlayerAdded:Connect(hookPlayer)
for _, p in Players:GetPlayers() do
	hookPlayer(p)
end
Players.PlayerRemoving:Connect(function(p)
	states[p] = nil
end)

print("[CrowbarMeleeService] startad - knapp 3 = kofoten i handen, vänsterklick = sving")
