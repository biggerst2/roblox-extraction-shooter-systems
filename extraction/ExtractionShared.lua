--!strict
-- ExtractionShared
-- ModuleScript. Place in ReplicatedStorage. Name it "ExtractionShared".
--
-- Delad konfiguration, zonmatematik och uppslag av delarna i modellen.
-- Anvands av bade servern (auktoritativ) och klienten (endast UI och effekter).

local CollectionService = game:GetService("CollectionService")

local ExtractionShared = {}

ExtractionShared.TAG = "ExtractionPoint"
ExtractionShared.REMOTES_FOLDER = "ExtractionRemotes"

-- Faserna i cykeln. Servern skriver dessa som Attribute pa modellen och
-- klienten laser dem. Attributes replikerar automatiskt, sa skarmar, lampor
-- och skepp behover ingen egen RemoteEvent.
ExtractionShared.PHASE_IDLE = "Idle"
ExtractionShared.PHASE_BOOTING = "Booting"
ExtractionShared.PHASE_EXTRACTING = "Extracting"
ExtractionShared.PHASE_SEALING = "Sealing"
ExtractionShared.PHASE_DEPARTED = "Departed"

ExtractionShared.ATTR_PHASE = "State"
ExtractionShared.ATTR_ENDS_AT = "PhaseEndsAt"
ExtractionShared.ATTR_RIDERS = "RiderCount"

-- Namn pa delarna systemet letar efter inuti modellen
ExtractionShared.ZONE_NAME = "Zone"
ExtractionShared.COMPUTER_NAME = "Computer"
ExtractionShared.SHIP_NAME = "Ship"

-- Attribut pa enskilda delar
ExtractionShared.ATTR_CLOSE_OFFSET = "CloseOffset" -- dorr, i dorrbredder
ExtractionShared.ATTR_LIGHT = "ExtractionLight" -- "Beacon" eller "Thruster"
ExtractionShared.ATTR_STOW = "ExtractionStow" -- CFrame, lokalt lage nar delen ar infalld
ExtractionShared.ATTR_FLAME = "ExtractionFlame" -- true pa raketlagor

-- Osynliga markorer for cutscenen. Ligger i modellen sa du kan dra dem i
-- Studio istallet for att jag ska rakna ut kameravinklar i kod.
ExtractionShared.MARKER_BOARD_START = "BoardStart"
ExtractionShared.MARKER_BOARD_END = "BoardEnd"
ExtractionShared.MARKER_CAM_BOARD = "CamBoard"
ExtractionShared.MARKER_CAM_LIFT = "CamLift"

ExtractionShared.DEFAULTS = {
	Enabled = true,
	BootTime = 4, -- tiden vid datorn innan nedrakningen borjar
	ExtractionTime = 30, -- nedrakningen
	SealTime = 4, -- dorrarna glider igen
	ReopenDelay = 14, -- skeppet lyfter, svavar och landar
	ComputerRange = 8, -- hur nara datorn man maste sta for att trycka E
	ShipHoldTime = 2, -- skeppet star kvar sa har lange innan det lyfter
	ShipLiftTime = 4,
	ShipDescendTime = 4,
	ShipLiftHeight = 150,
	DisplayName = "EXTRACTION POINT",
}

export type Config = {
	Enabled: boolean,
	BootTime: number,
	ExtractionTime: number,
	SealTime: number,
	ReopenDelay: number,
	ComputerRange: number,
	ShipHoldTime: number,
	ShipLiftTime: number,
	ShipDescendTime: number,
	ShipLiftHeight: number,
	DisplayName: string,
}

function ExtractionShared.getConfig(instance: Instance): Config
	local defaults = ExtractionShared.DEFAULTS

	local function number(name: string, low: number, high: number): number
		local value = tonumber(instance:GetAttribute(name))
		if value == nil then
			value = defaults[name]
		end
		return math.clamp(value, low, high)
	end

	local enabled = instance:GetAttribute("Enabled")
	if enabled == nil then
		enabled = defaults.Enabled
	end

	local displayName = instance:GetAttribute("DisplayName")
	if displayName == nil then
		displayName = defaults.DisplayName
	end

	return {
		Enabled = enabled == true,
		BootTime = number("BootTime", 0.5, 60),
		ExtractionTime = number("ExtractionTime", 1, 900),
		SealTime = number("SealTime", 0.5, 60),
		ReopenDelay = number("ReopenDelay", 1, 300),
		ComputerRange = number("ComputerRange", 2, 200),
		ShipHoldTime = number("ShipHoldTime", 0, 60),
		ShipLiftTime = number("ShipLiftTime", 0.5, 60),
		ShipDescendTime = number("ShipDescendTime", 0.5, 60),
		ShipLiftHeight = number("ShipLiftHeight", 10, 2000),
		DisplayName = tostring(displayName),
	}
end

-- Hur lange skeppet svavar innan det borjar sjunka. Rakas ut sa att lyft,
-- svavning och landning alltid ryms inom ReopenDelay.
function ExtractionShared.getHoverTime(config: Config): number
	return math.max(0, config.ReopenDelay - config.ShipHoldTime - config.ShipLiftTime - config.ShipDescendTime)
end

-- ---------------------------------------------------------------------------
-- Uppslag i modellen
-- ---------------------------------------------------------------------------

function ExtractionShared.getZone(instance: Instance): BasePart?
	if instance:IsA("BasePart") then
		return instance
	end

	if instance:IsA("Model") then
		local zone = instance:FindFirstChild(ExtractionShared.ZONE_NAME, true)
		if zone and zone:IsA("BasePart") then
			return zone
		end
		if instance.PrimaryPart then
			return instance.PrimaryPart
		end
		return instance:FindFirstChildWhichIsA("BasePart", true) :: BasePart?
	end

	return nil
end

function ExtractionShared.getComputer(instance: Instance): BasePart?
	local computer = instance:FindFirstChild(ExtractionShared.COMPUTER_NAME, true)
	if computer and computer:IsA("BasePart") then
		return computer
	end
	return nil
end

function ExtractionShared.getShip(instance: Instance): Model?
	local ship = instance:FindFirstChild(ExtractionShared.SHIP_NAME, true)
	if ship and ship:IsA("Model") then
		return ship
	end
	return nil
end

-- En dorr ar vilken BasePart som helst i modellen som har ett CloseOffset,
-- alltso en Vector3 i DORRBREDDER som pekar dit den ska nar den stanger.
-- Modellen ska alltid sparas med dorrarna i OPPET lage.
function ExtractionShared.getDoors(instance: Instance): { BasePart }
	local doors = {}

	for _, descendant in instance:GetDescendants() do
		if descendant:IsA("BasePart") and typeof(descendant:GetAttribute(ExtractionShared.ATTR_CLOSE_OFFSET)) == "Vector3" then
			table.insert(doors, descendant)
		end
	end

	return doors
end

-- Delar som fars in vid start. Ben som fylls upp, klammor som slapper,
-- gangbryggan som svanger undan. Offseten ar en hel CFrame, sa bade
-- forflyttning och rotation fungerar med samma mekanism.
function ExtractionShared.getStowParts(instance: Instance): { BasePart }
	local parts = {}

	for _, descendant in instance:GetDescendants() do
		if descendant:IsA("BasePart") and typeof(descendant:GetAttribute(ExtractionShared.ATTR_STOW)) == "CFrame" then
			table.insert(parts, descendant)
		end
	end

	return parts
end

function ExtractionShared.getFlames(instance: Instance): { BasePart }
	local parts = {}

	for _, descendant in instance:GetDescendants() do
		if descendant:IsA("BasePart") and descendant:GetAttribute(ExtractionShared.ATTR_FLAME) == true then
			table.insert(parts, descendant)
		end
	end

	return parts
end

function ExtractionShared.getMarker(instance: Instance, name: string): BasePart?
	local marker = instance:FindFirstChild(name, true)
	if marker and marker:IsA("BasePart") then
		return marker
	end
	return nil
end

-- Lampor delas upp i tva roller. Beacon blinkar under nedrakningen, Thruster
-- lyser nar skeppet ar i rorelse.
function ExtractionShared.getLights(instance: Instance): ({ BasePart }, { BasePart })
	local beacons, thrusters = {}, {}

	for _, descendant in instance:GetDescendants() do
		if descendant:IsA("BasePart") then
			local role = descendant:GetAttribute(ExtractionShared.ATTR_LIGHT)
			if role == "Beacon" then
				table.insert(beacons, descendant)
			elseif role == "Thruster" then
				table.insert(thrusters, descendant)
			end
		end
	end

	return beacons, thrusters
end

-- ---------------------------------------------------------------------------
-- Geometri
-- ---------------------------------------------------------------------------

-- Punkt inuti box, raknat i zonpartens egen rymd. Fungerar med valfri rotation.
function ExtractionShared.isInside(position: Vector3, instance: Instance): boolean
	local zone = ExtractionShared.getZone(instance)
	if not zone then
		return false
	end

	local relative = zone.CFrame:PointToObjectSpace(position)
	local half = zone.Size * 0.5

	return math.abs(relative.X) <= half.X
		and math.abs(relative.Y) <= half.Y
		and math.abs(relative.Z) <= half.Z
end

-- Nara nog datorn for att kunna starta. Saknar modellen dator racker det att
-- sta i zonen.
function ExtractionShared.isAtComputer(position: Vector3, instance: Instance, config: Config): boolean
	local computer = ExtractionShared.getComputer(instance)
	if not computer then
		return ExtractionShared.isInside(position, instance)
	end

	return (position - computer.Position).Magnitude <= config.ComputerRange
end

function ExtractionShared.getRoot(player: Player): BasePart?
	local character = player.Character
	if not character then
		return nil
	end

	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 then
		return nil
	end

	local root = character:FindFirstChild("HumanoidRootPart")
	if root and root:IsA("BasePart") then
		return root
	end

	return nil
end

function ExtractionShared.findContaining(position: Vector3): Instance?
	local best: Instance? = nil
	local bestDistance = math.huge

	for _, instance in CollectionService:GetTagged(ExtractionShared.TAG) do
		if instance:IsDescendantOf(workspace) and ExtractionShared.isInside(position, instance) then
			local zone = ExtractionShared.getZone(instance)
			if zone then
				local distance = (position - zone.Position).Magnitude
				if distance < bestDistance then
					best = instance
					bestDistance = distance
				end
			end
		end
	end

	return best
end

return ExtractionShared
