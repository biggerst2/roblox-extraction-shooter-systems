--!nonstrict
-- ExtractionClient
-- LocalScript. Place in StarterPlayer > StarterPlayerScripts. Name it "ExtractionClient".
--
-- Endast UI, effekter och kamera. Klienten avgor ingenting om huruvida
-- extraction lyckas. Nedrakningen ritas pa skarmarna INNE i byggnaden och
-- lamporna blinkar lokalt, allt drivet av attribut som servern skriver.

local ContextActionService = game:GetService("ContextActionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local TweenService = game:GetService("TweenService")
local TeleportService = game:GetService("TeleportService")

local ExtractionShared = require(ReplicatedStorage:WaitForChild("ExtractionShared"))

local remotes = ReplicatedStorage:WaitForChild(ExtractionShared.REMOTES_FOLDER)
local startRequest = remotes:WaitForChild("StartRequest")
local stateEvent = remotes:WaitForChild("State")
-- 09-06 D2: klient -> server-kvitto for aterresan (skapas av Raid.ExtractReturnService)
local returnAck = remotes:WaitForChild("ReturnAck", 15)
local ReplicatedFirst = game:GetService("ReplicatedFirst")
-- 09-06 LADDNINGSSKARM: ReplicatedFirst.LoadingScreen (samma fil i bada platserna). Saknas den
-- (gammal install) faller vi tillbaka pa den svarta rutan.
local LoadingScreen: any = nil
do
	local m = ReplicatedFirst:FindFirstChild("LoadingScreen") or ReplicatedFirst:WaitForChild("LoadingScreen", 5)
	if m and m:IsA("ModuleScript") then
		local okLS, mod = pcall(require, m)
		if okLS then
			LoadingScreen = mod
		else
			warn("[LoadingScreen] kunde inte laddas: " .. tostring(mod))
		end
	end
end

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

-- Byt har om E redan ar upptagen i ditt spel.
local INTERACT_KEY = Enum.KeyCode.E
local GAMEPAD_KEY = Enum.KeyCode.ButtonX
local ACTION_NAME = "ExtractionInteract"

-- Ditt eget publicerade gang-id ur loggen. Byt om du vill ha ett annat.
-- Laddar den inte glider klonen istallet for att ga, och cutscenen kors anda.
local WALK_ANIMATION_ID = "rbxassetid://0"

local SHOW_HUD_BAR = false
local PLAY_CUTSCENE = true
local SCREEN_RANGE = 320
local LIGHT_RANGE = 400

local ACCENT = Color3.fromRGB(255, 170, 40)
local GOOD = Color3.fromRGB(120, 235, 140)
local BAD = Color3.fromRGB(240, 90, 90)
local IDLE = Color3.fromRGB(120, 200, 255)
local GREY = Color3.fromRGB(150, 150, 150)

local BEACON_ON = Color3.fromRGB(255, 140, 20)
local BEACON_OFF = Color3.fromRGB(64, 36, 12)
local THRUSTER_ON = Color3.fromRGB(140, 210, 255)
local THRUSTER_OFF = Color3.fromRGB(38, 52, 66)

-- ---------------------------------------------------------------------------
-- HUD. Medvetet minimal, sjalva timern sitter i varlden.
-- ---------------------------------------------------------------------------

local gui = Instance.new("ScreenGui")
gui.Name = "ExtractionUI"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = 50
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui.Parent = playerGui

local function makeLabel(parent, size, position, textSize, color)
	local text = Instance.new("TextLabel")
	text.BackgroundTransparency = 1
	text.Size = size
	text.Position = position
	text.AnchorPoint = Vector2.new(0.5, 0.5)
	text.Font = Enum.Font.GothamBold
	text.TextSize = textSize
	text.TextColor3 = color
	text.TextStrokeTransparency = 0.5
	text.TextStrokeColor3 = Color3.new(0, 0, 0)
	text.Text = ""
	text.Parent = parent
	return text
end

local promptFrame = Instance.new("Frame")
promptFrame.BackgroundTransparency = 1
promptFrame.Size = UDim2.new(0, 560, 0, 80)
promptFrame.Position = UDim2.new(0.5, 0, 0.78, 0)
promptFrame.AnchorPoint = Vector2.new(0.5, 0.5)
promptFrame.Visible = false
promptFrame.Parent = gui

local promptTitle = makeLabel(promptFrame, UDim2.new(1, 0, 0, 34), UDim2.new(0.5, 0, 0.3, 0), 26, ACCENT)
local promptHint = makeLabel(promptFrame, UDim2.new(1, 0, 0, 28), UDim2.new(0.5, 0, 0.72, 0), 20, Color3.new(1, 1, 1))

local barBack = Instance.new("Frame")
barBack.Size = UDim2.new(0, 260, 0, 4)
barBack.Position = UDim2.new(0.5, 0, 0.9, 0)
barBack.AnchorPoint = Vector2.new(0.5, 0.5)
barBack.BackgroundColor3 = Color3.fromRGB(25, 25, 25)
barBack.BackgroundTransparency = 0.4
barBack.BorderSizePixel = 0
barBack.Visible = false
barBack.Parent = gui

local barFill = Instance.new("Frame")
barFill.Size = UDim2.new(0, 0, 1, 0)
barFill.BackgroundColor3 = ACCENT
barFill.BorderSizePixel = 0
barFill.Parent = barBack

local resultLabel = makeLabel(gui, UDim2.new(0, 700, 0, 60), UDim2.new(0.5, 0, 0.82, 0), 40, GOOD)
resultLabel.Visible = false
resultLabel.ZIndex = 5

local fade = Instance.new("Frame")
fade.Name = "Fade"
fade.Size = UDim2.new(1, 0, 1, 0)
fade.BackgroundColor3 = Color3.new(0, 0, 0)
fade.BackgroundTransparency = 1
fade.BorderSizePixel = 0
fade.Visible = false
fade.ZIndex = 10
fade.Parent = gui

-- I Roblox ar BackgroundTransparency 0 helt svart och 1 helt osynlig.
-- Darfor heter dessa vad de gor istallet for att ta en siffra.
local function fadeToBlack(duration: number)
	fade.Visible = true
	TweenService:Create(fade, TweenInfo.new(duration, Enum.EasingStyle.Sine), { BackgroundTransparency = 0 }):Play()
end

local function fadeToClear(duration: number)
	fade.Visible = true
	TweenService:Create(fade, TweenInfo.new(duration, Enum.EasingStyle.Sine), { BackgroundTransparency = 1 }):Play()
end

local function showResult(text: string, color: Color3, duration: number)
	resultLabel.Text = text
	resultLabel.TextColor3 = color
	resultLabel.Visible = true

	task.delay(duration, function()
		if resultLabel.Text == text then
			resultLabel.Visible = false
		end
	end)
end

-- ---------------------------------------------------------------------------
-- Input
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- Aterresan till Playerroom (D2, 2026-09-06)
-- ---------------------------------------------------------------------------
-- Servern skickar "Return" nar extraktet ar settlat. Vi svarar (ReturnAck) forst nar
-- cutscenen tonat till svart -- da satts en ruta har OCH en kopia som teleport-GUI
-- (SetTeleportGui finns bara pa klienten; Playerroom:s ReplicatedFirst.PodArrivalCover
-- plockar upp den och slapper den nar karaktaren star i stationen). Kor ingen cutscene
-- svarar vi direkt. "ReturnAbort" (Studio, fel) slapper rutan; annars fail-open.

local RETURN_COVER_NAME = "_ExtractReturnCover"
local RETURN_FAILOPEN = 45

local returnArmed = false    -- "Return" mottagen, vantar pa svartningen
local returnPending = false  -- rutan uppe, hoppet begart

local function buildReturnCover(): ScreenGui
	local cover = Instance.new("ScreenGui")
	cover.Name = RETURN_COVER_NAME
	cover.IgnoreGuiInset = true
	cover.DisplayOrder = 100
	cover.ResetOnSpawn = false
	cover:SetAttribute("Kind", "extract") -- Playerroom:s PodArrivalCover valjer gren pa detta
	local black = Instance.new("Frame")
	black.Name = "Black"
	black.Size = UDim2.fromScale(1, 1)
	black.BackgroundColor3 = Color3.new(0, 0, 0)
	black.BorderSizePixel = 0
	black.Parent = cover
	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.BackgroundTransparency = 1
	title.Size = UDim2.new(1, 0, 0, 44)
	title.Position = UDim2.new(0.5, 0, 0.5, -14)
	title.AnchorPoint = Vector2.new(0.5, 0.5)
	title.Font = Enum.Font.GothamBold
	title.TextSize = 34
	title.TextColor3 = GOOD
	title.Text = "EXTRACTION COMPLETE"
	title.Parent = cover
	local sub = Instance.new("TextLabel")
	sub.Name = "Sub"
	sub.BackgroundTransparency = 1
	sub.Size = UDim2.new(1, 0, 0, 28)
	sub.Position = UDim2.new(0.5, 0, 0.5, 26)
	sub.AnchorPoint = Vector2.new(0.5, 0.5)
	sub.Font = Enum.Font.Gotham
	sub.TextSize = 18
	sub.TextColor3 = Color3.fromRGB(180, 180, 180)
	sub.Text = "RETURNING TO STATION"
	sub.Parent = cover
	return cover
end

local function clearReturn(reason: string?)
	returnArmed = false
	if not returnPending then
		return
	end
	returnPending = false
	local cover = playerGui:FindFirstChild(RETURN_COVER_NAME)
	if cover and LoadingScreen and cover:GetAttribute("LoadingScreen") == true then
		LoadingScreen.release(cover, 0.6)
	elseif cover then
		cover.Name = RETURN_COVER_NAME .. "_fading"
		for _, d in ipairs(cover:GetDescendants()) do
			if d:IsA("Frame") then
				TweenService:Create(d, TweenInfo.new(0.6), { BackgroundTransparency = 1 }):Play()
			elseif d:IsA("TextLabel") then
				TweenService:Create(d, TweenInfo.new(0.6), { TextTransparency = 1 }):Play()
			end
		end
		task.delay(0.7, function()
			cover:Destroy()
		end)
	end
	pcall(function()
		TeleportService:SetTeleportGui(nil)
	end)
	fadeToClear(0.6)
	if reason then
		print("[Extraction] aterresan avbruten: " .. reason)
	end
end

-- Kallas nar bilden ar svart (cutscenens slut) eller direkt om ingen cutscene kor.
local function commitReturn()
	if not returnArmed then
		return
	end
	returnArmed = false
	returnPending = true
	local old = playerGui:FindFirstChild(RETURN_COVER_NAME)
	if old then
		old:Destroy()
	end
	local cover: ScreenGui
	if LoadingScreen then
		cover = LoadingScreen.show({ name = RETURN_COVER_NAME, kind = "extract", title = "EXTRACTION COMPLETE",
			titleColor = GOOD, status = "RETURNING TO STATION", progress = 0.1 })
	else
		cover = buildReturnCover()
		cover.Parent = playerGui
	end
	pcall(function()
		-- Stilla kopia: inga skript kor under overforingen.
		TeleportService:SetTeleportGui(if LoadingScreen then LoadingScreen.snapshot(cover, "CONNECTING TO STATION", 0.25) else cover:Clone())
	end)
	if returnAck then
		returnAck:FireServer()
	end
	print("[Extraction] aterresa: ruta uppe, kvitto skickat")
	-- Rorelse i rutan medan servern hittar en Playerroom-server (kan ta sekunder): en
	-- stilla ruta lases som hangd. Punkterna gar tills hoppet tar oss eller rutan slapps.
	task.spawn(function()
		local n = 0
		while not LoadingScreen and returnPending and cover.Parent do
			n = (n % 3) + 1
			local sub = cover:FindFirstChild("Sub")
			if sub and sub:IsA("TextLabel") then
				sub.Text = "RETURNING TO STATION" .. string.rep(".", n)
			end
			task.wait(0.5)
		end
	end)
	task.delay(RETURN_FAILOPEN, function()
		if returnPending then
			clearReturn(("fail-open efter %d s"):format(RETURN_FAILOPEN))
		end
	end)
end

local canStart = false
local bound = false

local function onAction(_, inputState: Enum.UserInputState)
	if inputState ~= Enum.UserInputState.Begin then
		return Enum.ContextActionResult.Pass
	end

	if canStart then
		startRequest:FireServer()
	end

	return Enum.ContextActionResult.Sink
end

local function setBound(shouldBind: boolean)
	if shouldBind == bound then
		return
	end
	bound = shouldBind

	if shouldBind then
		ContextActionService:BindAction(ACTION_NAME, onAction, true, INTERACT_KEY, GAMEPAD_KEY)
		ContextActionService:SetTitle(ACTION_NAME, "EXTRACT")
	else
		ContextActionService:UnbindAction(ACTION_NAME)
	end
end

-- ---------------------------------------------------------------------------
-- Lampor. Blinkas lokalt, sa det kostar noll natverk och alla ser samma sak
-- eftersom takten rakas ut ur serverklockan.
-- ---------------------------------------------------------------------------

local lightCache = {}

local function lightsFor(model: Instance)
	local cached = lightCache[model]
	if cached then
		return cached
	end

	local beacons, thrusters = ExtractionShared.getLights(model)
	local entry = { beacons = beacons, thrusters = thrusters, beaconOn = nil, thrusterOn = nil }
	lightCache[model] = entry
	return entry
end

local function applyLights(parts, on: boolean, onColor: Color3, offColor: Color3)
	for _, part in parts do
		if part.Parent then
			part.Color = if on then onColor else offColor

			local light = part:FindFirstChildWhichIsA("Light", true)
			if light then
				light.Enabled = on
			end
		end
	end
end

-- Raketlagorna. Fast geometri, bara genomskinlighet och partiklar varieras,
-- sa det finns ingen skalningsmatematik som kan spara ur.
local flameCache = {}

local function flamesFor(model: Instance)
	local cached = flameCache[model]
	if cached then
		return cached
	end

	local entry = { parts = ExtractionShared.getFlames(model), level = nil }
	flameCache[model] = entry
	return entry
end

local function applyFlames(model: Instance, phase: string, remaining: number, config)
	local entry = flamesFor(model)
	if #entry.parts == 0 then
		return
	end

	-- 0 slackt, 1 full skjutkraft, 0.3 svavning.
	local level = 0
	if phase == ExtractionShared.PHASE_DEPARTED then
		local elapsed = config.ReopenDelay - remaining
		local liftEnd = config.ShipHoldTime + config.ShipLiftTime
		local descendStart = config.ReopenDelay - config.ShipDescendTime

		if elapsed >= config.ShipHoldTime and elapsed < liftEnd then
			level = 1
		elseif elapsed >= descendStart then
			level = 0.7
		elseif elapsed >= liftEnd then
			level = 0.3
		end
	end

	if level == entry.level then
		return
	end
	entry.level = level

	for _, part in entry.parts do
		if part.Parent then
			part.Transparency = if level > 0 then 1 - level * 0.85 else 1

			for _, child in part:GetDescendants() do
				if child:IsA("ParticleEmitter") then
					child.Enabled = level > 0
					child.Rate = 40 + level * 160
				elseif child:IsA("Light") then
					child.Enabled = level > 0
					child.Brightness = 4 + level * 10
				end
			end
		end
	end
end

local function updateLights(model: Instance, phase: string, remaining: number)
	local entry = lightsFor(model)
	local clock = workspace:GetServerTimeNow()

	local beaconOn = false
	if phase == ExtractionShared.PHASE_BOOTING then
		beaconOn = (math.floor(clock * 4) % 2) == 0
	elseif phase == ExtractionShared.PHASE_EXTRACTING then
		local rate = if remaining <= 10 then 6 else 3
		beaconOn = (math.floor(clock * rate) % 2) == 0
	elseif phase == ExtractionShared.PHASE_SEALING then
		beaconOn = (math.floor(clock * 12) % 2) == 0
	elseif phase == ExtractionShared.PHASE_DEPARTED then
		beaconOn = (math.floor(clock * 1.5) % 2) == 0
	end

	if beaconOn ~= entry.beaconOn then
		entry.beaconOn = beaconOn
		applyLights(entry.beacons, beaconOn, BEACON_ON, BEACON_OFF)
	end

	local thrusterOn = phase == ExtractionShared.PHASE_DEPARTED
	if thrusterOn ~= entry.thrusterOn then
		entry.thrusterOn = thrusterOn
		applyLights(entry.thrusters, thrusterOn, THRUSTER_ON, THRUSTER_OFF)
	end
end

-- ---------------------------------------------------------------------------
-- Skarmarna
-- ---------------------------------------------------------------------------

local screenCache = {}

local function labelsFor(screen: Instance)
	local cached = screenCache[screen]
	if cached then
		return cached
	end

	local entry = {
		state = screen:FindFirstChild("State", true),
		timer = screen:FindFirstChild("Timer", true),
		riders = screen:FindFirstChild("Riders", true),
	}

	screenCache[screen] = entry
	return entry
end

local function formatClock(seconds: number): string
	seconds = math.max(0, math.ceil(seconds))
	return string.format("%d:%02d", seconds // 60, seconds % 60)
end

local function readPhase(model: Instance)
	local phase = model:GetAttribute(ExtractionShared.ATTR_PHASE) or ExtractionShared.PHASE_IDLE
	local endsAt = model:GetAttribute(ExtractionShared.ATTR_ENDS_AT) or 0
	local remaining = math.max(0, endsAt - workspace:GetServerTimeNow())
	return phase, remaining
end

-- Skarmtexten foljer vad som faktiskt hander, inte tekniska fasnamn:
-- man kommer in till en punkt som ar REDO, den auktoriserar medan operatoren
-- knappar, och sedan gor den sig klar for start.
local function describePhase(phase: string, remaining: number)
	if phase == ExtractionShared.PHASE_BOOTING then
		return "AUTHORIZING", formatClock(remaining), IDLE
	elseif phase == ExtractionShared.PHASE_EXTRACTING then
		return "PREPARING FOR TAKEOFF", formatClock(remaining), ACCENT
	elseif phase == ExtractionShared.PHASE_SEALING then
		return "LAUNCHING", formatClock(remaining), BAD
	elseif phase == ExtractionShared.PHASE_DEPARTED then
		return "LAUNCHED", formatClock(remaining), GREY
	end
	return "READY FOR EXTRACTION", "--:--", IDLE
end

local function paintPoint(model: Instance, cameraPosition: Vector3)
	local zone = ExtractionShared.getZone(model)
	if not zone then
		return
	end

	local distance = (zone.Position - cameraPosition).Magnitude
	if distance > LIGHT_RANGE then
		return
	end

	local phase, remaining = readPhase(model)
	updateLights(model, phase, remaining)
	applyFlames(model, phase, remaining, ExtractionShared.getConfig(model))

	if distance > SCREEN_RANGE then
		return
	end

	local riders = model:GetAttribute(ExtractionShared.ATTR_RIDERS) or 0
	local headline, clock, tint = describePhase(phase, remaining)

	for _, screen in model:GetDescendants() do
		if screen:IsA("SurfaceGui") and screen.Name == "Screen" then
			local labels = labelsFor(screen)
			if labels.state then
				labels.state.Text = headline
				labels.state.TextColor3 = tint
			end
			if labels.timer then
				labels.timer.Text = clock
				labels.timer.TextColor3 = tint
			end
			if labels.riders then
				labels.riders.Text = tostring(riders) .. " ABOARD"
			end
		end
	end
end

-- ---------------------------------------------------------------------------
-- Cutscene
-- ---------------------------------------------------------------------------

local cutsceneRunning = false
-- Hur hogt kameran foljer skeppet.  30 studs (det gamla vardet) racker inte
-- pa nagot satt nar lyftet ar 900 -- raketen hann ur bild direkt.
local AIM_CAP = 240

-- Hela sekvensen ar nu vantan(11) + lyft(3.5) + svartning(1.2) = ~16 s.
-- Pa 14 slog natet till mitt i lyftet och slackte kameran precis nar raketen
-- gick.
local CUTSCENE_TIMEOUT = 22

-- Klonen ar lokal. Klientskapade objekt replikerar inte, sa ingen annan ser
-- den, men den simuleras av fysiken vilket riggen behover.
local function makeClone(character: Model, atCFrame: CFrame): Model?
	-- Spelarens karaktar har Archivable = false, och da returnerar Clone() NIL
	-- utan att kasta nagot fel.  Det ar darfor besattningen aldrig syntes ga
	-- over gangbryggan: kloningen misslyckades tyst varje gang, cutscenen korde
	-- vidare med kameran men utan gubbe.
	local wasArchivable = character.Archivable
	character.Archivable = true
	local ok, clone = pcall(function()
		return character:Clone()
	end)
	character.Archivable = wasArchivable

	if not ok or not clone then
		warn("[Extraction] kunde inte klona karaktaren till cutscenen")
		return nil
	end

	for _, item in clone:GetDescendants() do
		if item:IsA("BaseScript") then
			item:Destroy()
		end
	end

	for _, part in clone:GetDescendants() do
		if part:IsA("BasePart") then
			part.CanCollide = false
			part.CanQuery = false
			part.CanTouch = false
			part.Anchored = false
		end
	end

	local root = clone:FindFirstChild("HumanoidRootPart")
	if not root or not root:IsA("BasePart") then
		clone:Destroy()
		return nil
	end
	root.Anchored = true

	local humanoid = clone:FindFirstChildOfClass("Humanoid")
	if humanoid then
		pcall(function()
			humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
			humanoid.EvaluateStateMachine = false
		end)
	end

	clone:PivotTo(atCFrame)
	clone.Parent = workspace

	if humanoid then
		pcall(function()
			local animator = humanoid:FindFirstChildOfClass("Animator")
			if not animator then
				animator = Instance.new("Animator")
				animator.Parent = humanoid
			end

			local animation = Instance.new("Animation")
			animation.AnimationId = WALK_ANIMATION_ID

			local track = animator:LoadAnimation(animation)
			track.Looped = true
			track:Play()
		end)
	end

	return clone
end

-- All geometri rakas ut EN gang och cachas som rena tal. Cutscenen laser
-- darefter aldrig av skeppet igen, sa den fungerar aven om bunkern har
-- strommats ut nar spelaren redan star i lobbyn.
local function buildShot(model: Instance, ship: Model, config)
	local pivot = ship:GetPivot()
	local _, size = ship:GetBoundingBox()
	local baseY = pivot.Position.Y - size.Y * 0.5

	-- Markorer vinner alltid. Saknas de rakas rimliga varden ut istallet, sa
	-- cutscenen fungerar aven pa en modell du byggt sjalv.
	local boardStart = ExtractionShared.getMarker(model, ExtractionShared.MARKER_BOARD_START)
	local boardEnd = ExtractionShared.getMarker(model, ExtractionShared.MARKER_BOARD_END)
	local camBoard = ExtractionShared.getMarker(model, ExtractionShared.MARKER_CAM_BOARD)
	local camLift = ExtractionShared.getMarker(model, ExtractionShared.MARKER_CAM_LIFT)

	local forward = Vector3.new(pivot.LookVector.X, 0, pivot.LookVector.Z)
	if forward.Magnitude < 0.01 then
		forward = Vector3.new(0, 0, -1)
	end
	forward = forward.Unit
	local right = forward:Cross(Vector3.new(0, 1, 0))
	local deck = Vector3.new(pivot.Position.X, baseY + 3, pivot.Position.Z)

	local walkStart = if boardStart then boardStart.Position else deck - forward * 18
	local walkEnd = if boardEnd then boardEnd.Position else deck - forward * 5

	local path = walkEnd - walkStart
	local walkDirection = if path.Magnitude > 0.5 then path.Unit else forward
	local middle = walkStart:Lerp(walkEnd, 0.5)

	local boardFrom = if camBoard then camBoard.Position else middle + right * 20 + Vector3.new(0, 4, 0)
	local liftFrom = if camLift then camLift.Position else deck + right * 32 + Vector3.new(0, 3, 0)

	return {
		walkDirection = walkDirection,
		walkStart = walkStart,
		walkEnd = walkEnd,

		-- Bild 1. Fast kamera pa gangbryggan med en langsam inzoomning.
		camBoardFrom = boardFrom,
		camBoardTo = boardFrom:Lerp(middle, 0.14),
		camBoardLook = middle + Vector3.new(0, 1.5, 0),

		-- Bild 2. Langre ut, laser sikte sa vi aldrig stirrar rakt upp.
		camLiftFrom = liftFrom,
		camLiftTo = liftFrom + (liftFrom - deck).Unit * 95 + Vector3.new(0, 26, 0),
		aimCap = baseY + AIM_CAP,

		shipX = pivot.Position.X,
		shipZ = pivot.Position.Z,
		shipY = pivot.Position.Y,
		shipPivotAim = Vector3.new(pivot.Position.X,
			math.min(pivot.Position.Y, baseY + AIM_CAP), pivot.Position.Z),
		liftHeight = config.ShipLiftHeight,
		liftTime = config.ShipLiftTime,
	}
end

local function playCutscene(model: Instance, liftIn: number?)
	if cutsceneRunning then
		return
	end

	local character = player.Character
	local camera = workspace.CurrentCamera
	local ship = ExtractionShared.getShip(model)

	if not PLAY_CUTSCENE or not camera or not ship then
		showResult("EXTRACTION SUCCESSFUL", GOOD, 4)
		return
	end

	cutsceneRunning = true

	local config = ExtractionShared.getConfig(model)
	local savedType = camera.CameraType
	local savedSubject = camera.CameraSubject

	local clone: Model? = nil
	local connection: RBXScriptConnection? = nil
	local finished = false

	local function finish()
		if finished then
			return
		end
		finished = true
		-- 09-06 D2: alla slut gar har (normalt, timeout, misslyckad shot) -- ar en
		-- aterresa begard satts rutan nu, sa hoppet gar bakom svart.
		commitReturn()

		if connection then
			connection:Disconnect()
			connection = nil
		end
		if clone then
			pcall(function()
				clone:Destroy()
			end)
			clone = nil
		end

		pcall(function()
			camera.CameraType = savedType
			camera.CameraSubject = savedSubject
		end)

		cutsceneRunning = false
	end

	-- Sakerhetsnat. Hander nagot ovantat aterstalls kameran och svartningen
	-- anda, sa en svart ruta aldrig kan bli permanent.
	task.delay(CUTSCENE_TIMEOUT, function()
		if finished then
			return
		end
		finish()
		if not returnPending then
			fadeToClear(0.5)
		end
	end)

	task.spawn(function()
		local ok, shot = pcall(buildShot, model, ship, config)
		if not ok or not shot then
			finish()
			showResult("EXTRACTION SUCCESSFUL", GOOD, 3)
			return
		end

		-- Nar slapper skeppet, raknat harifran?  Servern skickar det, for bara
		-- den vet hur langt in i cykeln vi ar.  ShipHoldTime stammer bara om
		-- cutscenen startar vid depart, och den startar numera vid nedrakningens
		-- slut -- en hel SealTime tidigare.
		local liftAt = math.max(0.6, liftIn or config.ShipHoldTime)
		local liftShot = math.max(1.2, config.ShipLiftTime * 0.7)
		-- Gangen ar knappt 18 studs.  Stracks promenaden ut over hela vantetiden
		-- krypgar han; han gar klart och star sedan still tills raketen slapper.
		local walkTime = math.clamp(liftAt * 0.45, 1.2, 4.0)

		-- Hart klipp rakt in, ingen svartning i borjan.
		camera.CameraType = Enum.CameraType.Scriptable
		camera.CFrame = CFrame.lookAt(shot.camBoardFrom, shot.camBoardLook)

		if character then
			clone = makeClone(character, CFrame.lookAt(shot.walkStart, shot.walkStart + shot.walkDirection))
			if not clone then
				warn("[Extraction] kunde inte klona karaktaren till cutscenen")
			end
		end

		local startClock = os.clock()

		connection = RunService.RenderStepped:Connect(function()
			local elapsed = os.clock() - startClock

			if elapsed <= liftAt then
				local alpha = math.clamp(elapsed / walkTime, 0, 1)
				local position = shot.walkStart:Lerp(shot.walkEnd, alpha)

				if clone and clone.Parent then
					clone:PivotTo(CFrame.lookAt(position, position + shot.walkDirection))
				end

				camera.CFrame = CFrame.lookAt(shot.camBoardFrom:Lerp(shot.camBoardTo, alpha), shot.camBoardLook)
			else
				local alpha = math.clamp((elapsed - liftAt) / shot.liftTime, 0, 1)

				-- Las av skeppets VERKLIGA pivot.  Tidigare gissade den har raden
				-- hojden med en cosinuskurva medan servern tweenar med Quart/In --
				-- tva olika kurvor, sa kameran siktade dar raketen inte var och
				-- raketen gled ur bild.  Ingen gissning behovs: skeppet finns.
				local aim = shot.shipPivotAim
				if ship.Parent then
					local pos = ship:GetPivot().Position
					aim = Vector3.new(pos.X, math.min(pos.Y, shot.aimCap), pos.Z)
				end

				camera.CFrame = CFrame.lookAt(shot.camLiftFrom:Lerp(shot.camLiftTo, alpha), aim)
			end
		end)

		task.wait(walkTime)

		if clone then
			clone:Destroy()
			clone = nil
		end

		task.wait(math.max(0, liftAt - walkTime))

		showResult("EXTRACTION SUCCESSFUL", GOOD, liftShot + 0.4)
		task.wait(liftShot)

		fadeToBlack(0.5)
		task.wait(0.65)

		finish()
		-- 09-06 D2: svartningen slapps INTE om hoppet till Playerroom ar begart.
		if not returnPending then
			fadeToClear(0.6)
		end
	end)
end

-- ---------------------------------------------------------------------------
-- Serverbesked
-- ---------------------------------------------------------------------------

stateEvent.OnClientEvent:Connect(function(kind: string, payload)
	if kind == "Launching" then
		-- Nedrakningen ar slut. Klipp till uppskjutningen HAR, inte fyra sekunder
		-- senare nar dorrarna hunnit ga igen -- spelaren ska se raketen ga i det
		-- ogonblick klockan tar slut.
		promptFrame.Visible = false
		barBack.Visible = false
		setBound(false)
		canStart = false
		if payload and payload.point then
			playCutscene(payload.point, payload.liftIn)
		end

	elseif kind == "Success" then
		promptFrame.Visible = false
		barBack.Visible = false
		setBound(false)
		canStart = false

		-- Cutscenen kan redan ha startat pa "Launching"; playCutscene vagrar
		-- starta om sig sjalv, sa det har ar bara reservvagen.
		if payload and payload.point then
			playCutscene(payload.point, payload.liftIn)
		else
			showResult("EXTRACTION SUCCESSFUL", GOOD, 4)
		end

	elseif kind == "Teleport" then
		-- Servern har flyttat karaktaren och ber oss gora samma sak lokalt.
		-- Utan detta ligger klientens egen fysik kvar pa den gamla platsen och
		-- drar tillbaka spelaren nagra sekunder senare.
		local character = player.Character
		if character and payload and typeof(payload.cframe) == "CFrame" then
			character:PivotTo(payload.cframe)

			local root = character:FindFirstChild("HumanoidRootPart")
			if root and root:IsA("BasePart") then
				root.AssemblyLinearVelocity = Vector3.zero
				root.AssemblyAngularVelocity = Vector3.zero
			end
		end

	elseif kind == "Return" then
		-- 09-06 D2: servern hoppar till Playerroom sa fort vi kvitterar. Kor cutscenen
		-- vantar vi pa dess svartning (finish -> commitReturn); annars direkt.
		returnArmed = true
		if not cutsceneRunning then
			commitReturn()
		end

	elseif kind == "ReturnAbort" then
		clearReturn(payload and tostring(payload.reason) or "servern avbrot")

	elseif kind == "Denied" then
		if payload and payload.reason == "Busy" then
			showResult("SHIP ALREADY LAUNCHING", BAD, 1.5)
		elseif payload and payload.reason == "Disabled" then
			showResult("OFFLINE", BAD, 1.5)
		elseif payload and payload.reason == "TooFarFromComputer" then
			showResult("USE THE CONSOLE", BAD, 1.5)
		elseif payload and payload.reason == "BootAborted" then
			showResult("SEQUENCE ABORTED", BAD, 2)
		end
	end
end)

-- ---------------------------------------------------------------------------
-- Loop
-- ---------------------------------------------------------------------------

local blackFor = 0

task.spawn(function()
	while true do
		task.wait(0.1)

		local camera = workspace.CurrentCamera
		local cameraPosition = camera and camera.CFrame.Position or Vector3.zero

		for _, model in CollectionService:GetTagged(ExtractionShared.TAG) do
			if model:IsDescendantOf(workspace) then
				paintPoint(model, cameraPosition)
			end
		end

		-- Skyddsnat. Ligger svartningen kvar utan att en cutscene kor, ta bort
		-- den. En permanent svart ruta ska vara omojlig.
		if not cutsceneRunning and fade.BackgroundTransparency < 0.9 then
			blackFor += 0.1
			if blackFor > 2.5 then
				fade.BackgroundTransparency = 1
				blackFor = 0
			end
		else
			blackFor = 0
		end

		if cutsceneRunning then
			promptFrame.Visible = false
			barBack.Visible = false
			setBound(false)
			continue
		end

		local root = ExtractionShared.getRoot(player)
		local inside = root and ExtractionShared.findContaining(root.Position) or nil

		if not inside then
			canStart = false
			setBound(false)
			promptFrame.Visible = false
			barBack.Visible = false
			continue
		end

		local config = ExtractionShared.getConfig(inside)
		local phase, remaining = readPhase(inside)
		local atComputer = ExtractionShared.isAtComputer(root.Position, inside, config)

		canStart = phase == ExtractionShared.PHASE_IDLE and config.Enabled and atComputer

		if phase == ExtractionShared.PHASE_IDLE then
			if atComputer then
				promptTitle.Text = string.upper(config.DisplayName)
				promptTitle.TextColor3 = ACCENT
				promptHint.Text = "[" .. INTERACT_KEY.Name .. "]  Start extraction"
			else
				promptTitle.Text = string.upper(config.DisplayName)
				promptTitle.TextColor3 = GREY
				promptHint.Text = "Use the console in the centre"
			end
		elseif phase == ExtractionShared.PHASE_BOOTING then
			promptTitle.Text = "AUTHORIZING"
			promptTitle.TextColor3 = IDLE
			promptHint.Text = "Stay at the console"
		elseif phase == ExtractionShared.PHASE_EXTRACTING then
			promptTitle.Text = "PREPARING FOR TAKEOFF"
			promptTitle.TextColor3 = ACCENT
			promptHint.Text = "Be inside when the doors close"
		elseif phase == ExtractionShared.PHASE_SEALING then
			promptTitle.Text = "LAUNCHING"
			promptTitle.TextColor3 = BAD
			promptHint.Text = "Last call"
		else
			promptTitle.Text = "DEPARTED"
			promptTitle.TextColor3 = GREY
			promptHint.Text = "Doors reopen shortly"
		end

		promptFrame.Visible = true
		setBound(canStart)

		if SHOW_HUD_BAR and phase == ExtractionShared.PHASE_EXTRACTING then
			barBack.Visible = true
			local progress = 1 - (remaining / math.max(config.ExtractionTime, 1))
			barFill.Size = UDim2.new(math.clamp(progress, 0, 1), 0, 1, 0)
		else
			barBack.Visible = false
		end
	end
end)
