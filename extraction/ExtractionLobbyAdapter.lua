--!nonstrict
-- ExtractionLobbyAdapter
-- ModuleScript. Place in ServerScriptService. Name it "ExtractionLobbyAdapter".
--
-- Lobby i SAMMA plats, bara langre bort. Karaktaren flyttas med PivotTo och
-- respawnas medvetet INTE, eftersom respawn hade tagit loot som spelaren
-- precis extraherade med.
--
-- Varfor det ser ut som det gor.
-- Klienten ager sin egen karaktars fysik. Satter bara servern positionen kan
-- klientens egen simulering ligga kvar pa den gamla platsen och vinna nagra
-- sekunder senare. Darfor flyttar bade servern OCH klienten karaktaren, och
-- servern kontrollerar sedan i nagra sekunder att den stannade dar.
--
-- Servern ar fortfarande den som avgor ATT extraction lyckades. Klientens
-- flytt ar bara en uppmaning till dess egen fysik att folja med.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

-- ===========================================================================
-- KONFIG. Andra bara har.
-- ===========================================================================

-- Satt 1, rekommenderat. Lagg en Part i Workspace med detta namn. Da flyttar
-- du lobbyplatsen genom att dra parten i Studio. Partens rotation anvands
-- ocksa, sa spelaren tittar at det hall parten pekar.
local MARKER_NAME = "LobbySpawn"

-- Satt 2, reserv. Anvands bara om ingen part med namnet ovan hittas.
local LOBBY_POSITION = Vector3.new(0, 500, 0)

local ARRIVAL_HEIGHT = 5   -- hur hogt over markoren spelaren landar
local ARRIVAL_SPREAD = 6   -- slumpad spridning sa flera inte hamnar i varandra
local STREAM_TIMEOUT = 10  -- max vantan pa att destinationen strommas in

local VERIFY_SECONDS = 6   -- hur lange servern kontrollerar att flytten holl
local VERIFY_SAMPLE = 0.15
local DRIFT_LIMIT = 40     -- hur langt spelaren far glida innan vi flyttar igen
local MAX_CORRECTIONS = 6  -- fler an sa och nagot annat slass emot oss

-- Servern tog tidigare over natverksagarskapet under flytten. Det visade sig
-- gora saken varre, eftersom klientens simulering frystes vid den gamla
-- positionen och atertog den nar agarskapet lamnades tillbaka. Satt till true
-- bara om du vill testa den vagen igen.
local TAKE_OWNERSHIP = false

-- MovementSanity (ServerScriptService.Raid.MovementSanity) snappar tillbaka varje
-- hopp over 200 studs om inte spelaren har attributet MoveGrace satt. Lobbyn
-- ligger ~2900 studs bort, sa UTAN detta drar anti-fusket tillbaka spelaren till
-- skeppet, adaptern flyttar igen, och de bataljerar tills MAX_CORRECTIONS tar
-- slut -- spelaren hamnar dar hen startade. Gracen maste tacka HELA verify-loopen.
local GRACE_MARGIN = 4

-- ===========================================================================

local Adapter = {}

local cachedMarker: BasePart? = nil

local function resolveMarker(): BasePart?
	if cachedMarker and cachedMarker:IsDescendantOf(Workspace) then
		return cachedMarker
	end

	cachedMarker = nil

	local found = Workspace:FindFirstChild(MARKER_NAME, true)
	if found then
		if found:IsA("BasePart") then
			cachedMarker = found
		elseif found:IsA("Model") and found.PrimaryPart then
			cachedMarker = found.PrimaryPart
		end
	end

	return cachedMarker
end

local function resolveTarget(): CFrame
	local marker = resolveMarker()

	local basePosition, rotation
	if marker then
		basePosition = marker.Position
		rotation = marker.CFrame - marker.Position
	else
		basePosition = LOBBY_POSITION
		rotation = CFrame.identity
	end

	local spread = Vector3.zero
	if ARRIVAL_SPREAD > 0 then
		local angle = math.random() * math.pi * 2
		local distance = math.random() * ARRIVAL_SPREAD
		spread = Vector3.new(math.cos(angle) * distance, 0, math.sin(angle) * distance)
	end

	return CFrame.new(basePosition + spread + Vector3.new(0, ARRIVAL_HEIGHT, 0)) * rotation
end

-- Samma remote som resten av systemet anvander, sa inga nya objekt behovs.
local function getStateRemote(): RemoteEvent?
	local remotes = ReplicatedStorage:FindFirstChild("ExtractionRemotes")
	if not remotes then
		return nil
	end
	local remote = remotes:FindFirstChild("State")
	if remote and remote:IsA("RemoteEvent") then
		return remote
	end
	return nil
end

-- Talar om for MovementSanity att detta hopp ar legitimt.
local function grantGrace(player: Player, seconds: number)
	local current = player:GetAttribute("MoveGrace")
	local until_ = os.clock() + seconds
	if type(current) == "number" and current > until_ then
		return
	end
	player:SetAttribute("MoveGrace", until_)
end

local function placeCharacter(player: Player, character: Model, root: BasePart, target: CFrame)
	grantGrace(player, VERIFY_SECONDS + GRACE_MARGIN)

	local remote = getStateRemote()
	if remote then
		remote:FireClient(player, "Teleport", { cframe = target })
	end

	character:PivotTo(target)
	root.AssemblyLinearVelocity = Vector3.zero
	root.AssemblyAngularVelocity = Vector3.zero
end

function Adapter.sendToLobby(player: Player, context): boolean
	local target = resolveTarget()

	-- Bara meningsfullt nar streaming faktiskt ar pa.
	if Workspace.StreamingEnabled then
		local ok = pcall(function()
			player:RequestStreamAroundAsync(target.Position, STREAM_TIMEOUT)
		end)
		if not ok then
			warn("[Extraction] RequestStreamAroundAsync misslyckades, flyttar anda.")
		end
	end

	local character = player.Character
	if not character or not character.Parent then
		return false
	end

	local root = character:FindFirstChild("HumanoidRootPart")
	if not root or not root:IsA("BasePart") then
		return false
	end

	if TAKE_OWNERSHIP then
		pcall(function()
			root:SetNetworkOwner(nil)
		end)
	end

	placeCharacter(player, character, root, target)

	-- Kontrollera att flytten holl. Studsar den tillbaka, flytta igen och
	-- sag till klienten en gang till.
	local deadline = os.clock() + VERIFY_SECONDS
	local corrections = 0

	while os.clock() < deadline do
		task.wait(VERIFY_SAMPLE)

		if not root.Parent or not character.Parent or not player.Parent then
			return true
		end

		-- Halls levande hela verify-fonstret, annars hinner MovementSanity
		-- tolka en sen fysik-korrigering som ett teleport-fusk.
		grantGrace(player, GRACE_MARGIN)

		if (root.Position - target.Position).Magnitude > DRIFT_LIMIT then
			corrections += 1
			placeCharacter(player, character, root, target)

			if corrections >= MAX_CORRECTIONS then
				warn(string.format(
					"[Extraction] %s drog tillbaka till matchen %d ganger. Nagot annat i spelet flyttar karaktaren aktivt.",
					player.Name,
					corrections
					))
				break
			end
		end
	end

	if TAKE_OWNERSHIP then
		pcall(function()
			if root.Parent and player.Parent then
				root:SetNetworkOwner(player)
			end
		end)
	end

	return true
end

return Adapter
