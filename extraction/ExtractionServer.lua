--!nonstrict
-- ExtractionServer
-- Script (vanligt Script). Place in ServerScriptService. Name it "ExtractionServer".
--
-- Auktoritativ logik. Varje extraction point har EN gemensam cykel.
-- Klienten skickar noll argument och kan darfor inte peka ut vilket skepp,
-- vilken spelare eller vilken tid som ska galla.
--
-- Cykeln, med standardvarden.
--   Idle        dorrarna oppna, skeppet landat, lamporna slackta
--   Booting     4s vid datorn, avbryts om operatoren gar darifran
--   Extracting  30s nedrakning, dorrarna oppna, lamporna blinkar
--   Sealing     4s, dorrarna glider igen
--   avfard      alla i rummet teleporteras, skeppet lyfter
--   Departed    14s, skeppet svavar och landar
--   Idle igen

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")
local ServerStorage = game:GetService("ServerStorage")
local TweenService = game:GetService("TweenService")

local ExtractionShared = require(ReplicatedStorage:WaitForChild("ExtractionShared"))
local LobbyAdapter = require(ServerScriptService:WaitForChild("ExtractionLobbyAdapter"))

-- 09-06 ATERRESAN (D2): i raidplatsen skickas en extraherad spelare till Playerroom
-- (Raid.ExtractReturnService). Saknas modulen, eller ar det combined/Studio, galler
-- LobbySpawn i denna plats precis som forr -- flytten dit gors alltid (se depart).
local ReturnService = nil
do
	local raidFolder = ServerScriptService:FindFirstChild("Raid")
	local mod = raidFolder and raidFolder:FindFirstChild("ExtractReturnService")
	if mod and mod:IsA("ModuleScript") then
		local okR, res = pcall(require, mod)
		if okR then
			ReturnService = res
		else
			warn("[Extraction] ExtractReturnService kunde inte laddas: " .. tostring(res))
		end
	end
end

local TICK_RATE = 10
local REQUEST_COOLDOWN = 0.35
local SUCCESS_HOLD = 0.6 -- kort, cutscenen tar over direkt
local DOOR_OPEN_TIME = 2

-- Hur lange boardingen far ta innan armen borjar fallas in. Utan detta korde
-- moveStow DIREKT vid depart, alltsa i samma ogonblick som besattningen ska
-- springa ut pa gangen -- den drogs undan under fotterna pa dem.
local BOARD_TIME = 3.5

-- ---------------------------------------------------------------------------
-- Remotes och signaler
-- ---------------------------------------------------------------------------

local remotes = ReplicatedStorage:FindFirstChild(ExtractionShared.REMOTES_FOLDER)
if not remotes then
	local folder = Instance.new("Folder")
	folder.Name = ExtractionShared.REMOTES_FOLDER
	folder.Parent = ReplicatedStorage
	remotes = folder
end

local function ensureRemote(name: string): RemoteEvent
	local existing = remotes:FindFirstChild(name)
	if existing and existing:IsA("RemoteEvent") then
		return existing
	end
	local remote = Instance.new("RemoteEvent")
	remote.Name = name
	remote.Parent = remotes
	return remote
end

local startRequest = ensureRemote("StartRequest")
local stateEvent = ensureRemote("State")

local staleCancel = remotes:FindFirstChild("CancelRequest")
if staleCancel then
	staleCancel:Destroy()
end

local signals = ServerStorage:FindFirstChild("ExtractionSignals")
if not signals then
	local folder = Instance.new("Folder")
	folder.Name = "ExtractionSignals"
	folder.Parent = ServerStorage
	signals = folder
end

local function ensureSignal(name: string): BindableEvent
	local existing = signals:FindFirstChild(name)
	if existing and existing:IsA("BindableEvent") then
		return existing
	end
	local event = Instance.new("BindableEvent")
	event.Name = name
	event.Parent = signals
	return event
end

-- Avfyras nar en spelare akte med. ExtractionSettleBridge lyssnar och gor looten
-- permanent -- utan den ar hela cykeln ren teater.
local playerExtracted = ensureSignal("PlayerExtracted")

-- Serversidig ingang till samma start som E-knappen. Rokttester och admin-verktyg kan
-- inte avfyra en RemoteEvent till sig sjalva, och ska inte behova en egen kopia av
-- villkoren. Samma kontroller kors, samma vagran skickas tillbaka.
local startRequestServer = ensureSignal("StartRequestServer")

-- ---------------------------------------------------------------------------
-- Dorrar
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- Blender-riggen
-- ---------------------------------------------------------------------------
-- Finns ServerStorage.RigLaunch och ar komplexet riggat, sa AGER den publicerade
-- animationen all rorelse: dorrar, gangbrygga, ben och sjalva lyftet.  Tween-
-- vagen nedanfor stangs da av, del for del.
--
-- Varfor: koden under det har var en handskriven imitation av animate.py -- egna
-- kurvor, egen tidsaxel, egen uppfattning om nar benen fars in.  Den kunde
-- aldrig se ut som Blender-filmen, for den var inte Blender-filmen.
--
-- Tidsaxeln ar animate.py:s: klippet har 1.5 s med oppna dorrar innan tillslut-
-- ningen borjar, sa nar SEALING startar spolar vi dit i stallet for till noll.
local ANIM_SEAL0 = 1.5

-- Fylls i vid register.  Bar bade klipp-id och lyftkurvan.
local RigLaunchModule = nil

-- Ar riggen inkopplad?  Ett booleskt svar, INTE ett sparat spar.
--
-- Ett spar som laddades vid register() och lag kvar tills uppskjutningen drev
-- bara dorrleden: ShipRoot, LegRoot1 och ArmRoot stod pa 0 hela korningen medan
-- sjalva ComplexRoot -- riggens forankrade ROT -- akte upp 900 studs och tog med
-- sig allt som hangde i den.  Ett spar som laddades precis fore uppspelning drev
-- i stallet allt korrekt pa samma rigg och samma server: ShipRoot 900,
-- ComplexRoot 0.00, ben 170 grader, arm 80.  Skillnaden var sparets alder.
-- Darfor sparas inget spar langre.
local function rigTrack(state)
	return state.rigReady == true
end

local function rigPlay(state)
	if not state.rigReady or not state.rigLoad then
		return false
	end

	-- Farskt spar, laddat har och nu.  Se rigTrack ovan for varfor.
	if state.rigTrack then
		state.rigTrack:Stop(0)
		state.rigTrack:Destroy()
	end
	local track = state.rigLoad()
	if not track then
		warn("[ExtractionServer] kunde inte ladda uppskjutningsklippet")
		return false
	end
	state.rigTrack = track

	track:Stop(0)
	track:Play(0)
	track.TimePosition = ANIM_SEAL0

	-- LYFTET drivs har, inte i klippet.
	--
	-- Nar klippet bar ShipRoots 900-studs-translation lade Roblox den pa riggens
	-- ROT: ComplexRoot akte upp 900 och tog med sig allt som hangde i den (dorren
	-- matte 900.05 = sqrt(9.6^2 + 900^2)), medan ShipRoot-ledens egen Transform
	-- stod pa 0 och benen aldrig fallde in.  Ett spar som stegades for hand gjorde
	-- ratt; ett som spelade i realtid inte.  Root motion gar inte att lita pa for
	-- en sa stor translation.
	--
	-- Kurvan ar Blenders egen, h = H * f^2.2 -- samma tal som filmen.
	local shipPart = state.shipPart
	do
		-- EGEN pollett, inte state.generation.
		--
		-- setPhase raknar upp generation vid VARJE fasbyte.  Lyftet startas i
		-- SEALING, och fyra sekunder senare gar fasen till DEPARTED -- da sag
		-- loopen en ny generation och kopplade ner sig sjalv, langt innan lyftet
		-- ens borjar vid 11 sekunder.  Raketen stod stilla hela cykeln.
		-- Polletten byts bara nar en NY uppskjutning startar eller nar riggen
		-- stalls hem.
		state.liftToken = (state.liftToken or 0) + 1
		local myToken = state.liftToken
		local home = state.shipHomeCF or (shipPart and shipPart.CFrame)
		state.shipHomeCF = home
		if state.liftConn then
			state.liftConn:Disconnect()
		end
		state.liftConn = RunService.Heartbeat:Connect(function()
			if state.liftToken ~= myToken or not track.IsPlaying then
				if state.liftConn then
					state.liftConn:Disconnect()
					state.liftConn = nil
				end
				if shipPart then shipPart.CFrame = home end
				return
			end
			-- LYFTET GAR PA KLIPPETS KLOCKA, inte pa vaggklockan.
			--
			-- Servern spelar inte klippet i realtid: matt gick det 10.4 sekunder
			-- pa 24, alltsa 0.43x.  Med lyftet pa os.clock() gick raketen langt
			-- innan benen hunnit fallas in.  Att i stallet skriva TimePosition
			-- sjalv hjalpte dorren men inte benen, och Speed = 0 stoppade
			-- klippet helt.  Enklast och stabilast: las lyftet till sparets EGEN
			-- tid -- da gar allt i takt oavsett hur fort servern hinner.
			local elapsed = track.TimePosition - ANIM_SEAL0

			-- Delens CFrame, inte en led.  ShipRoot ar forankrad och ingar inte
			-- i den animerade ledkedjan, sa ingen animationslosare kan tolka
			-- flytten som root motion.  Benen foljer med: deras Motor6D sitter i
			-- ShipRoot.
			if shipPart and home then
				shipPart.CFrame = home * CFrame.new(0, RigLaunchModule.liftAt(elapsed), 0)
			end
		end)
	end
	if state.model then
		state.model:SetAttribute("RigPlaying", os.clock())
	end
	return true
end

local function rigHome(state)
	-- Stop() lamnar lederna i sitt VILOLAGE, och riggen byggdes med skeppet
	-- nere, benen ute och dorrarna oppna.  Alltsa ar stopp = hemma.
	--
	-- Men: skeppet satter ner exakt nar DEPARTED tar slut (SealTime 4 +
	-- ReopenDelay 23 = klippets 28.5 s = nedslaget), och DAREFTER ligger de tva
	-- sekunderna dar dorrarna gar upp igen.  Stoppar vi har snappar de upp i
	-- stallet for att aka.  Ar klippet redan forbi nedslaget far det spela klart
	-- sjalvt -- det ar inte loopat.
	local track = state.rigTrack
	if track and track.IsPlaying and track.TimePosition < 28.0 then
		track:Stop(0.25)
	end
	if state.liftConn then
		state.liftConn:Disconnect()
		state.liftConn = nil
	end
	if state.shipPart and state.shipHomeCF then
		state.shipPart.CFrame = state.shipHomeCF
	end
end

local function closedCFrameFor(part: BasePart): CFrame
	local offset = part:GetAttribute(ExtractionShared.ATTR_CLOSE_OFFSET)
	return part.CFrame * CFrame.new(offset * part.Size)
end

local function cacheDoors(model: Instance)
	local doors = {}

	for _, part in ExtractionShared.getDoors(model) do
		table.insert(doors, {
			part = part,
			open = part.CFrame,
			closed = closedCFrameFor(part),
		})
	end

	return doors
end

-- Infallbara delar. Samma monster som dorrarna, men offseten ar en hel CFrame
-- sa att ben kan fallas upp och armar svanga undan, inte bara glida.
-- Delar som sitter PA raketen maste sparas i raketens egen rymd, annars skulle
-- en utfallning mitt i flykten dra benen tillbaka till startplattan.
local function cacheStow(model: Instance, ship: Model?)
	local parts = {}

	for _, part in ExtractionShared.getStowParts(model) do
		local offset = part:GetAttribute(ExtractionShared.ATTR_STOW)
		local inShip = ship ~= nil and part:IsDescendantOf(ship)

		local entry = {
			part = part,
			inShip = inShip,
			deployed = part.CFrame,
			stowed = part.CFrame * offset,
		}

		if inShip then
			local pivot = ship:GetPivot()
			entry.relDeployed = pivot:ToObjectSpace(part.CFrame)
			entry.relStowed = entry.relDeployed * offset
		end

		table.insert(parts, entry)
	end

	return parts
end

local function stowTarget(state, entry, stowed: boolean): CFrame
	if entry.inShip and state.ship then
		local pivot = state.ship:GetPivot()
		return pivot * (if stowed then entry.relStowed else entry.relDeployed)
	end
	return if stowed then entry.stowed else entry.deployed
end

local function moveStow(state, stowed: boolean, duration: number)
	if rigTrack(state) then return end   -- animationen ager den har rorelsen
	local info = TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut)

	for _, entry in state.stow do
		if entry.part.Parent then
			TweenService:Create(entry.part, info, { CFrame = stowTarget(state, entry, stowed) }):Play()
		end
	end
end

local function snapStow(state, stowed: boolean)
	if rigTrack(state) then return end   -- animationen ager den har rorelsen
	for _, entry in state.stow do
		if entry.part.Parent then
			entry.part.CFrame = stowTarget(state, entry, stowed)
		end
	end
end

local function moveDoors(state, closed: boolean, duration: number)
	if rigTrack(state) then return end   -- animationen ager den har rorelsen
	local info = TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut)

	for _, door in state.doors do
		if door.part.Parent then
			local goal = if closed then door.closed else door.open
			TweenService:Create(door.part, info, { CFrame = goal }):Play()
		end
	end
end

-- Sista tickens sanning. En nastan stangd dorr ar samma sak som en oppen dorr
-- for den som skjuter genom den.
local function snapDoors(state, closed: boolean)
	if rigTrack(state) then return end   -- animationen ager den har rorelsen
	for _, door in state.doors do
		if door.part.Parent then
			door.part.CFrame = if closed then door.closed else door.open
		end
	end
end

-- ---------------------------------------------------------------------------
-- Skeppet
-- ---------------------------------------------------------------------------

-- Modeller kan inte tweenas direkt. Vi tweenar ett CFrameValue och later
-- varje andring pivotera modellen. Det replikerar som vanliga CFrame-updates.
local function setupShip(state)
	local ship = ExtractionShared.getShip(state.model)
	if not ship then
		return
	end

	-- Utan PrimaryPart ar en modells pivot dess BOUNDING BOX-MITT. Den flyttar
	-- sig sa fort benen falls in -- och cacheStow sparar benens lagen RELATIVT
	-- pivoten, sa varje ben som ror sig flyttar malet for alla andra. Motorn ar
	-- en fast del och ger en pivot som star still.
	if not ship.PrimaryPart then
		ship.PrimaryPart = ship:FindFirstChild("EngineBay")
			or ship:FindFirstChildWhichIsA("BasePart")
	end

	state.ship = ship
	state.shipOrigin = ship:GetPivot()

	local value = Instance.new("CFrameValue")
	value.Name = "ExtractionShipPivot"
	value.Value = state.shipOrigin
	value.Parent = ship

	-- Aven den har.  Ett enda vardebyte hade PivotTo:at HELA skeppsmodellen
	-- mitt i klippet och dragit med sig allt som ar svetsat i samma enhet.
	value.Changed:Connect(function(newValue: CFrame)
		if rigTrack(state) then
			return
		end
		if ship.Parent then
			ship:PivotTo(newValue)
		end
	end)

	state.shipValue = value
end

-- Riktningen ar inte kosmetik. Sine/InOut bromsar in pa vag UPP, och en raket
-- med konstant dragkraft och sjunkande massa accelererar hela vagen -- mattt i
-- Blender-filmen till 94/237/180 studs per sekund, alltsa snabbast i mitten.
-- Quart/In pa lyftet och Quart/Out pa landningen ger 26/113/282 i stallet:
-- knappt markbar vid slappet, snabbast nar den lamnar bild, mjuk sattning.
local function moveShip(state, targetCFrame: CFrame, duration: number,
	direction: Enum.EasingDirection?)
	-- Sparren sitter HAR och inte bara hos den som anropar.  Matt under en
	-- riktig korning: ShipRoot-ledens Transform stod pa 0 hela vagen medan
	-- skeppet anda gick upp 900 studs -- lyftet kom alltsa fran tweenen, och den
	-- slapade med sig dorren (900.05 = sqrt(9.6^2 + 900^2)).  Nagon vag forbi
	-- guarden i runShipSequence fanns.  Attributet gor det synligt om det
	-- upprepas.
	if rigTrack(state) then
		if state.model then
			state.model:SetAttribute("TweenShipBlocked", os.clock())
		end
		return
	end
	if not state.ship or not state.shipValue then
		return
	end

	if state.shipTween then
		state.shipTween:Cancel()
	end

	state.shipValue.Value = state.ship:GetPivot()

	local tween = TweenService:Create(
		state.shipValue,
		TweenInfo.new(duration, Enum.EasingStyle.Quart,
			direction or Enum.EasingDirection.InOut),
		{ Value = targetCFrame }
	)

	state.shipTween = tween
	tween:Play()
end

local function shipHome(state)
	if rigTrack(state) then
		rigHome(state)
		return
	end
	if not state.ship or not state.shipOrigin then
		return
	end

	if state.shipTween then
		state.shipTween:Cancel()
		state.shipTween = nil
	end

	state.shipValue.Value = state.shipOrigin
	state.ship:PivotTo(state.shipOrigin)
end

-- Lyft, svavning och landning. Generationen ser till att en avbruten cykel
-- inte far sina fordrojda steg utforda i efterhand.
local function runShipSequence(state, config)
	if rigTrack(state) then
		return          -- lyft, svavning och landning ligger i klippet
	end
	if not state.ship then
		return
	end

	local generation = state.generation
	local up = state.shipOrigin + Vector3.new(0, config.ShipLiftHeight, 0)
	local hover = ExtractionShared.getHoverTime(config)

	-- Ben in, klammor slapp, gangbrygga undan -- men FORST efter boardingen.
	local stowDuration = math.max(0.6, (config.ShipHoldTime - BOARD_TIME) * 0.8)
	task.delay(math.min(BOARD_TIME, config.ShipHoldTime * 0.5), function()
		if state.generation == generation then
			moveStow(state, true, stowDuration)
		end
	end)

	task.delay(config.ShipHoldTime, function()
		if state.generation == generation then
			moveShip(state, up, config.ShipLiftTime, Enum.EasingDirection.In)
		end
	end)

	-- Benen fylls ut under svavningen, medan raketen star stilla. Att gora det
	-- mitt i en rorelse hade siktat mot ett gammalt lage.
	task.delay(config.ShipHoldTime + config.ShipLiftTime + 0.2, function()
		if state.generation == generation then
			moveStow(state, false, math.max(0.8, hover * 0.5))
		end
	end)

	task.delay(config.ShipHoldTime + config.ShipLiftTime + hover, function()
		if state.generation == generation then
			moveShip(state, state.shipOrigin, config.ShipDescendTime,
				Enum.EasingDirection.Out)
		end
	end)
end

-- ---------------------------------------------------------------------------
-- Knapptrycket
-- ---------------------------------------------------------------------------
-- Operatoren stracker sig fram och trycker pa tangentbordet under hela Booting.
-- Ingen animations-asset behovs och ingen maste publiceras: hogra axelns
-- Motor6D poseras direkt. Att gora det pa SERVERN ar poangen -- C0 replikerar,
-- sa alla i rummet ser samma sak, inte bara den som tryckte.

-- Skrivandet ar numera en PUBLICERAD animation, inte Motor6D-petning.
-- ConsoleTyping, asset id removed: 3 s tvahandsknappande, 46 keyframes,
-- byggd av mixamo_r15/typing_anim.py och publicerad via samma Open Cloud-vag
-- som Mixamo-klippen. Att spela den fran SERVERN gor att alla i rummet ser den.
--
-- Varfor detta ar battre an C0-petningen det ersatter: en riktig AnimationTrack
-- blandas med spelarens ovriga animationer efter Priority i stallet for att
-- skriva over leden rakt av, och den kan inte lamna armarna hangande om
-- skriptet dor mitt i.
-- Nytt id, inte en PATCH pa det gamla: Roblox cachar mesh- och
-- animationsinnehall per assetId inom en Studio-session, sa en uppdatering av
-- samma id hade fortsatt spela den gamla rorelsen tills Studio startades om.
-- Skillnaden mot den forra animationen: nedslaget gar NED i stallet for upp.
local TYPING_ANIMATION = "rbxassetid://0"
local typing = {}

local function poseOperator(player: Player?, on: boolean)
	if not player then
		return
	end

	if not on then
		local track = typing[player]
		typing[player] = nil
		if track then
			pcall(function()
				track:Stop(0.25)
			end)
		end
		return
	end

	if typing[player] then
		return
	end

	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if not humanoid then
		return
	end

	local animator = humanoid:FindFirstChildOfClass("Animator")
	if not animator then
		animator = Instance.new("Animator")
		animator.Parent = humanoid
	end

	local animation = Instance.new("Animation")
	animation.AnimationId = TYPING_ANIMATION

	local ok, track = pcall(function()
		return animator:LoadAnimation(animation)
	end)
	if not ok or not track then
		warn("[Extraction] kunde inte ladda skrivanimationen: " .. tostring(track))
		return
	end

	track.Priority = Enum.AnimationPriority.Action
	track.Looped = false
	track:Play(0.2)
	typing[player] = track
end

-- ---------------------------------------------------------------------------
-- State per extraction point
-- ---------------------------------------------------------------------------

local points = {}
local lastRequest = {}

local function setPhase(state, phase: string, duration: number)
	state.phase = phase
	state.endsAt = os.clock() + duration
	state.generation += 1

	state.model:SetAttribute(ExtractionShared.ATTR_PHASE, phase)
	state.model:SetAttribute(ExtractionShared.ATTR_ENDS_AT, workspace:GetServerTimeNow() + duration)
end

local function toIdle(state)
	poseOperator(state.operator, false)
	state.operator = nil
	setPhase(state, ExtractionShared.PHASE_IDLE, 0)
	moveDoors(state, false, DOOR_OPEN_TIME)
	shipHome(state)
	snapStow(state, false)
end

local function register(model: Instance)
	if points[model] or not model:IsDescendantOf(workspace) then
		return
	end

	local state = {
		model = model,
		phase = ExtractionShared.PHASE_IDLE,
		endsAt = 0,
		riders = 0,
		generation = 0,
		operator = nil,
		doors = cacheDoors(model),
	}

	setupShip(state)
	state.stow = cacheStow(model, state.ship)

	-- Riggen ar frivillig: saknas RigLaunch, eller ar komplexet inte byggt som
	-- rigg, faller allt tillbaka pa tween-vagen ovan.
	local rigModule = ServerStorage:FindFirstChild("RigLaunch")
	if rigModule and rigModule:IsA("ModuleScript") then
		local ok, res = pcall(function()
			return require(rigModule).track(model)
		end)
		if ok and res then
			-- Sparet kastas direkt.  Det ar BARA ett prov pa att riggen och
			-- klippet finns; det som spelas laddas om vid varje uppskjutning.
			res:Destroy()
			state.rigReady = true
			RigLaunchModule = require(rigModule)
			-- den forankrade delen som lyftet flyttar
			local sp = model:FindFirstChild("ShipRoot", true)
			if sp and sp:IsA("BasePart") then
				state.shipPart = sp
			end
			state.rigLoad = function()
				local ok2, t = pcall(function()
					return require(rigModule).track(model)
				end)
				if ok2 and t then
					t.Looped = false
					return t
				end
				return nil
			end
			-- Attribut och inte bara en print: utskriften drunknar i annat brus
			-- i Output, och da gar det inte att SE om riggen ar inkopplad eller
			-- om tween-vagen tyst tog over igen.
			model:SetAttribute("RigAnimation", true)
			print("[ExtractionServer] Blender-klippet inkopplat -- tween-rorelsen av")
		elseif not ok then
			warn("[ExtractionServer] RigLaunch.track kastade: " .. tostring(res))
		end
	end
	points[model] = state

	model:SetAttribute(ExtractionShared.ATTR_PHASE, ExtractionShared.PHASE_IDLE)
	model:SetAttribute(ExtractionShared.ATTR_ENDS_AT, 0)
	model:SetAttribute(ExtractionShared.ATTR_RIDERS, 0)
end

for _, model in CollectionService:GetTagged(ExtractionShared.TAG) do
	register(model)
end
CollectionService:GetInstanceAddedSignal(ExtractionShared.TAG):Connect(register)
CollectionService:GetInstanceRemovedSignal(ExtractionShared.TAG):Connect(function(model)
	points[model] = nil
end)

-- ---------------------------------------------------------------------------
-- Vilka star inne just nu
-- ---------------------------------------------------------------------------

local function ridersInside(model: Instance)
	local list = {}

	for _, player in Players:GetPlayers() do
		local root = ExtractionShared.getRoot(player)
		if root and ExtractionShared.isInside(root.Position, model) then
			table.insert(list, player)
		end
	end

	return list
end

-- ---------------------------------------------------------------------------
-- Avfard
-- ---------------------------------------------------------------------------

local function depart(state, riders, config)
	for _, player in riders do
		stateEvent:FireClient(player, "Success", {
			displayName = config.DisplayName,
			point = state.model,
			liftIn = config.ShipHoldTime,
		})
	end

	task.delay(SUCCESS_HOLD, function()
		for _, player in riders do
			-- En egen trad per spelare, eftersom lobby-flytten vantar in
			-- streaming och annars hade koat upp de ovriga.
			task.spawn(function()
				if not player.Parent then
					return
				end

				local context = {
					pointName = config.DisplayName,
					point = state.model,
					duration = config.ExtractionTime,
				}

				playerExtracted:Fire(player, context)

				-- 09-06 D2: raidplats -> Playerroom, i egen trad (vantar in settle + klientens
				-- svartning, sedan TeleportAsync). LobbySpawn-flytten nedan gors ANDA: den ar
				-- vantlaget ut ur bunkern, och exakt vad Studio far nar hoppet inte finns.
				if ReturnService then
					task.spawn(function()
						local okR, res = pcall(ReturnService.send, player, context)
						if not okR then
							warn("[Extraction] ExtractReturnService kastade: " .. tostring(res))
						end
					end)
				end

				local ok, handled = pcall(LobbyAdapter.sendToLobby, player, context)
				if not ok then
					warn("[Extraction] ExtractionLobbyAdapter kastade ett fel. " .. tostring(handled))
				elseif handled ~= true then
					warn("[Extraction] " .. player.Name .. " extraherade men lobby-integrationen returnerade false.")
				end
			end)
		end
	end)
end

-- ---------------------------------------------------------------------------
-- Klientforfragan. Inga argument las in, medvetet.
-- ---------------------------------------------------------------------------

local function tryStart(player: Player)
	local now = os.clock()

	local previous = lastRequest[player]
	if previous and now - previous < REQUEST_COOLDOWN then
		return
	end
	lastRequest[player] = now

	local root = ExtractionShared.getRoot(player)
	if not root then
		return
	end

	local model = ExtractionShared.findContaining(root.Position)
	if not model then
		stateEvent:FireClient(player, "Denied", { reason = "OutOfZone" })
		return
	end

	local state = points[model]
	if not state then
		return
	end

	if state.phase ~= ExtractionShared.PHASE_IDLE then
		stateEvent:FireClient(player, "Denied", { reason = "Busy" })
		return
	end

	local config = ExtractionShared.getConfig(model)
	if not config.Enabled then
		stateEvent:FireClient(player, "Denied", { reason = "Disabled" })
		return
	end

	-- Servern kontrollerar sjalv avstandet till datorn.
	if not ExtractionShared.isAtComputer(root.Position, model, config) then
		stateEvent:FireClient(player, "Denied", { reason = "TooFarFromComputer" })
		return
	end

	state.operator = player
	poseOperator(player, true)
	setPhase(state, ExtractionShared.PHASE_BOOTING, config.BootTime)
end

startRequest.OnServerEvent:Connect(tryStart)
startRequestServer.Event:Connect(function(player: Player)
	if typeof(player) == "Instance" and player:IsA("Player") then
		tryStart(player)
	end
end)

-- ---------------------------------------------------------------------------
-- Auktoritativ loop
-- ---------------------------------------------------------------------------

local accumulator = 0
local step = 1 / TICK_RATE

RunService.Heartbeat:Connect(function(deltaTime: number)
	accumulator += deltaTime
	if accumulator < step then
		return
	end
	accumulator = 0

	local now = os.clock()

	for model, state in points do
		if not model:IsDescendantOf(workspace) then
			points[model] = nil
			continue
		end

		local config = ExtractionShared.getConfig(model)

		local riders = ridersInside(model)
		if #riders ~= state.riders then
			state.riders = #riders
			model:SetAttribute(ExtractionShared.ATTR_RIDERS, #riders)
		end

		if not config.Enabled and state.phase ~= ExtractionShared.PHASE_IDLE then
			toIdle(state)
			continue
		end

		if state.phase == ExtractionShared.PHASE_BOOTING then
			-- Operatoren maste sta kvar vid datorn hela tiden.
			local operator = state.operator
			local operatorRoot = operator and ExtractionShared.getRoot(operator) or nil
			local stillThere = operatorRoot ~= nil
				and operator.Parent ~= nil
				and ExtractionShared.isAtComputer(operatorRoot.Position, model, config)

			if not stillThere then
				if operator and operator.Parent then
					stateEvent:FireClient(operator, "Denied", { reason = "BootAborted" })
				end
				toIdle(state)
				continue
			end

			if now >= state.endsAt then
				poseOperator(state.operator, false)
				state.operator = nil
				setPhase(state, ExtractionShared.PHASE_EXTRACTING, config.ExtractionTime)
			end

		elseif state.phase == ExtractionShared.PHASE_EXTRACTING then
			if now >= state.endsAt then
				setPhase(state, ExtractionShared.PHASE_SEALING, config.SealTime)
				moveDoors(state, true, config.SealTime)
				rigPlay(state)

				-- Klippet till uppskjutningen ska ske nar KLOCKAN TAR SLUT, inte
				-- fyra sekunder senare nar dorrarna glidit igenom. Settle och
				-- lobbyflytten ligger kvar pa depart -- bara bilden flyttas fram.
				for _, rider in riders do
					stateEvent:FireClient(rider, "Launching", {
						point = model,
						-- Tid HARIFRAN till att skeppet slapper. Cutscenen antog
						-- ShipHoldTime, men den startar numera en hel SealTime
						-- tidigare: kameran svangde upp fyra sekunder for tidigt och
						-- tonade till svart precis nar raketen gick. Utifran sett
						-- lyfte den aldrig.
						liftIn = config.SealTime + config.ShipHoldTime,
					})
				end
			end

		elseif state.phase == ExtractionShared.PHASE_SEALING then
			if now >= state.endsAt then
				snapDoors(state, true)
				setPhase(state, ExtractionShared.PHASE_DEPARTED, config.ReopenDelay)
				depart(state, riders, config)
				runShipSequence(state, config)
			end

		elseif state.phase == ExtractionShared.PHASE_DEPARTED then
			if now >= state.endsAt then
				shipHome(state)
				snapStow(state, false)
				setPhase(state, ExtractionShared.PHASE_IDLE, 0)
				moveDoors(state, false, DOOR_OPEN_TIME)
			end
		end
	end
end)

Players.PlayerRemoving:Connect(function(player: Player)
	lastRequest[player] = nil
	typing[player] = nil

	for _, state in points do
		if state.operator == player then
			state.operator = nil
		end
	end
end)
