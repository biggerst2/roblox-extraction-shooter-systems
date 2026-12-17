--[[ DoorService (ModuleScript)                                                  2026-09-14 (contract v2)
	Place: ServerScriptService.Okenkartan.DoorService      (started by DoorServiceBoot)
	Door leaves are made IN THE GAME from the Blender manifests' doors[] opening records
	(BUILD_CONTRACT_v2.md 9): Blender leaves the opening free, the game builds the leaf inside it.
	InstallOkenkartanBlender.lua (Edit mode) calls parseOpening -> chooseLayout -> buildLeaf; at
	runtime register() rebuilds the SAME layout from the leaf's attributes (one geometry source).

	OPENING RECORD (Roblox-local; the shapes blender/tools/walk_audit accepts)
	  position   center:[x,y,z] (y = threshold + h/2) | threshold:[x,y,z] | x,y,z (y = threshold)
	  size       size:[w,h] | w/width + h/height                       the clear opening
	  face       "+x" | "-x" | "+z" | "-z" | "front" (+z) | "back" (-z) | "right" (+x) | "left" (-x)
	  hingeSide  "left" | "right" as seen standing on the FACE side looking at the door, or a local
	             axis perpendicular to face ("+x" ...) pointing from the centre to the hinge jamb
	  openInto   "in" | "inside" | "inward" | "interior"  = toward -face normal
	             "out" | "outside" | "outward" | "exterior" = toward +face normal, or a local axis
	  wallT      optional wall thickness, default CONFIG.wallThickness (1.0, the canon)
	  plane      optional "face" (default: center lies on the face-side wall surface, as the
	             walk_audit self-test writes it) | "mid" (center lies in the middle of the wall)

	OPENING FRAME O  origin = centre of the clear opening, +Z = face normal, +Y up, +X = right as
	                 seen from the face side (= CFrame.Angles(0, FACE_YAW[face], 0)).
	LAYOUT           a pivot-hinged slab. Pivot on the open side's wall surface at
	                 X = hingeSign * s, s = (zoneHalf + zoneMargin + w/2) / 2,
	                 zoneHalf = max(standZoneWidth/2, w/2).
	                 CLOSED  the leaf fills the opening flush with the open-side wall surface.
	                 OPEN    (the rest state) swung 180 degrees through the open side; it lies flat
	                         against that wall surface beside the opening with its near edge
	                         zoneHalf + zoneMargin + leafGap from the centre line, so it NEVER
	                         enters the 4 x 4 stand zone in front of the door on either side.
	                 chooseLayout also keeps the open leaf out of caller-supplied zones (other
	                 doors' stand zones, stair flights and landings) by trying, in order: as
	                 declared, hinge flipped, openInto flipped, both flipped.
	LEAF ATTRIBUTES  OpeningCFrame (CFrame, world O), OpeningSize (Vector3 w, h, wallT), DoorPlane,
	                 HingeSign (+1 right / -1 left), OpenSign (+1 out / -1 in), HingeSide, OpenInto,
	                 DoorOpen. Tag "OkenkartanDoor".
	RUNTIME          every leaf starts OPEN (CanCollide false). A ProximityPrompt (E) on an invisible
	                 anchor in the doorway toggles it. The swing is a chain of tweens of at most
	                 CONFIG.segmentDeg each (a single 180-degree CFrame tween has no defined axis).
	                 Per-door cooldown, per-player rate limit, server-side reach check.
	ANTI-TRAP        closing is REFUSED while a Humanoid's part overlaps the leaf at any sampled
	                 angle of the sweep; re-checked before every closing segment and at the closed
	                 pose: a character that stepped in meanwhile gets the door snapped open again.
	                 The candidates come from two box queries, so static geometry can never crowd a
	                 character out of the result: (1) Include = every player's Character; (2) Exclude
	                 = the leaf, its prompt anchor, its installer-stamped record Folder and those
	                 characters (NPC rigs). A part counts when a Model at most capAncestors levels up
	                 owns a Humanoid (a rig may keep its parts in child Models). A query that returns
	                 its full MaxParts is SATURATED: the sweep cannot be proven clear, closing is refused.
	Studio-Luau rule: every loop has a hard iteration cap; long loops yield with task.wait().
]]

local CollectionService = game:GetService("CollectionService")
local TweenService = game:GetService("TweenService")
local Players = game:GetService("Players")

local DoorService = {}

DoorService.TAG = "OkenkartanDoor"
DoorService.CONFIG = {
	leafThickness = 0.2,
	leafGap = 0.05,           -- leaf edge to jamb / lintel
	floorGap = 0.05,          -- threshold to leaf bottom
	wallThickness = 1.0,      -- canon; a record may carry wallT
	standZoneWidth = 4,       -- contract v2 5.1: 4 x 4 in front of every door, outside AND inside
	standZoneDepth = 4,
	standZoneHeight = 5,
	zoneMargin = 0.05,
	leafMaterial = "WoodPlanks",
	leafColor = { 150, 122, 92 },

	tweenTime = 0.6,          -- a whole 180-degree swing
	segmentDeg = 30,
	swingSampleDeg = 15,      -- anti-trap sampling of the sweep
	cooldown = 0.6,
	promptDistance = 8,
	serverReach = 16,         -- studs, character root to the doorway anchor
	playerToggles = 6,        -- per player ...
	playerWindow = 4,         -- ... per this many seconds
	trapMargin = 0.5,         -- studs added around a character part
	maxPartRadius = 3,
	capDoors = 20000,
	capOverlap = 1024,        -- non-player parts in the swing box (NPC query); saturated = blocked
	capCharacterParts = 4096, -- player-character parts in the swing box; saturated = blocked
	capPlayers = 200,
	capAncestors = 16,        -- part -> Humanoid-owning Model walk
	capSegments = 16,
	capSamples = 64,
	capZones = 512,
	yieldEvery = 400,
	busyTimeout = 3,          -- a swing whose tween never completed is released after this
	actionOpen = "Open",
	actionClose = "Close",
	objectText = "Door",
}
local CFG = DoorService.CONFIG

DoorService._now = function()
	return os.clock()
end

local doors = {}          -- [leaf] = door
local doorList = {}
local playerWindows = {}  -- [Player] = { start, n }
local started = false

local function finite(v)
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

--=======================================================================================
-- opening records
--=======================================================================================

local FACE_YAW = { ["+z"] = 0, ["+x"] = 90, ["-z"] = 180, ["-x"] = -90 }
DoorService.FACE_YAW = FACE_YAW
local FACE_ALIAS = { front = "+z", back = "-z", right = "+x", left = "-x" }
local AXIS = {
	["+x"] = Vector3.new(1, 0, 0), ["-x"] = Vector3.new(-1, 0, 0),
	["+z"] = Vector3.new(0, 0, 1), ["-z"] = Vector3.new(0, 0, -1),
}
local HINGE_WORDS = { left = -1, l = -1, right = 1, r = 1 }
local OPEN_WORDS = { ["in"] = -1, inside = -1, inward = -1, interior = -1, out = 1, outside = 1, outward = 1, exterior = 1 }

local function word(v)
	if type(v) ~= "string" then
		return nil
	end
	return string.lower((string.gsub(v, "%s+", "")))
end

function DoorService.normFace(v)
	local s = word(v)
	if not s then
		return nil
	end
	if FACE_YAW[s] then
		return s
	end
	return FACE_ALIAS[s]
end

-- face normal and "right as seen from the face side", Roblox-local
function DoorService.faceAxes(face)
	local cf = CFrame.Angles(0, math.rad(FACE_YAW[face]), 0)
	return cf.ZVector, cf.RightVector
end

function DoorService.hingeSign(v, face)
	local s = word(v)
	if not s or not FACE_YAW[face] then
		return nil
	end
	if HINGE_WORDS[s] then
		return HINGE_WORDS[s]
	end
	local ax = AXIS[s]
	if ax then
		local n, right = DoorService.faceAxes(face)
		local d = ax:Dot(right)
		if math.abs(ax:Dot(n)) < 0.5 and math.abs(d) > 0.5 then
			return d > 0 and 1 or -1
		end
	end
	return nil
end

function DoorService.openSign(v, face)
	local s = word(v)
	if not s or not FACE_YAW[face] then
		return nil
	end
	if OPEN_WORDS[s] then
		return OPEN_WORDS[s]
	end
	local ax = AXIS[s]
	if ax then
		local n = DoorService.faceAxes(face)
		local d = ax:Dot(n)
		if math.abs(d) > 0.5 then
			return d > 0 and 1 or -1
		end
	end
	return nil
end

-- -> { id, centre (Vector3, mid-height), w, h, face, hingeSign, openSign, wallT, plane } or nil, why
function DoorService.parseOpening(rec)
	if type(rec) ~= "table" then
		return nil, "not an object"
	end
	local function vec3(t)
		return type(t) == "table" and #t == 3 and finite(t[1]) and finite(t[2]) and finite(t[3])
	end
	local size = (type(rec.size) == "table") and rec.size or nil
	local w = rec.w or rec.width or (size and size[1])
	local h = rec.h or rec.height or (size and size[2])
	if not (finite(w) and finite(h)) then
		return nil, "size [w, h] missing"
	end
	if w < 2 or w > 16 or h < 4 or h > 16 then
		return nil, string.format("size %.2f x %.2f outside w 2..16, h 4..16", w, h)
	end
	local centre
	if vec3(rec.center) then
		centre = Vector3.new(rec.center[1], rec.center[2], rec.center[3])
	elseif vec3(rec.threshold) then
		centre = Vector3.new(rec.threshold[1], rec.threshold[2] + h / 2, rec.threshold[3])
	elseif finite(rec.x) and finite(rec.y) and finite(rec.z) then
		centre = Vector3.new(rec.x, rec.y + h / 2, rec.z)
	else
		return nil, "no center, threshold or x/y/z"
	end
	local faceRaw = rec.face
	if faceRaw == nil then
		faceRaw = rec.normal
	end
	local face = DoorService.normFace(faceRaw)
	if not face then
		return nil, "face " .. tostring(faceRaw) .. " unknown (+x|-x|+z|-z|front|back|right|left)"
	end
	local hs = DoorService.hingeSign(rec.hingeSide, face)
	if not hs then
		return nil, "hingeSide " .. tostring(rec.hingeSide) .. " unknown (left|right or an axis perpendicular to face " .. face .. ")"
	end
	local os_ = DoorService.openSign(rec.openInto, face)
	if not os_ then
		return nil, "openInto " .. tostring(rec.openInto) .. " unknown (in|out or an axis parallel to face " .. face .. ")"
	end
	local wallT = rec.wallT
	if wallT == nil then
		wallT = rec.wallThickness
	end
	if wallT ~= nil and not (finite(wallT) and wallT > 0 and wallT <= 8) then
		return nil, "wallT " .. tostring(wallT) .. " outside (0, 8]"
	end
	local plane = rec.plane
	if plane ~= nil and plane ~= "face" and plane ~= "mid" then
		return nil, "plane " .. tostring(plane) .. " unknown (face|mid)"
	end
	return {
		id = tostring(rec.id or "?"), centre = centre, w = w, h = h, face = face,
		hingeSign = hs, openSign = os_, wallT = wallT or CFG.wallThickness, plane = plane or "face",
	}
end

-- the opening frame O in the parent frame of the record, with an instance scale applied
-- -> CFrame, w, h, wallT
function DoorService.openingFrame(op, scale)
	local sx, sy, sz = 1, 1, 1
	if typeof(scale) == "Vector3" then
		sx, sy, sz = scale.X, scale.Y, scale.Z
	end
	local alongX = (op.face == "+z" or op.face == "-z")
	local c = Vector3.new(op.centre.X * sx, op.centre.Y * sy, op.centre.Z * sz)
	local cf = CFrame.new(c) * CFrame.Angles(0, math.rad(FACE_YAW[op.face]), 0)
	return cf, op.w * (alongX and sx or sz), op.h * sy, op.wallT * (alongX and sz or sx)
end

--=======================================================================================
-- rectangles (horizontal, oriented) with a vertical range
--=======================================================================================

-- axis U = (ux, uz), axis V = (-uz, ux); half extents hu along U, hv along V
function DoorService.makeRect(cx, cz, ux, uz, hu, hv, y0, y1, label)
	local m = math.sqrt(ux * ux + uz * uz)
	if m < 1e-9 then
		ux, uz, m = 1, 0, 1
	end
	return {
		cx = cx, cz = cz, ux = ux / m, uz = uz / m, hu = math.abs(hu), hv = math.abs(hv),
		y0 = math.min(y0, y1), y1 = math.max(y0, y1), label = label,
	}
end

-- a rectangle given in a yaw-only frame: local centre (x, z), half extents along the frame's X and Z
local function frameRect(cf, x, z, hx, hz, y0, y1, label)
	local c = cf * Vector3.new(x, 0, z)
	local r = cf.RightVector
	return DoorService.makeRect(c.X, c.Z, r.X, r.Z, hx, hz, cf.Y + y0, cf.Y + y1, label)
end
DoorService.frameRect = frameRect

-- strict overlap (touching within eps is not an overlap)
function DoorService.rectsOverlap(a, b, eps)
	eps = eps or 1e-3
	if a.y1 <= b.y0 + eps or b.y1 <= a.y0 + eps then
		return false
	end
	local dx, dz = b.cx - a.cx, b.cz - a.cz
	local axes = { a.ux, a.uz, -a.uz, a.ux, b.ux, b.uz, -b.uz, b.ux }
	for i = 1, 4 do
		local lx, lz = axes[2 * i - 1], axes[2 * i]
		local ra = a.hu * math.abs(a.ux * lx + a.uz * lz) + a.hv * math.abs(-a.uz * lx + a.ux * lz)
		local rb = b.hu * math.abs(b.ux * lx + b.uz * lz) + b.hv * math.abs(-b.uz * lx + b.ux * lz)
		if math.abs(dx * lx + dz * lz) >= ra + rb - eps then
			return false
		end
	end
	return true
end

-- every corner of r inside the axis-aligned box {x0, x1, z0, z1}
function DoorService.rectInside(r, box)
	for i = 1, 4 do
		local su = (i == 1 or i == 2) and 1 or -1
		local sv = (i == 1 or i == 3) and 1 or -1
		local x = r.cx + su * r.hu * r.ux + sv * r.hv * -r.uz
		local z = r.cz + su * r.hu * r.uz + sv * r.hv * r.ux
		if x < box.x0 - 1e-6 or x > box.x1 + 1e-6 or z < box.z0 - 1e-6 or z > box.z1 + 1e-6 then
			return false
		end
	end
	return true
end

--=======================================================================================
-- layout
--=======================================================================================

function DoorService.pose(L, angle)
	return L.hinge * CFrame.Angles(0, math.rad(angle), 0) * CFrame.new(L.offset)
end

-- openingCF: frame O (see header); w, h: clear opening; opts: wallT, plane, hingeSign, openSign
function DoorService.layout(openingCF, w, h, opts)
	opts = opts or {}
	local wallT = (finite(opts.wallT) and opts.wallT > 0) and opts.wallT or CFG.wallThickness
	local plane = (opts.plane == "mid") and "mid" or "face"
	local hs = (opts.hingeSign == -1) and -1 or 1
	local os_ = (opts.openSign == 1) and 1 or -1
	local t = CFG.leafThickness
	local zHi = (plane == "mid") and wallT / 2 or 0      -- face-side wall surface
	local zLo = zHi - wallT                              -- back-side wall surface
	local zOpen = (os_ == 1) and zHi or zLo
	local leafW = math.max(w - 2 * CFG.leafGap, 0.5)
	local leafH = math.max(h - CFG.floorGap - CFG.leafGap, 0.5)
	local zoneHalf = math.max(CFG.standZoneWidth / 2, w / 2)
	local s = (zoneHalf + CFG.zoneMargin + w / 2) / 2
	local yLo = -h / 2 + CFG.floorGap
	local pivot = Vector3.new(hs * s, -h / 2, zOpen)
	local closedLocal = Vector3.new(0, yLo + leafH / 2, zOpen - os_ * t / 2)
	local L = {
		openingCF = openingCF, w = w, h = h, wallT = wallT, plane = plane,
		hingeSign = hs, openSign = os_, leafSize = Vector3.new(leafW, leafH, t),
		pivotDist = s, zoneHalf = zoneHalf, zHi = zHi, zLo = zLo,
		hinge = openingCF * CFrame.new(pivot), offset = closedLocal - pivot, openDeg = 180 * hs * os_,
	}
	L.closedCF = DoorService.pose(L, 0)
	L.openCF = DoorService.pose(L, L.openDeg)
	L.openRect = frameRect(openingCF, 2 * hs * s, zOpen + os_ * t / 2, leafW / 2, t / 2, yLo, yLo + leafH, "open leaf")
	local zd = CFG.standZoneDepth
	L.zoneFront = frameRect(openingCF, 0, zHi + zd / 2, zoneHalf, zd / 2, -h / 2, -h / 2 + CFG.standZoneHeight, "stand zone (face side)")
	L.zoneBack = frameRect(openingCF, 0, zLo - zd / 2, zoneHalf, zd / 2, -h / 2, -h / 2 + CFG.standZoneHeight, "stand zone (back side)")
	return L
end

-- the first candidate whose open leaf is clear of its own stand zones and every hard zone, preferring
-- one clear of every soft zone and inside `container` ({x0, x1, z0, z1}, optional).
-- -> layout (with .candidate, .hingeFlipped, .openFlipped, .softWhy, .tried) or nil, tried
function DoorService.chooseLayout(openingCF, w, h, opts, hard, soft, container)
	opts = opts or {}
	local hs0 = (opts.hingeSign == -1) and -1 or 1
	local os0 = (opts.openSign == 1) and 1 or -1
	local cands = { { hs0, os0 }, { -hs0, os0 }, { hs0, -os0 }, { -hs0, -os0 } }
	local nHard = hard and math.min(#hard, CFG.capZones) or 0
	local nSoft = soft and math.min(#soft, CFG.capZones) or 0
	local tried = {}
	local fallback = nil
	for i = 1, 4 do
		local o = table.clone(opts)
		o.hingeSign, o.openSign = cands[i][1], cands[i][2]
		local L = DoorService.layout(openingCF, w, h, o)
		L.candidate = i
		L.hingeFlipped = cands[i][1] ~= hs0
		L.openFlipped = cands[i][2] ~= os0
		local why = nil
		if DoorService.rectsOverlap(L.openRect, L.zoneFront) or DoorService.rectsOverlap(L.openRect, L.zoneBack) then
			why = "own stand zone"
		end
		for k = 1, nHard do
			if why then
				break
			end
			if DoorService.rectsOverlap(L.openRect, hard[k]) then
				why = tostring(hard[k].label or ("hard zone " .. k))
			end
		end
		if why then
			tried[i] = why
		else
			local softWhy = nil
			for k = 1, nSoft do
				if DoorService.rectsOverlap(L.openRect, soft[k]) then
					softWhy = tostring(soft[k].label or ("soft zone " .. k))
					break
				end
			end
			if not softWhy and container and not DoorService.rectInside(L.openRect, container) then
				softWhy = "beyond the building footprint"
			end
			if not softWhy then
				tried[i] = "chosen"
				L.tried = tried
				return L
			end
			tried[i] = softWhy
			if not fallback then
				L.softWhy = softWhy
				fallback = L
			end
		end
	end
	if fallback then
		tried[fallback.candidate] = "chosen (" .. fallback.softWhy .. ")"
		fallback.tried = tried
		return fallback
	end
	return nil, tried
end

-- the leaf Part for a layout, OPEN, not parented
function DoorService.buildLeaf(L)
	local leaf = Instance.new("Part")
	leaf.Name = "DoorLeaf"
	leaf.Size = L.leafSize
	leaf.Anchored = true
	leaf.CanCollide = false
	leaf.CanQuery = true
	leaf.CanTouch = false
	leaf.CastShadow = true
	leaf.Reflectance = 0
	leaf.Material = Enum.Material[CFG.leafMaterial]
	leaf.Color = Color3.fromRGB(CFG.leafColor[1], CFG.leafColor[2], CFG.leafColor[3])
	leaf.TopSurface = Enum.SurfaceType.Smooth
	leaf.BottomSurface = Enum.SurfaceType.Smooth
	leaf.CFrame = L.openCF
	leaf:SetAttribute("OpeningCFrame", L.openingCF)
	leaf:SetAttribute("OpeningSize", Vector3.new(L.w, L.h, L.wallT))
	leaf:SetAttribute("DoorPlane", L.plane)
	leaf:SetAttribute("HingeSign", L.hingeSign)
	leaf:SetAttribute("OpenSign", L.openSign)
	leaf:SetAttribute("HingeSide", L.hingeSign == 1 and "right" or "left")
	leaf:SetAttribute("OpenInto", L.openSign == 1 and "out" or "in")
	leaf:SetAttribute("DoorOpen", true)
	CollectionService:AddTag(leaf, DoorService.TAG)
	return leaf
end

--=======================================================================================
-- runtime
--=======================================================================================

function DoorService.get(leaf)
	return doors[leaf]
end

local function setPromptText(d)
	if d.prompt then
		d.prompt.ActionText = d.isOpen and CFG.actionClose or CFG.actionOpen
	end
end

-- the Model that owns a Humanoid above a part, at most CONFIG.capAncestors levels up (a rig may keep its
-- parts in child Models: Humanoid on the character Model, parts in Model "Body") -> Model, Humanoid | nil
function DoorService.humanoidOwner(part)
	local node = part.Parent
	for _ = 1, CFG.capAncestors do
		if node == nil or node == workspace or node == game then
			return nil
		end
		if node:IsA("Model") then
			local hum = node:FindFirstChildOfClass("Humanoid")
			if hum then
				return node, hum
			end
		end
		node = node.Parent
	end
	return nil
end

-- true (and the model) when a Humanoid's part overlaps the leaf at any sampled angle a0 .. a1.
-- Two queries over the same box, so building parts can never push a character past MaxParts:
--   1 Include = every player's Character (up to capPlayers): only character parts come back.
--   2 Exclude = the leaf, its prompt anchor, its installer-stamped record Folder (RecordIndex) and the
--     player characters: everything else, which is where NPC rigs are.
-- A query that returns its full MaxParts is saturated: -> true, nil, "saturated" (the door stays open).
-- -> blocked, model, why ("character" | "saturated" | nil)
function DoorService.swingBlocked(d, a0, a1)
	local L = d.L
	a0 = finite(a0) and a0 or 0
	a1 = finite(a1) and a1 or L.openDeg
	local W, H, T = L.leafSize.X, L.leafSize.Y, L.leafSize.Z
	local m = CFG.trapMargin
	local offXZ = math.sqrt(L.offset.X * L.offset.X + L.offset.Z * L.offset.Z)
	local R = offXZ + W / 2 + T + m + CFG.maxPartRadius
	local boxCF = L.hinge * CFrame.new(0, L.offset.Y, 0)
	local boxSize = Vector3.new(2 * R, H + 2 * (m + CFG.maxPartRadius), 2 * R)
	local span = a1 - a0
	local steps = math.clamp(math.ceil(math.abs(span) / CFG.swingSampleDeg), 1, CFG.capSamples)
	if math.abs(span) < 1e-6 then
		steps = 0
	end
	local poses = {}
	for k = 0, steps do
		poses[k + 1] = DoorService.pose(L, a0 + (steps > 0 and span * k / steps or 0))
	end
	local function scan(parts, cap)
		local n = math.min(#parts, cap)
		for i = 1, n do
			local p = parts[i]
			local model = DoorService.humanoidOwner(p)
			if model then
				local s = p.Size
				local rXZ = math.min(math.max(s.X, s.Z) / 2, CFG.maxPartRadius) + m
				local rY = math.min(s.Y / 2, CFG.maxPartRadius) + m
				for k = 1, #poses do
					local lp = poses[k]:PointToObjectSpace(p.Position)
					if math.abs(lp.X) <= W / 2 + rXZ and math.abs(lp.Y) <= H / 2 + rY and math.abs(lp.Z) <= T / 2 + rXZ then
						return true, model
					end
				end
			end
		end
		return false, nil
	end

	-- 1 player characters
	local chars = {}
	local plist = Players:GetPlayers()
	for i = 1, math.min(#plist, CFG.capPlayers) do
		local c = plist[i].Character
		if c and c.Parent then
			chars[#chars + 1] = c
		end
	end
	if #chars > 0 then
		local op = OverlapParams.new()
		op.FilterType = Enum.RaycastFilterType.Include
		op.FilterDescendantsInstances = chars
		op.MaxParts = CFG.capCharacterParts
		local parts = workspace:GetPartBoundsInBox(boxCF, boxSize, op)
		if #parts >= CFG.capCharacterParts then
			return true, nil, "saturated"
		end
		local hit, model = scan(parts, CFG.capCharacterParts)
		if hit then
			return true, model, "character"
		end
	end

	-- 2 everything else (NPC rigs)
	local exclude = { d.leaf }
	if d.anchor then
		exclude[#exclude + 1] = d.anchor
	end
	local folder = d.leaf.Parent
	if folder and folder:IsA("Folder") and folder:GetAttribute("RecordIndex") ~= nil then
		exclude[#exclude + 1] = folder -- the installer's record Folder: this building's static geometry only
	end
	for i = 1, #chars do
		exclude[#exclude + 1] = chars[i]
	end
	local op2 = OverlapParams.new()
	op2.FilterType = Enum.RaycastFilterType.Exclude
	op2.FilterDescendantsInstances = exclude
	op2.MaxParts = CFG.capOverlap
	local parts2 = workspace:GetPartBoundsInBox(boxCF, boxSize, op2)
	if #parts2 >= CFG.capOverlap then
		return true, nil, "saturated"
	end
	local hit2, model2 = scan(parts2, CFG.capOverlap)
	if hit2 then
		return true, model2, "character"
	end
	return false, nil, nil
end

local function takePlayer(player)
	local now = DoorService._now()
	local rec = playerWindows[player]
	if not rec or now - rec.start > CFG.playerWindow then
		rec = { start = now, n = 0 }
		playerWindows[player] = rec
	end
	rec.n += 1
	return rec.n <= CFG.playerToggles
end

local function snapOpen(d)
	d.gen += 1
	d.busy = false
	d.isOpen = true
	d.angle = d.L.openDeg
	d.last = DoorService._now()
	d.leaf.CFrame = DoorService.pose(d.L, d.L.openDeg)
	d.leaf.CanCollide = false
	d.leaf:SetAttribute("DoorOpen", true)
	setPromptText(d)
end

function DoorService.setOpen(leaf, open, instant)
	local d = doors[leaf]
	if not d then
		return false, "unknown"
	end
	open = (open == true)
	local now = DoorService._now()
	if d.busy and now - d.last > CFG.tweenTime + CFG.busyTimeout then
		d.busy = false
	end
	if d.busy then
		return false, "busy"
	end
	if d.isOpen == open then
		return true, "already"
	end
	if not instant and now - d.last < CFG.cooldown then
		return false, "cooldown"
	end
	if not open and DoorService.swingBlocked(d, d.angle, 0) then
		return false, "blocked"
	end
	d.gen += 1
	local gen = d.gen
	d.isOpen = open
	d.busy = true
	d.last = now
	if open then
		leaf.CanCollide = false
	end
	setPromptText(d)
	local from = d.angle
	local to = open and d.L.openDeg or 0

	local function finish()
		d.busy = false
		d.last = DoorService._now()
		d.angle = to
		if not open then
			if DoorService.swingBlocked(d, 0, 0) then
				snapOpen(d)
				return
			end
			leaf.CanCollide = true
		end
		leaf:SetAttribute("DoorOpen", open)
	end

	if instant or CFG.tweenTime <= 0 then
		leaf.CFrame = DoorService.pose(d.L, to)
		finish()
		return true, open and "opening" or "closing"
	end

	local span = to - from
	local nSeg = math.clamp(math.ceil(math.abs(span) / CFG.segmentDeg), 1, CFG.capSegments)
	local segTime = CFG.tweenTime / nSeg
	local k = 0
	local step
	step = function()
		if d.gen ~= gen then
			return
		end
		if leaf.Parent == nil then
			d.busy = false
			return
		end
		if k >= nSeg then
			finish()
			return
		end
		local cur = from + span * k / nSeg
		d.angle = cur
		if not open and k > 0 and DoorService.swingBlocked(d, cur, 0) then
			-- anti-trap: somebody stepped into the rest of the swing
			snapOpen(d)
			return
		end
		k += 1
		local tween = TweenService:Create(leaf,
			TweenInfo.new(segTime, Enum.EasingStyle.Linear, Enum.EasingDirection.InOut),
			{ CFrame = DoorService.pose(d.L, from + span * k / nSeg) })
		local conn
		conn = tween.Completed:Connect(function()
			if conn then
				conn:Disconnect()
			end
			step()
		end)
		tween:Play()
	end
	step()
	return true, open and "opening" or "closing"
end

function DoorService.toggle(leaf, player)
	local d = doors[leaf]
	if not d then
		return false, "unknown"
	end
	if player ~= nil then
		if typeof(player) ~= "Instance" or not player:IsA("Player") then
			return false, "player"
		end
		local char = player.Character
		local root = char and char:FindFirstChild("HumanoidRootPart")
		if not (root and root:IsA("BasePart")) then
			return false, "nocharacter"
		end
		local anchorPos = d.anchor and d.anchor.Position or d.L.closedCF.Position
		if (root.Position - anchorPos).Magnitude > CFG.serverReach then
			return false, "reach"
		end
		if not takePlayer(player) then
			return false, "rate"
		end
	end
	return DoorService.setOpen(leaf, not d.isOpen, false)
end

function DoorService.register(leaf)
	if typeof(leaf) ~= "Instance" or not leaf:IsA("BasePart") then
		return false, "not a BasePart"
	end
	if doors[leaf] then
		return true, "already"
	end
	if #doorList >= CFG.capDoors then
		return false, "cap"
	end
	local ocf = leaf:GetAttribute("OpeningCFrame")
	local osz = leaf:GetAttribute("OpeningSize")
	if typeof(ocf) ~= "CFrame" or typeof(osz) ~= "Vector3" then
		warn("[Door] " .. leaf:GetFullName() .. " saknar OpeningCFrame/OpeningSize - hoppas over")
		return false, "attributes"
	end
	if not (finite(osz.X) and finite(osz.Y) and osz.X >= 1 and osz.Y >= 1 and osz.X <= 32 and osz.Y <= 32) then
		return false, "size"
	end
	local L = DoorService.layout(ocf, osz.X, osz.Y, {
		wallT = osz.Z, plane = leaf:GetAttribute("DoorPlane"),
		hingeSign = leaf:GetAttribute("HingeSign"), openSign = leaf:GetAttribute("OpenSign"),
	})
	local d = {
		leaf = leaf, L = L, isOpen = true, angle = L.openDeg, busy = false, last = -math.huge,
		gen = 0, prompt = nil, anchor = nil,
	}
	doors[leaf] = d
	table.insert(doorList, d)

	leaf.Anchored = true
	leaf.Size = L.leafSize
	leaf.CFrame = L.openCF
	leaf.CanCollide = false
	leaf:SetAttribute("DoorOpen", true)

	local anchor = Instance.new("Part")
	anchor.Name = leaf.Name .. "_Prompt"
	anchor.Size = Vector3.new(1, 1, 1)
	anchor.Transparency = 1
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.CastShadow = false
	anchor.CFrame = L.closedCF
	for _, key in ipairs({ "Wave", "ItemId", "RecordIndex", "DoorId" }) do
		local v = leaf:GetAttribute(key)
		if v ~= nil then
			anchor:SetAttribute(key, v)
		end
	end
	anchor.Parent = leaf.Parent
	d.anchor = anchor

	local prompt = Instance.new("ProximityPrompt")
	prompt.ObjectText = CFG.objectText
	prompt.KeyboardKeyCode = Enum.KeyCode.E
	prompt.HoldDuration = 0
	prompt.MaxActivationDistance = CFG.promptDistance
	prompt.RequiresLineOfSight = false
	prompt.Parent = anchor
	d.prompt = prompt
	setPromptText(d)
	prompt.Triggered:Connect(function(player)
		DoorService.toggle(leaf, player)
	end)
	return true, "registered"
end

function DoorService.resetAll()
	local n = math.min(#doorList, CFG.capDoors)
	local count = 0
	for i = 1, n do
		local d = doorList[i]
		if d.leaf.Parent then
			snapOpen(d)
			d.last = -math.huge
			count += 1
		end
		if i % CFG.yieldEvery == 0 then
			task.wait()
		end
	end
	return count
end

function DoorService.stats()
	return { doors = #doorList, started = started }
end

function DoorService.init()
	if started then
		return DoorService
	end
	started = true
	local list = CollectionService:GetTagged(DoorService.TAG)
	local n = math.min(#list, CFG.capDoors)
	for i = 1, n do
		DoorService.register(list[i])
		if i % CFG.yieldEvery == 0 then
			task.wait()
		end
	end
	CollectionService:GetInstanceAddedSignal(DoorService.TAG):Connect(function(inst)
		DoorService.register(inst)
	end)
	Players.PlayerRemoving:Connect(function(plr)
		playerWindows[plr] = nil
	end)
	return DoorService
end

return DoorService
