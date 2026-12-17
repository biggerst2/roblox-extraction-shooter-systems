--!strict
-- P2: SERVER-auktoritativ extraktion. Servern äger zonkontrollen och nedräkningen —
-- klienten får bara läsa progressen (attribut). Extraktion är den enda punkt där värde
-- blir permanent = hårdast validerade vägen i spelet.

local Players = game:GetService("Players")
local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")
local SSS = game:GetService("ServerScriptService")

local ExtractionSettle = require(SSS.Raid.ExtractionSettle)

local HOLD_SECONDS = 8
local RANGE_RETURN = CFrame.new(0, 4, 10) -- tillbaka till P0-banan efter extrakt

local progress: { [Player]: number } = {}

local function inAnyZone(pos: Vector3): boolean
	for _, zone in CollectionService:GetTagged("ExtractZone") do
		if zone:IsA("BasePart") then
			local rel = zone.CFrame:PointToObjectSpace(pos)
			local half = zone.Size / 2
			if math.abs(rel.X) <= half.X + 2 and math.abs(rel.Z) <= half.Z + 2 and rel.Y >= -2 and rel.Y <= 12 then
				return true
			end
		end
	end
	return false
end

-- Hela settle-logiken bor numera i Raid.ExtractionSettle, delad med raketbunkerns
-- cykel (ExtractionSettleBridge). Zon-hallet ar den enda skillnaden: den HAR ager
-- ingen annan spelarens position, sa den far teleportera.
local function completeExtract(player: Player)
	ExtractionSettle.settle(player, { teleport = RANGE_RETURN, source = "hold_zone" })
end

local acc = 0
RunService.Heartbeat:Connect(function(dt)
	acc += dt
	if acc < 0.25 then
		return
	end
	local step = acc
	acc = 0
	for _, player in Players:GetPlayers() do
		if player:GetAttribute("InRaid") ~= true then
			continue
		end
		local char = player.Character
		local root = char and char:FindFirstChild("HumanoidRootPart")
		if not root then
			continue
		end
		if inAnyZone((root :: BasePart).Position) then
			local t = (progress[player] or 0) + step
			progress[player] = t
			player:SetAttribute("ExtractProgress", math.min(1, t / HOLD_SECONDS))
			if t >= HOLD_SECONDS then
				progress[player] = nil
				completeExtract(player)
			end
		elseif progress[player] then
			progress[player] = nil
			player:SetAttribute("ExtractProgress", nil)
		end
	end
end)

Players.PlayerRemoving:Connect(function(p)
	progress[p] = nil
end)