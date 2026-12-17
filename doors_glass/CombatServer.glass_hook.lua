--!strict
-- P0: server-auktoritativ skjutning + måltavlor.
-- LOOT v2: vapnet läses ur GearService (aktiv slot) — klientens weaponId IGNORERAS helt.
-- Klienten PREDIKTERAR feedback (tracer/hitmarker); servern ÄGER skadan och ammon.
-- Validering: takt (token-bucket mot vapnets rpm), payload, ursprung nära spelaren, egen raycast.

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local SS = game:GetService("ServerStorage")

-- P2: all nättrafik genom Net-lagret (rate limit + validering + kick vid spam)
-- KANON par. 4: inget som kors vid boot far hanga. Net-lagret ar husets grundstomme och
-- MASTE finnas -- saknas det ar det ett riktigt fel som ska SYNAS, inte en tyst hangd trad
-- som doljer orsaken. 30 s ar husets langsta bootvantan (ExtractionSettleBridge rad 16).
local BOOT_WAIT = 30
local sharedFolder = RS:FindFirstChild("Shared") or RS:WaitForChild("Shared", BOOT_WAIT)
local netFolder = sharedFolder
	and (sharedFolder:FindFirstChild("Net") or sharedFolder:WaitForChild("Net", BOOT_WAIT))
local remotesMod = netFolder
	and (netFolder:FindFirstChild("Remotes") or netFolder:WaitForChild("Remotes", BOOT_WAIT))
if not (remotesMod and remotesMod:IsA("ModuleScript")) then
	warn("[Combat] ReplicatedStorage.Shared.Net.Remotes saknas - skjutningen ar av i denna plats")
	return
end
local Remotes = require(remotesMod :: ModuleScript)
local Balance = require(RS.Shared.Config.Balance)
local SSSref = game:GetService("ServerScriptService")
local LootContainerService = require(SSSref.Raid.LootContainerService)
local ConsumedTracker = require(SSSref.Raid.ConsumedTracker)
local GearService = require(SSSref.Raid.GearService)
-- Dödssystemet: en dödlig träff mot en SPELARE lägger ned honom i stället för att döda.
-- Botar och dockor går rakt igenom till TakeDamage som förut.
local DownService = require(SSSref.Raid.DownService)
-- 08-31 XP: kills var den största oanvända XP-källan i Progression.lua (bot_kill/player_kill
-- delades aldrig ut av något). Här är den enda platsen i spelet där en kill kan tillskrivas
-- en skytt, så kopplingen hör hemma här. XP BANKAS i raiden och betalas vid settle.
local ProgressionService = require(SSSref.Raid.ProgressionService)
-- 08-31 STATION: quests räknar kills här (enda stället en kill kan tillskrivas en skytt).
local QuestService = require(SSSref.Raid.QuestService)
-- Träffzoner för maskiner. Routern vet ingenting om vad som lyssnar — se HitRouter.
local HitRouter = require(SSSref.Raid.HitRouter)
local CollectionService = game:GetService("CollectionService")
-- 09-06 SKOTTLJUD: klassregeln (vilket klipp vapnet låter som) är delad med CombatClient.
local WeaponSfx = require(RS.Shared.Util.WeaponSfx)
-- Radie på den andra, sväpande strålen mot maskiner — se kommentaren vid användningen.
local AIM_ASSIST_RADIUS = 1.1
-- 09-14 OKENKARTAN GLAS: rutor med taggen BreakableGlass (InstallOkenkartanBlender.lua) är
-- genomskjutbara. Strålen anropar GlassService.hit och fortsätter strax bakom rutan med rutan
-- utesluten (filtret ACKUMULERAS), högst GLASS_MAX_PANES rutor per hagel; en fjärde ruta stoppar
-- haglet. Kniven (melee) går bara vidare genom en ruta som faktiskt krossades. KOFOTEN går inte
-- genom combat_fire utan crowbar_swing: se CrowbarMeleeService.glass.lua (egen kopia). Saknas
-- ServerScriptService.Okenkartan.GlassService (lobbyn, äldre platser) går kulan fortfarande
-- igenom glaset men ingenting krossas. Ingen WaitForChild: ingen boot får hänga (KANON par. 4).
local GLASS_TAG = "BreakableGlass"
local GLASS_MAX_PANES = 3
local GLASS_SKIN = 0.05 -- studs bakom rutans träffpunkt där strålen fortsätter
local GlassService: any = nil
do
	local okenFolder = SSSref:FindFirstChild("Okenkartan")
	local glassMod = okenFolder and okenFolder:FindFirstChild("GlassService")
	if glassMod and glassMod:IsA("ModuleScript") then
		local okReq, modOrErr = pcall(require, glassMod)
		if okReq then
			GlassService = modOrErr
		else
			warn("[Combat] Okenkartan.GlassService kunde inte laddas: " .. tostring(modOrErr))
		end
	end
end

-- Server->klient: deklarera FÖRE första fireClient. Skapas remoten först vid första träffen
-- hinner klientens onClient (WaitForChild 10 s) ge upp och hitmarkers försvinner hela sessionen.
Remotes.declare("combat_hit")
local PartyService = require(game:GetService("ServerScriptService").Raid.PartyService)   -- SQUAD (09-06): ingen skada inom squaden
-- 09-06: ALLA HÖR SKOTTET. Skytten hör sitt eget lokalt (CombatClient, ingen nätfördröjning);
-- den här går ut till alla ANDRA med mynningens plats + ljudklassen, och ShotAudioClient
-- spelar 3D-ljudet där skottet föll. Dev: workspace-attributet DevHearOwnShots = true skickar
-- den till skytten OCKSÅ, så hela kedjan går att prova i Play Solo (då hörs skottet dubbelt).
Remotes.declare("combat_shot")

local MELEE_RANGE = 5      -- studs: kniven når hit och inte längre (mätt från HUVUDET, ej kameran)
local MAX_ORIGIN_DIST = 14 -- kameraskott i tredjeperson: kameran ligger ~9 studs bakom
local SYNC_MIN_DT = 0.25   -- max ~4 gear_state/s per spelare (klienten räknar ned lokalt, servern rättar)

-- Takt: tillåter nätverks-jitter (cap 3 tokens), stoppar spam över vapnets rpm
type Bucket = { tokens: number, last: number, key: string }
local buckets: { [Player]: Bucket } = {}
local lastSync: { [Player]: number } = {}
local syncQueued: { [Player]: boolean } = {}
local syncDirty: { [Player]: boolean } = {}
Players.PlayerAdded:Connect(function(p)
	buckets[p] = { tokens = 3, last = os.clock(), key = "" }
end)
Players.PlayerRemoving:Connect(function(p)
	buckets[p] = nil
	lastSync[p] = nil
	syncQueued[p] = nil
	syncDirty[p] = nil
end)

-- HUD-ammon: max ~4 gear_state/s per spelare, men ALLTID en avslutande synk. Utan den
-- fastnar klientens lokala nedräkning under serverns sanning efter sista skottet i en salva
-- (klienten räknar bara NEDÅT, så en missad synk rättas aldrig).
local function syncSoon(player: Player)
	local now = os.clock()
	local since = now - (lastSync[player] or 0)
	if since >= SYNC_MIN_DT then
		lastSync[player] = now
		syncDirty[player] = nil
		GearService.sync(player)
		return
	end
	syncDirty[player] = true -- det finns nyare sanning än den senast skickade
	if syncQueued[player] then
		return
	end
	syncQueued[player] = true
	-- vänta exakt ut fönstret, inte en hel SYNC_MIN_DT till: annars kan en kölagd och en
	-- omedelbar synk hamna på samma ms och takten glida över taket.
	task.delay(SYNC_MIN_DT - since + 0.001, function()
		syncQueued[player] = nil
		if player.Parent and syncDirty[player] then
			syncDirty[player] = nil
			lastSync[player] = os.clock()
			GearService.sync(player)
		end
	end)
end

-- Takten mäts per VAPEN: byter man vapen nollas det bankade förrådet ned till 1 token, annars
-- bär tokens som samlats med ett 900-rpm-vapen över till nästa. Halvautomat/bult/pump får
-- taket 1.5 — en modifierad klient ska inte kunna avfyra 3 kar98k-skott på samma tick.
local function takeToken(p: Player, rpm: number, key: string, auto: boolean): boolean
	local b = buckets[p]
	if not b then
		b = { tokens = 3, last = os.clock(), key = key }
		buckets[p] = b
	end
	if b.key ~= key then
		b.key = key
		b.tokens = math.min(b.tokens, 1)
	end
	local cap = auto and 3 or 1.5
	local now = os.clock()
	b.tokens = math.min(cap, b.tokens + (now - b.last) * (math.max(rpm, 1) / 60))
	b.last = now
	if b.tokens >= 1 then
		b.tokens -= 1
		return true
	end
	return false
end

local rng = Random.new()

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

-- AC för den TRÄFFADE delen. Huvudet har egen klass (hjälm), bålen västens.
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

Remotes.onServer("combat_fire", {
	ratePerSec = 20, -- 1200 rpm-tak (snabbaste vapnet är 900); per-vapen-rpm valideras av bucketen nedan
	burst = 6,
	kickAfter = 80,
	validate = function(origin, dir, weaponId)
		return typeof(origin) == "Vector3" and typeof(dir) == "Vector3"
			and (weaponId == nil or type(weaponId) == "string")
	end,
}, function(player, origin, dir, _weaponId)
	-- _weaponId kommer från klienten och används ALDRIG: servern äger vapenvalet.
	if dir.Magnitude < 0.9 or dir.Magnitude > 1.1 then
		return
	end
	-- Nedslagen skjuter inte. Kontrollen ligger FÖRE takten och magasinet: en nedslagen
	-- ska varken bränna patroner eller värma sin token-bucket.
	local shooter = player.Character
	if shooter and shooter:GetAttribute("Downed") == true then
		return
	end
	-- STATION = SAFEZONE (08-31): ingen eld ombord. Platsdelningen (D1) gör detta
	-- överflödigt; tills dess är OnStation-attributet (StationRuntime) auktoriteten.
	if player:GetAttribute("OnStation") == true then
		return
	end
	if GearService.isBusy(player) then
		syncSoon(player) -- klienten kan ha predikterat ned ammon: rätta HUD:en
		return -- draw/holster/don-animation pågår
	end
	-- takten mäts mot vapnets rpm; peek först så ett strypt skott inte äter en patron
	local slotId, peekItem, peek = GearService.activeWeapon(player)
	if not peek then
		return -- inget vapen i handen = inget skott
	end
	local bucketKey = tostring(slotId) .. "/" .. tostring(peekItem and (peekItem :: any).uid or "")
	if not takeToken(player, peek.rpm or 600, bucketKey, peek.auto ~= false) then
		syncSoon(player)
		return
	end
	local ok, w, it = GearService.consumeShot(player)
	if not ok or not w then
		syncSoon(player) -- tomt magasin = tyst (klienten torrklickar själv), men HUD:en rättas
		return
	end

	local char = player.Character
	local head = char and char:FindFirstChild("Head")
	if not head then
		return
	end
	if (origin - (head :: BasePart).Position).Magnitude > MAX_ORIGIN_DIST then
		return
	end

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { char :: Instance }

	local unit = dir.Unit
	local melee = w.melee == true
	local range = melee and MELEE_RANGE or (w.range or 300)
	-- KNIV: strålen MÅSTE utgå från kroppen. `origin` är klientens KAMERA och i tredjeperson
	-- ligger den 8-12 studs BAKOM huvudet — en 5-studs närstrid därifrån slutar bakom ryggen.
	local rayOrigin = melee and (head :: BasePart).Position or origin
	-- SKOTTET ANNONSERAS oavsett utfall: maskiner ska kunna reagera på att någon skjuter
	-- MOT dem, inte bara på att de blev träffade.
	-- 09-06c: vapnet foljer med skottet. Raid.RaidTally lyssnar och kan darmed avgora
	-- "bara ljuddampat", "inte ett skott avlossat" och "tre olika kalibrar" utan att
	-- skjutkedjan behover veta att questsystemet finns.
	HitRouter.fireShot({
		origin = rayOrigin, dir = unit, range = range, shooter = player,
		def = it and (it :: any).def or nil,
		ammo = (type(w.ammo) == "string") and w.ammo or nil,
		melee = melee,
	})

	-- KNALLEN UT TILL DE ANDRA. Platsen är HUVUDET, inte `origin`: origin är skyttens KAMERA,
	-- och i tredjeperson ligger den upp till 14 studs bakom kroppen (MAX_ORIGIN_DIST) -- ljudet
	-- ska komma från gubben man ser skjuta. Kniven låter inte.
	if not melee then
		local muzzle = (head :: BasePart).Position + unit * 1.2
		local key = WeaponSfx.classOf(w)
		if workspace:GetAttribute("DevHearOwnShots") == true then
			Remotes.fireAllExcept("combat_shot", nil, muzzle, key)
		else
			Remotes.fireAllExcept("combat_shot", player, muzzle, key)
		end
	end
	local pellets = math.clamp(math.floor(w.pellets or 1), 1, 16)
	local spread = math.rad(w.spreadDeg or 0)
	local base = CFrame.lookAt(rayOrigin, rayOrigin + unit)

	-- Träffar samlas per humanoid: en hagelsvärm ska ge ETT kvitto med totalskadan.
	-- `head` = träffade NÅGON hagel huvudet; det avgör både krasch-ljudet och om en
	-- nedslagen avrättas på fläcken.
	-- `part` = den senast träffade delen. För en spelare är den ointressant (kroppsdelen
	-- är redan inräknad i skadan), men för en MASKIN är den hela poängen — en kula i en
	-- rotor betyder något helt annat än en i skrovet. Den bärs vidare via HitRouter.
	local hits: { [Humanoid]: { dmg: number, pos: Vector3, head: boolean, part: BasePart? } } = {}
	for _ = 1, pellets do
		local d = unit
		if pellets > 1 and spread > 0 then
			d = (base * CFrame.Angles(rng:NextNumber(-spread, spread), rng:NextNumber(-spread, spread), 0)).LookVector
		end
		local result = workspace:Raycast(rayOrigin, d * range, params)
		-- 09-14 OKENKARTAN GLAS: genom rutan och vidare. castOrigin/castRange/castParams är strålens
		-- fortsättning; utan glasträff är de exakt rayOrigin/range/params som förut.
		local castOrigin, castRange, castParams = rayOrigin, range, params
		if result and CollectionService:HasTag(result.Instance, GLASS_TAG) then
			local glassFilter: { Instance } = { char :: Instance }
			for _ = 1, GLASS_MAX_PANES do
				local r = result
				if not (r and CollectionService:HasTag(r.Instance, GLASS_TAG)) then
					break
				end
				local pane = r.Instance
				local outcome = "absent"
				if GlassService then
					outcome = GlassService.hit(pane, r.Position, d, (type(w.damage) == "number") and w.damage or 0, player)
				end
				table.insert(glassFilter, pane) -- ACKUMULERAS: rutan kan aldrig träffas igen av detta hagel
				castRange -= (r.Position - castOrigin).Magnitude + GLASS_SKIN
				if castRange <= 0 or (melee and outcome ~= "broken") then
					result = nil
					break
				end
				castOrigin = r.Position + d * GLASS_SKIN
				castParams = RaycastParams.new()
				castParams.FilterType = Enum.RaycastFilterType.Exclude
				castParams.FilterDescendantsInstances = glassFilter
				result = workspace:Raycast(castOrigin, d * castRange, castParams)
			end
		end
		if not result and not melee and castRange > 0 then
			-- TRÄFFHJÄLP MOT MASKINERNA. En grift är en liten, oregelbunden silhuett som
			-- rör sig fort hundra studs upp; en stråle utan tjocklek gör den orimligt svår
			-- att träffa jämfört med en spelarkropp. En andra svep-stråle med lite radie
			-- fångar de skott som strök längs kanten.
			--
			-- Den körs BARA när den vanliga strålen missade allt, och godtas bara mot något
			-- som bär Griftet-taggen. Precisionen belönas fortfarande: en direktträff på ett
			-- blad ger full delskada, hjälpen ger bara skrovträffen (och splittret).
			local sweep = workspace:Spherecast(castOrigin, AIM_ASSIST_RADIUS, d * castRange, castParams)
			if sweep and sweep.Instance then
				local am = sweep.Instance:FindFirstAncestorOfClass("Model")
				if am and CollectionService:HasTag(am, "Griftet") then
					result = sweep
				end
			end
		end
		if result then
			local model = result.Instance:FindFirstAncestorOfClass("Model")
			local hum = model and model:FindFirstChildOfClass("Humanoid")
			if hum and hum.Health > 0 then
				local bodyPart = bodyPartOf(result.Instance.Name)
				-- P2: ALL skada går genom pansar×pen-matrisen — aldrig rå damage
				local dmg = Balance.damage(w.damage, w.ammoPen, acFor(model :: Model, bodyPart), bodyPart)
				local acc = hits[hum]
				if acc then
					acc.dmg += dmg
					acc.head = acc.head or (bodyPart == "Head")
					acc.part = result.Instance :: BasePart
				else
					hits[hum] = {
						dmg = dmg, pos = result.Position, head = bodyPart == "Head",
						part = result.Instance :: BasePart,
					}
				end
			end
		end
	end
	for hum, acc in hits do
		-- SAFEZONE: skott utifrån biter inte på någon som står ombord på stationen.
		local vchar = hum.Parent
		local vplayer = (vchar and vchar:IsA("Model")) and Players:GetPlayerFromCharacter(vchar :: Model) or nil
		if vplayer and vplayer:GetAttribute("OnStation") == true then
			continue
		end
		-- SQUAD (09-06): squadkamrater kan inte skada varandra.
		if vplayer and vplayer ~= player and PartyService.same(player, vplayer) then
			continue
		end
		-- 08-31 DJUP: skillträdets Överlevnad sänker tagen skada (capad −20 % i Config.Skills).
		-- 09-01 ANVÄNDARBESLUT: GearDamageTakenMult (GearStats 08-22) kopplas OCKSÅ — ja, den
		-- staplar ovanpå Balance-AC-matrisen (tungt pansar skyddar dubbelt); balansen tunas
		-- i GearStats.damageTakenMult-kurvan, inte här.
		if vplayer and vchar then
			local c2 = vchar :: Model
			local sMult = c2:GetAttribute("SkillDamageTakenMult")
			if typeof(sMult) == "number" and sMult > 0 and sMult < 1 then
				acc.dmg *= sMult
			end
			local gMult = c2:GetAttribute("GearDamageTakenMult")
			if typeof(gMult) == "number" and gMult > 0 and gMult <= 1 then
				acc.dmg *= gMult
			end
		end
		-- ALL skada mot spelare går genom DownService. Utfallet är "hit" | "downed" | "killed".
		local outcome: string
		local apexDamage = vchar and vchar:FindFirstChild("ApexDamage")
		if apexDamage and apexDamage:IsA("BindableFunction") and vchar:GetAttribute("ApexSpider") == true then
			-- Apex owns shield/leg health before the existing kill-credit branch runs.
			outcome = apexDamage:Invoke(acc.dmg, acc.part, acc.pos, player)
		else
			outcome = DownService.damage(hum, acc.dmg, acc.head)
		end
		if outcome == "killed" then
			-- awardKill äger dedupe (samma Humanoid krediteras en gång) och hela
			-- anti-pubstomp-regeln — bot vs spelare vs skyddad spelare.
			local awardedXp, protectedKill = ProgressionService.awardKill(player, hum)
			-- Quests: skyddad kill eller dedupad kill (xp 0) räknas ALDRIG.
			-- 09-06c: VAPNET och TRAFFPUNKTEN med. Kontrakten fragar efter kofot, hagel
			-- inom tio studs och "ett vapen du byggt sjalv" -- allt det ar egenskaper hos
			-- skottet, och de finns bara har. "byggt sjalv" star INTE pa riggposten (den
			-- bor pa stashinstansen) -- QuestService slar upp den.
			QuestService.noteKill(player, hum, awardedXp, protectedKill, {
				def = it and (it :: any).def or nil,
				uid = it and (it :: any).uid or nil,
				ammo = (type(w.ammo) == "string") and w.ammo or nil,
				melee = melee,
				pos = acc.pos,
			})
		end
		-- SKADETALET SKICKAS INTE. Skytten ska höra att han träffade, inte läsa hur mycket —
		-- klienten kan inte visa en siffra den aldrig fått.
		Remotes.fireClient("combat_hit", player, acc.pos, acc.head, outcome)

		-- TRÄFFZONEN vidare till den som vill veta. Bara maskiner: spelarskada har sin egen
		-- väg genom DownService och ska inte kunna avlyssnas härifrån.
		if not vplayer and vchar and vchar:IsA("Model") and acc.part then
			HitRouter.fire({
				model = vchar :: Model,
				part = acc.part :: BasePart,
				damage = acc.dmg,
				position = acc.pos,
				head = acc.head,
				shooter = player,
			})
		end
	end

	-- P2: förbrukning spåras per skott när spelaren är i raid (extrakt återlämnar brought-consumed)
	if not melee and type(w.ammo) == "string" and player:GetAttribute("InRaid") == true then
		ConsumedTracker.add(player, w.ammo, 1)
	end
	-- HUD-ammon: klienten räknar ned lokalt, servern rättar max ~4 ggr/s (och vid reload_done)
	if not melee then
		syncSoon(player)
	end
	local _ = it
end)

-- ===== Måltavlor: banan (3 st) + kartan (4 st, varav en PANSRAD — känn pen-gaten) =====
-- SKJUTBANAN FINNS BARA I RAIDPLATSEN. Att workspace.Range saknas i lobbyn ar inte ett fel
-- -- dar ska det helt enkelt inte sta nagra dockor -- sa hela maltavledelen stanger av sig
-- TYST har, samma monster som JoinGuardService/DeathReturnService anvander nar de inte kor
-- i ratt plats. Utan timeout hangde uppslaget for evigt i lobbyn och Studio skrev
-- "Infinite yield possible on Workspace:WaitForChild(Range)" vid varje boot (KANON par. 4).
local RANGE_WAIT = 10
local rangeFound = workspace:FindFirstChild("Range") or workspace:WaitForChild("Range", RANGE_WAIT)
if not rangeFound then
	return -- ingen skjutbana i denna plats: inga maltavlor, ingen varning
end
local range: Instance = rangeFound
-- Mallen daremot MASTE finnas i bada platserna. Saknas den ar det ett riktigt fel: varna.
local templateFound = SS:FindFirstChild("DummyTemplate") or SS:WaitForChild("DummyTemplate", BOOT_WAIT)
if not (templateFound and templateFound:IsA("Model")) then
	warn("[Combat] ServerStorage.DummyTemplate saknas - maltavlorna byggs inte")
	return
end
local template: Model = templateFound
type DummySpec = { cf: CFrame, hp: number, ac: number, helmet: boolean, lootTier: number }
local SPECS: { DummySpec } = {
	-- Banan: olåsta A1-motsvarigheter
	{ cf = CFrame.new(0, 3, -5), hp = 60, ac = 0, helmet = false, lootTier = 1 },
	{ cf = CFrame.new(-5, 3, -20), hp = 60, ac = 0, helmet = false, lootTier = 1 },
	{ cf = CFrame.new(6, 3, -35), hp = 60, ac = 0, helmet = false, lootTier = 1 },
	-- Kartan v4: containerterminalen — 3× A1 + 1× A2-vakt (AC2!)
	{ cf = CFrame.new(3750, 3, -1130), hp = 60, ac = 0, helmet = false, lootTier = 1 },
	{ cf = CFrame.new(4330, 3, -890), hp = 60, ac = 0, helmet = false, lootTier = 1 },
	{ cf = CFrame.new(3980, 3, -650), hp = 60, ac = 0, helmet = false, lootTier = 1 },
	{ cf = CFrame.new(4040, 3, -880), hp = 100, ac = 2, helmet = false, lootTier = 1 },
}

local function place(model: Model, cf: CFrame)
	local rootP = model:FindFirstChild("HumanoidRootPart") :: BasePart
	local torsoP = model:FindFirstChild("Torso") :: BasePart
	local headP = model:FindFirstChild("Head") :: BasePart
	local coreP = model:FindFirstChild("Core") :: BasePart
	rootP.CFrame = cf
	torsoP.CFrame = cf
	headP.CFrame = cf * CFrame.new(0, 1.75, 0)
	coreP.CFrame = cf * CFrame.new(0, 0.3, 0.65)
end

local lootRng = Random.new()

local function rollLoot(tier: number): { any }
	local out = {
		{ def = "scrap_metal", qty = lootRng:NextInteger(1, 2), fir = true },
		{ def = "ammo_pistol", qty = lootRng:NextInteger(10, 20), fir = true },
	}
	if lootRng:NextNumber() < 0.25 then
		table.insert(out, { def = "bandage", qty = 1, fir = true })
	end
	return out
end

local function spawnDummy(i: number)
	-- Banan kan rivas medan respawn-timern loper (platsbyte, nedstadning). Da ska pafyllningen
	-- sluta i stallet for att parenta en docka till ett bortkopplat trad.
	if not range.Parent then
		return
	end
	local spec = SPECS[i]
	local d = template:Clone() :: Model
	d.Name = "Dummy" .. i
	d:SetAttribute("armorClass", spec.ac)
	d:SetAttribute("helmet", spec.helmet)
	local hum = d:FindFirstChildOfClass("Humanoid") :: Humanoid
	hum.MaxHealth = spec.hp
	hum.Health = spec.hp
	place(d, spec.cf)
	if spec.ac > 0 then
		-- Pansrad = mörkare torso + bredare siluett (läsbarhetsregeln: form, inte bara färg)
		local torso = d:FindFirstChild("Torso") :: BasePart
		torso.Color = Color3.fromHex("4A5258")
		torso.Size = Vector3.new(2.5, 2.4, 1.5)
	end
	d.Parent = range
	hum.Died:Connect(function()
		for _, p in d:GetDescendants() do
			if p:IsA("BasePart") then
				p.Color = Color3.fromHex("D62B22")
			end
		end
		-- P2: bot-död droppar en server-ägd marklåda (loot-loopen börjar här)
		local rootP = d:FindFirstChild("HumanoidRootPart") :: BasePart
		LootContainerService.drop(rootP.Position, rollLoot(spec.lootTier), "bot:A" .. (spec.ac > 0 and "2" or "1"))
		task.delay(0.35, function()
			d:Destroy()
		end)
		task.delay(6, function()
			spawnDummy(i)
		end)
	end)
end

for i = 1, #SPECS do
	spawnDummy(i)
end
