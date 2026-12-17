-- COPY 2026-09-14 of the desert-map pipeline's dryrun/roblox_stub.lua, extended for these tests.
-- Everything above the EXTENSIONS block is the original, unchanged; the block is appended inside the
-- same do-block so it can reach the stub locals. The original stub file is not modified.
-- roblox_stub.lua : a minimal Roblox environment so BuildOkenkartan.lua can be dry-run in the
-- official Luau CLI. Models exactly the API surface the builder touches, validates what Roblox
-- would reject (invalid members, enum items, sizes, attribute types, voxel array shapes) and
-- keeps a per-column voxel store so the builder's own probe/route raycasts hit the terrain it
-- wrote. Everything it cannot model honestly is counted as a finding, never guessed.
do
local H = { findings = {}, counts = {}, stats = {}, carves = {}, t0 = os.clock(), cells = 0 }
__HARNESS = H
__MODULE_FUNCS = {}
__MODULE_SRCLEN = {}

local function finding(key, fmt, ...)
	local n = (H.counts[key] or 0) + 1
	H.counts[key] = n
	if n <= 10 then
		local msg = select("#", ...) > 0 and string.format(fmt, ...) or fmt
		H.findings[#H.findings + 1] = "[" .. key .. "] " .. msg
	end
end
H.finding = finding
local function stat(key, d) H.stats[key] = (H.stats[key] or 0) + (d or 1) end
H.stat = stat

warn = function(...)
	local parts = {}
	for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
	print("[warn] " .. table.concat(parts, " "))
end

-- ---------------------------------------------------------------- Vector3
local V3 = {}
local function v3(x, y, z)
	x = x or 0; y = y or 0; z = z or 0
	if x ~= x or y ~= y or z ~= z then finding("nan-vector3", "Vector3.new(%s, %s, %s)", tostring(x), tostring(y), tostring(z)) end
	if math.abs(x) == math.huge or math.abs(y) == math.huge or math.abs(z) == math.huge then finding("inf-vector3", "Vector3.new(%s, %s, %s)", tostring(x), tostring(y), tostring(z)) end
	return setmetatable({ X = x, Y = y, Z = z }, V3)
end
V3.__index = function(t, k)
	if k == "Magnitude" then return math.sqrt(t.X * t.X + t.Y * t.Y + t.Z * t.Z)
	elseif k == "Unit" then
		local m = math.sqrt(t.X * t.X + t.Y * t.Y + t.Z * t.Z)
		if m == 0 then return v3(0 / 0, 0 / 0, 0 / 0) end
		return v3(t.X / m, t.Y / m, t.Z / m)
	elseif k == "Dot" then return function(a, b) return a.X * b.X + a.Y * b.Y + a.Z * b.Z end
	elseif k == "Cross" then return function(a, b) return v3(a.Y * b.Z - a.Z * b.Y, a.Z * b.X - a.X * b.Z, a.X * b.Y - a.Y * b.X) end
	elseif k == "Lerp" then return function(a, b, t) return a + (b - a) * t end
	end
	error("Vector3: " .. tostring(k) .. " is not a valid member", 2)
end
V3.__add = function(a, b) return v3(a.X + b.X, a.Y + b.Y, a.Z + b.Z) end
V3.__sub = function(a, b) return v3(a.X - b.X, a.Y - b.Y, a.Z - b.Z) end
V3.__unm = function(a) return v3(-a.X, -a.Y, -a.Z) end
V3.__mul = function(a, b)
	if type(a) == "number" then return v3(a * b.X, a * b.Y, a * b.Z) end
	if type(b) == "number" then return v3(a.X * b, a.Y * b, a.Z * b) end
	return v3(a.X * b.X, a.Y * b.Y, a.Z * b.Z)
end
V3.__div = function(a, b)
	if type(b) == "number" then return v3(a.X / b, a.Y / b, a.Z / b) end
	return v3(a.X / b.X, a.Y / b.Y, a.Z / b.Z)
end
V3.__eq = function(a, b) return a.X == b.X and a.Y == b.Y and a.Z == b.Z end
V3.__tostring = function(a) return string.format("%g, %g, %g", a.X, a.Y, a.Z) end
Vector3 = { new = v3, zero = v3(0, 0, 0), one = v3(1, 1, 1), xAxis = v3(1, 0, 0), yAxis = v3(0, 1, 0), zAxis = v3(0, 0, 1) }

-- ---------------------------------------------------------------- CFrame (row-major 3x3, columns = axes)
local CF = {}
local IDENT = { 1, 0, 0, 0, 1, 0, 0, 0, 1 }
local function cfraw(px, py, pz, m)
	if px ~= px or py ~= py or pz ~= pz then finding("nan-cframe", "CFrame position NaN") end
	for i = 1, 9 do if m[i] ~= m[i] then finding("nan-cframe", "CFrame rotation NaN"); break end end
	return setmetatable({ _x = px, _y = py, _z = pz, _m = m }, CF)
end
local function mmul(a, b)
	return {
		a[1] * b[1] + a[2] * b[4] + a[3] * b[7], a[1] * b[2] + a[2] * b[5] + a[3] * b[8], a[1] * b[3] + a[2] * b[6] + a[3] * b[9],
		a[4] * b[1] + a[5] * b[4] + a[6] * b[7], a[4] * b[2] + a[5] * b[5] + a[6] * b[8], a[4] * b[3] + a[5] * b[6] + a[6] * b[9],
		a[7] * b[1] + a[8] * b[4] + a[9] * b[7], a[7] * b[2] + a[8] * b[5] + a[9] * b[8], a[7] * b[3] + a[8] * b[6] + a[9] * b[9],
	}
end
local function mvec(m, x, y, z) return m[1] * x + m[2] * y + m[3] * z, m[4] * x + m[5] * y + m[6] * z, m[7] * x + m[8] * y + m[9] * z end
local function mtvec(m, x, y, z) return m[1] * x + m[4] * y + m[7] * z, m[2] * x + m[5] * y + m[8] * z, m[3] * x + m[6] * y + m[9] * z end
local function rotX(a) local c, s = math.cos(a), math.sin(a); return { 1, 0, 0, 0, c, -s, 0, s, c } end
local function rotY(a) local c, s = math.cos(a), math.sin(a); return { c, 0, s, 0, 1, 0, -s, 0, c } end
local function rotZ(a) local c, s = math.cos(a), math.sin(a); return { c, -s, 0, s, c, 0, 0, 0, 1 } end
CF.__index = function(t, k)
	if k == "Position" then return v3(t._x, t._y, t._z)
	elseif k == "X" then return t._x elseif k == "Y" then return t._y elseif k == "Z" then return t._z
	elseif k == "RightVector" or k == "XVector" then return v3(t._m[1], t._m[4], t._m[7])
	elseif k == "UpVector" or k == "YVector" then return v3(t._m[2], t._m[5], t._m[8])
	elseif k == "ZVector" then return v3(t._m[3], t._m[6], t._m[9])
	elseif k == "LookVector" then return v3(-t._m[3], -t._m[6], -t._m[9])
	elseif k == "PointToObjectSpace" then return function(cf, v) return v3(mtvec(cf._m, v.X - cf._x, v.Y - cf._y, v.Z - cf._z)) end
	elseif k == "PointToWorldSpace" then return function(cf, v) local x, y, z = mvec(cf._m, v.X, v.Y, v.Z); return v3(x + cf._x, y + cf._y, z + cf._z) end
	elseif k == "VectorToObjectSpace" then return function(cf, v) return v3(mtvec(cf._m, v.X, v.Y, v.Z)) end
	elseif k == "VectorToWorldSpace" then return function(cf, v) return v3(mvec(cf._m, v.X, v.Y, v.Z)) end
	elseif k == "ToWorldSpace" then return function(cf, o) return cf * o end
	elseif k == "Inverse" then return function(cf)
		local m = cf._m
		local mt = { m[1], m[4], m[7], m[2], m[5], m[8], m[3], m[6], m[9] }
		local x, y, z = mvec(mt, -cf._x, -cf._y, -cf._z)
		return cfraw(x, y, z, mt)
	end
	elseif k == "GetComponents" then return function(cf) return cf._x, cf._y, cf._z, table.unpack(cf._m) end
	end
	error("CFrame: " .. tostring(k) .. " is not a valid member", 2)
end
CF.__mul = function(a, b)
	if getmetatable(b) == V3 then
		local x, y, z = mvec(a._m, b.X, b.Y, b.Z)
		return v3(x + a._x, y + a._y, z + a._z)
	end
	if getmetatable(b) ~= CF then error("CFrame * " .. type(b) .. " is not supported", 2) end
	local x, y, z = mvec(a._m, b._x, b._y, b._z)
	return cfraw(a._x + x, a._y + y, a._z + z, mmul(a._m, b._m))
end
CF.__tostring = function(a) return string.format("CFrame(%g, %g, %g)", a._x, a._y, a._z) end
CFrame = {}
function CFrame.lookAt(at, target, up)
	up = up or v3(0, 1, 0)
	local look = target - at
	local lm = look.Magnitude
	if lm < 1e-9 then finding("cframe-lookat-degenerate", "lookAt with zero direction at %s", tostring(at)); return cfraw(at.X, at.Y, at.Z, IDENT) end
	local zx, zy, zz = -look.X / lm, -look.Y / lm, -look.Z / lm
	local xx, xy, xz = up.Y * zz - up.Z * zy, up.Z * zx - up.X * zz, up.X * zy - up.Y * zx
	local xm = math.sqrt(xx * xx + xy * xy + xz * xz)
	if xm < 1e-6 then
		finding("cframe-lookat-parallel-up", "lookAt direction parallel to up at %s", tostring(at))
		xx, xy, xz = 0 * zz - 0 * zy, 0 * zx - 1 * zz, 1 * zy - 0 * zx
		xm = math.sqrt(xx * xx + xy * xy + xz * xz)
	end
	xx, xy, xz = xx / xm, xy / xm, xz / xm
	local yx, yy, yz = zy * xz - zz * xy, zz * xx - zx * xz, zx * xy - zy * xx
	return cfraw(at.X, at.Y, at.Z, { xx, yx, zx, xy, yy, zy, xz, yz, zz })
end
function CFrame.new(x, y, z, ...)
	if x == nil then return cfraw(0, 0, 0, IDENT) end
	if getmetatable(x) == V3 then
		if y ~= nil then finding("cframe-new-lookat-deprecated", "CFrame.new(pos, lookAt) used"); return CFrame.lookAt(x, y) end
		return cfraw(x.X, x.Y, x.Z, IDENT)
	end
	if select("#", ...) > 0 then error("CFrame.new with rotation components is not modelled by the stub", 2) end
	if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then error("CFrame.new expects numbers, got " .. type(x) .. "," .. type(y) .. "," .. type(z), 2) end
	return cfraw(x, y, z, IDENT)
end
function CFrame.Angles(rx, ry, rz) return cfraw(0, 0, 0, mmul(mmul(rotX(rx or 0), rotY(ry or 0)), rotZ(rz or 0))) end
CFrame.fromEulerAnglesXYZ = CFrame.Angles
CFrame.identity = cfraw(0, 0, 0, IDENT)

-- ---------------------------------------------------------------- Region3, Color3, UDim2, RaycastParams
local R3 = {}
R3.__index = function(t, k)
	if k == "Size" then return v3(t._max.X - t._min.X, t._max.Y - t._min.Y, t._max.Z - t._min.Z)
	elseif k == "CFrame" then return CFrame.new((t._min.X + t._max.X) / 2, (t._min.Y + t._max.Y) / 2, (t._min.Z + t._max.Z) / 2)
	elseif k == "ExpandToGrid" then return function(r, res)
		local function fl(v) return math.floor(v / res) * res end
		local function ce(v) return math.ceil(v / res) * res end
		return Region3.new(v3(fl(r._min.X), fl(r._min.Y), fl(r._min.Z)), v3(ce(r._max.X), ce(r._max.Y), ce(r._max.Z)))
	end end
	error("Region3: " .. tostring(k) .. " is not a valid member", 2)
end
Region3 = { new = function(a, b)
	if getmetatable(a) ~= V3 or getmetatable(b) ~= V3 then error("Region3.new expects two Vector3", 2) end
	if a.X > b.X or a.Y > b.Y or a.Z > b.Z then finding("region3-inverted", "Region3.new min > max: (%s) .. (%s)", tostring(a), tostring(b)) end
	return setmetatable({ _min = a, _max = b }, R3)
end }

local C3 = {}; C3.__index = C3
C3.__tostring = function(c) return string.format("Color3(%.3f, %.3f, %.3f)", c.R, c.G, c.B) end
Color3 = {
	new = function(r, g, b) return setmetatable({ R = r or 0, G = g or 0, B = b or 0 }, C3) end,
	fromRGB = function(r, g, b)
		for _, v in ipairs({ r or 0, g or 0, b or 0 }) do
			if type(v) ~= "number" or v ~= v or v < 0 or v > 255 then finding("color3-out-of-range", "Color3.fromRGB(%s, %s, %s)", tostring(r), tostring(g), tostring(b)); break end
		end
		return setmetatable({ R = (r or 0) / 255, G = (g or 0) / 255, B = (b or 0) / 255 }, C3)
	end,
}
local UD2 = {}; UD2.__index = UD2
UDim2 = { new = function(a, b, c, d) return setmetatable({ X = { Scale = a or 0, Offset = b or 0 }, Y = { Scale = c or 0, Offset = d or 0 } }, UD2) end }
local RP = {}; RP.__index = RP
RaycastParams = { new = function() return setmetatable({ FilterDescendantsInstances = {}, FilterType = nil, IgnoreWater = false, RespectCanCollide = false }, RP) end }

-- ---------------------------------------------------------------- Enum (strict for the types the builder uses)
local ENUM_ITEMS = {
	Material = { "Plastic", "SmoothPlastic", "Neon", "Wood", "WoodPlanks", "Marble", "Slate", "Concrete", "Granite", "Brick",
		"Pebble", "Cobblestone", "Rock", "Sandstone", "Basalt", "CrackedLava", "Limestone", "Pavement", "CorrodedMetal",
		"DiamondPlate", "Foil", "Metal", "Grass", "LeafyGrass", "Sand", "Fabric", "Snow", "Mud", "Ground", "Asphalt", "Salt",
		"Ice", "Glass", "ForceField", "Air", "Water", "Cardboard", "Carpet", "CeramicTiles", "ClayRoofTiles", "RoofShingles",
		"Leather", "Plaster", "Rubber", "Glacier" },
	NormalId = { "Top", "Bottom", "Left", "Right", "Front", "Back" },
	PartType = { "Ball", "Block", "Cylinder", "Wedge", "CornerWedge" },
	SurfaceType = { "Smooth", "Glue", "Weld", "Studs", "Inlet", "Universal", "Hinge", "Motor", "SteppingMotor", "SmoothNoOutlines" },
	RaycastFilterType = { "Include", "Exclude", "Whitelist", "Blacklist" },
	ModelStreamingMode = { "Default", "Atomic", "Persistent", "PersistentPerPlayer", "Nonatomic" },
	StreamingIntegrityMode = { "Default", "Disabled", "MinimumRadiusPause", "PauseOutsideLoadedArea" },
	SurfaceGuiSizingMode = { "FixedSize", "PixelsPerStud" },
	Font = { "Legacy", "Arial", "ArialBold", "SourceSans", "SourceSansBold", "SourceSansSemibold", "SourceSansLight",
		"SourceSansItalic", "Bodoni", "Garamond", "Cartoon", "Code", "Highway", "SciFi", "Arcade", "Fantasy", "Antique",
		"Gotham", "GothamMedium", "GothamBold", "GothamBlack", "AmaticSC", "Bangers", "Creepster", "DenkOne", "Fondamento",
		"FredokaOne", "GrenzeGotisch", "IndieFlower", "JosefinSans", "Jura", "Kalam", "LuckiestGuy", "Merriweather",
		"Michroma", "Nunito", "Oswald", "PatrickHand", "PermanentMarker", "Roboto", "RobotoCondensed", "RobotoMono",
		"Sarpanch", "SpecialElite", "TitilliumWeb", "Ubuntu", "BuilderSans", "BuilderSansMedium", "BuilderSansBold",
		"BuilderSansExtraBold", "Unknown" },
}
local TERRAIN_MATERIAL = {}
for _, n in ipairs({ "Air", "Water", "Grass", "Slate", "Concrete", "Brick", "Sand", "WoodPlanks", "Rock", "Glacier", "Snow",
	"Sandstone", "Mud", "Basalt", "Ground", "CrackedLava", "Asphalt", "Cobblestone", "Ice", "LeafyGrass", "Salt", "Limestone",
	"Pavement" }) do TERRAIN_MATERIAL[n] = true end
local ENUMITEM_MT = { __tostring = function(i) return "Enum." .. i.EnumType._name .. "." .. i.Name end }
ENUMITEM_MT.__index = ENUMITEM_MT
local ENUM_CACHE, ENUM_OPEN = {}, {}
Enum = setmetatable({}, { __index = function(_, enumType)
	local et = ENUM_CACHE[enumType]
	if et then return et end
	local list = ENUM_ITEMS[enumType]
	if not list then
		finding("unknown-enum-type", "Enum.%s is not in the stub's list (may still exist in Roblox)", tostring(enumType))
		list = {}; ENUM_ITEMS[enumType] = list; ENUM_OPEN[enumType] = true
	end
	local set = {}
	for i, n in ipairs(list) do set[n] = i end
	et = setmetatable({ _name = enumType }, {
		__index = function(t, name)
			local v = set[name]
			if not v then
				if ENUM_OPEN[enumType] then v = #list + 1; list[v] = name; set[name] = v
				else
					finding("invalid-enum-item", "Enum.%s.%s is not a valid EnumItem", tostring(enumType), tostring(name))
					error(tostring(name) .. " is not a valid EnumItem", 2)
				end
			end
			local item = setmetatable({ Name = name, Value = v, EnumType = t }, ENUMITEM_MT)
			rawset(t, name, item)
			return item
		end,
		__tostring = function() return "Enum." .. enumType end,
	})
	ENUM_CACHE[enumType] = et
	return et
end })

-- ---------------------------------------------------------------- Instances
local CLASS_PARENT = {
	Part = "FormFactorPart", FormFactorPart = "BasePart", WedgePart = "FormFactorPart", CornerWedgePart = "BasePart",
	TrussPart = "BasePart", SpawnLocation = "Part", MeshPart = "TriangleMeshPart", TriangleMeshPart = "BasePart",
	Terrain = "BasePart", BasePart = "PVInstance", Model = "PVInstance", PVInstance = "Instance", Folder = "Instance",
	Script = "BaseScript", LocalScript = "BaseScript", BaseScript = "LuaSourceContainer", ModuleScript = "LuaSourceContainer",
	LuaSourceContainer = "Instance", SurfaceGui = "SurfaceGuiBase", SurfaceGuiBase = "LayerCollector",
	LayerCollector = "GuiBase2d", GuiBase2d = "GuiBase", GuiBase = "Instance", TextLabel = "GuiLabel", GuiLabel = "GuiObject",
	GuiObject = "GuiBase2d", Frame = "GuiObject", StringValue = "ValueBase", NumberValue = "ValueBase", BoolValue = "ValueBase",
	ValueBase = "Instance", Atmosphere = "Instance", Workspace = "WorldRoot", WorldRoot = "Model", Lighting = "Instance",
	ReplicatedStorage = "Instance", StarterPlayer = "Instance", StarterCharacterScripts = "StarterPlayerScripts",
	StarterPlayerScripts = "Instance", HttpService = "Instance", DataModel = "ServiceProvider", ServiceProvider = "Instance",
	Attachment = "Instance", PointLight = "Light", SpotLight = "Light", Light = "Instance", Players = "Instance",
	RunService = "Instance", CollectionService = "Instance", PathfindingService = "Instance",
}
local CREATABLE = { Part = true, WedgePart = true, CornerWedgePart = true, TrussPart = true, SpawnLocation = true, Model = true,
	Folder = true, Script = true, LocalScript = true, ModuleScript = true, StringValue = true, NumberValue = true, BoolValue = true,
	SurfaceGui = true, TextLabel = true, Frame = true, Atmosphere = true, MeshPart = true, Attachment = true, PointLight = true,
	SpotLight = true }
local PROPS = {
	Instance = { Name = true, Parent = true, ClassName = true, Archivable = true },
	BasePart = { Anchored = true, CanCollide = true, CanTouch = true, CanQuery = true, CastShadow = true, CFrame = true,
		Position = true, Orientation = true, Rotation = true, Size = true, Material = true, MaterialVariant = true, Color = true,
		BrickColor = true, Transparency = true, Reflectance = true, TopSurface = true, BottomSurface = true, LeftSurface = true,
		RightSurface = true, FrontSurface = true, BackSurface = true, Massless = true, Locked = true, CollisionGroup = true,
		PivotOffset = true, AssemblyLinearVelocity = true, Mass = true, EnableFluidForces = true },
	Part = { Shape = true }, TrussPart = { Style = true },
	SpawnLocation = { Enabled = true, Neutral = true, TeamColor = true, Duration = true, AllowTeamChangeOnTouch = true },
	Model = { PrimaryPart = true, ModelStreamingMode = true, WorldPivot = true, LevelOfDetail = true },
	LuaSourceContainer = { Source = true }, BaseScript = { Enabled = true, Disabled = true, RunContext = true },
	StringValue = { Value = true }, NumberValue = { Value = true }, BoolValue = { Value = true },
	SurfaceGui = { Face = true, Active = true, AlwaysOnTop = true, SizingMode = true, PixelsPerStud = true, CanvasSize = true,
		Adornee = true, Enabled = true, LightInfluence = true, Brightness = true, ZOffset = true, ResetOnSpawn = true,
		ClipsDescendants = true, MaxDistance = true },
	GuiObject = { Size = true, Position = true, AnchorPoint = true, BackgroundTransparency = true, BackgroundColor3 = true,
		BorderSizePixel = true, BorderColor3 = true, Visible = true, ZIndex = true, LayoutOrder = true, AutomaticSize = true,
		Active = true, ClipsDescendants = true, Rotation = true },
	TextLabel = { TextScaled = true, TextWrapped = true, Font = true, FontFace = true, TextColor3 = true, Text = true,
		TextSize = true, TextXAlignment = true, TextYAlignment = true, RichText = true, TextStrokeTransparency = true,
		TextStrokeColor3 = true, TextTransparency = true, LineHeight = true, MaxVisibleGraphemes = true },
	Atmosphere = { Density = true, Offset = true, Color = true, Decay = true, Glare = true, Haze = true },
	Lighting = { ClockTime = true, TimeOfDay = true, Brightness = true, FogStart = true, FogEnd = true, FogColor = true,
		Ambient = true, OutdoorAmbient = true, GlobalShadows = true, EnvironmentDiffuseScale = true,
		EnvironmentSpecularScale = true, ShadowSoftness = true, ExposureCompensation = true, Technology = true,
		ColorShift_Top = true, ColorShift_Bottom = true, GeographicLatitude = true },
	Workspace = { StreamingEnabled = true, StreamingTargetRadius = true, StreamingMinRadius = true,
		StreamingIntegrityMode = true, Gravity = true, CurrentCamera = true, Terrain = true, FallenPartsDestroyHeight = true,
		ModelStreamingBehavior = true, StreamOutBehavior = true, AirDensity = true, GlobalWind = true },
	Terrain = { WaterColor = true, WaterTransparency = true, WaterWaveSize = true, WaterWaveSpeed = true,
		WaterReflectance = true, Decoration = true, MaxExtents = true },
	DataModel = { PlaceId = true, GameId = true, JobId = true, CreatorId = true, PlaceVersion = true, Workspace = true },
}
local DEFAULTS = { Ambient = Color3.new(0.5, 0.5, 0.5), Anchored = false, CanCollide = true, Transparency = 0,
	StreamingEnabled = false, ClockTime = 14, Brightness = 1, FogStart = 0, FogEnd = 100000, PixelsPerStud = 50,
	Archivable = true, Enabled = true }

local function isA(class, want)
	local c, g = class, 0
	while c do
		if c == want then return true end
		c = CLASS_PARENT[c]; g += 1
		if g > 24 then break end
	end
	return false
end
local function propAllowed(class, k)
	local c = class
	while c do
		local p = PROPS[c]
		if p and p[k] then return true end
		c = CLASS_PARENT[c]
	end
	return false
end

local INST = {}
local METHODS = {}
local function mk(class, name)
	local t = { _class = class, _name = name or class, _parent = nil, _children = {}, _props = {}, _attrs = {}, _dead = false }
	return setmetatable(t, INST)
end
local function isInst(v) return type(v) == "table" and getmetatable(v) == INST end
local function fullName(t)
	local parts, n = {}, t
	local g = 0
	while n and g < 64 do parts[#parts + 1] = n._name; n = n._parent; g += 1 end
	local out = {}
	for i = #parts, 1, -1 do out[#out + 1] = parts[i] end
	return table.concat(out, ".")
end
local function setParent(t, v)
	if t._dead then
		finding("parent-of-destroyed", "%s (destroyed) reparented", t._name)
		error("The Parent property of " .. t._name .. " is locked, current parent: NULL, new parent " .. tostring(v and v._name), 3)
	end
	if v ~= nil and not isInst(v) then error("invalid argument to Parent (Instance expected, got " .. type(v) .. ")", 3) end
	if v == t then error("Attempt to set " .. t._name .. " as its own parent", 3) end
	if v ~= nil then
		local p = v
		local g = 0
		while p and g < 64 do
			if p == t then error("Attempt to set parent of " .. t._name .. " to " .. v._name .. " would result in circular reference", 3) end
			p = p._parent; g += 1
		end
	end
	local old = t._parent
	if old == v then return end
	if old then
		for i, c in ipairs(old._children) do if c == t then table.remove(old._children, i); break end end
	end
	t._parent = v
	if v then v._children[#v._children + 1] = t end
end

local function validateProp(t, k, v)
	local cls = t._class
	if k == "Size" and isA(cls, "BasePart") then
		if getmetatable(v) ~= V3 then error("Size must be a Vector3", 3) end
		for _, comp in ipairs({ v.X, v.Y, v.Z }) do
			if comp > 2048 then finding("part-size-over-2048", "%s.Size = %s (Roblox clamps to 2048)", fullName(t), tostring(v)); break end
			if comp < 0.001 then finding("part-size-under-0.001", "%s.Size = %s", fullName(t), tostring(v)); break end
		end
		if cls == "TrussPart" then
			if v.X ~= 2 or v.Z ~= 2 or v.Y % 2 ~= 0 or v.Y < 2 then finding("truss-size-not-2x2n", "%s.Size = %s (TrussPart wants 2 x 2n x 2)", fullName(t), tostring(v)) end
		end
	elseif k == "CFrame" then
		if getmetatable(v) ~= CF then error("CFrame must be a CFrame", 3) end
	elseif k == "Position" then
		if getmetatable(v) ~= V3 then error("Position must be a Vector3", 3) end
	elseif k == "Material" then
		if getmetatable(v) ~= ENUMITEM_MT or v.EnumType ~= Enum.Material then error("Material must be an Enum.Material item", 3) end
	elseif k == "Color" or k == "TextColor3" or k == "BackgroundColor3" then
		if getmetatable(v) ~= C3 then error(k .. " must be a Color3", 3) end
	elseif k == "Shape" then
		if getmetatable(v) ~= ENUMITEM_MT or v.EnumType ~= Enum.PartType then error("Shape must be an Enum.PartType item", 3) end
		if cls ~= "Part" and cls ~= "SpawnLocation" then finding("shape-on-non-part", "%s (%s).Shape set", fullName(t), cls) end
	elseif k == "TopSurface" or k == "BottomSurface" then
		if getmetatable(v) ~= ENUMITEM_MT or v.EnumType ~= Enum.SurfaceType then error(k .. " must be an Enum.SurfaceType item", 3) end
	elseif k == "Anchored" or k == "CanCollide" or k == "Active" or k == "AlwaysOnTop" or k == "TextScaled" or k == "TextWrapped" or k == "StreamingEnabled" then
		if type(v) ~= "boolean" then error(k .. " must be a boolean", 3) end
	elseif k == "PrimaryPart" then
		if v ~= nil then
			if not isInst(v) or not isA(v._class, "BasePart") then error("PrimaryPart must be a BasePart", 3) end
			if not METHODS.IsDescendantOf(v, t) then finding("primarypart-not-descendant", "%s.PrimaryPart = %s is not a descendant", fullName(t), fullName(v)) end
		end
	elseif k == "Source" or k == "Text" or k == "Value" then
		if cls == "StringValue" or k ~= "Value" then if type(v) ~= "string" then error(k .. " must be a string", 3) end end
		if k == "Text" and #v > 16384 then finding("text-too-long", "%s.Text has %d bytes", fullName(t), #v) end
	elseif k == "Face" then
		if getmetatable(v) ~= ENUMITEM_MT or v.EnumType ~= Enum.NormalId then error("Face must be an Enum.NormalId item", 3) end
	elseif k == "Font" then
		if getmetatable(v) ~= ENUMITEM_MT or v.EnumType ~= Enum.Font then error("Font must be an Enum.Font item", 3) end
	elseif k == "SizingMode" then
		if getmetatable(v) ~= ENUMITEM_MT or v.EnumType ~= Enum.SurfaceGuiSizingMode then error("SizingMode must be an Enum.SurfaceGuiSizingMode item", 3) end
	elseif k == "ModelStreamingMode" then
		if getmetatable(v) ~= ENUMITEM_MT or v.EnumType ~= Enum.ModelStreamingMode then error("ModelStreamingMode must be an Enum.ModelStreamingMode item", 3) end
	elseif k == "StreamingIntegrityMode" then
		if getmetatable(v) ~= ENUMITEM_MT or v.EnumType ~= Enum.StreamingIntegrityMode then error("StreamingIntegrityMode must be an Enum.StreamingIntegrityMode item", 3) end
	elseif k == "ClockTime" or k == "Brightness" or k == "FogStart" or k == "FogEnd" or k == "Density" or k == "PixelsPerStud" or k == "StreamingTargetRadius" or k == "Transparency" then
		if type(v) ~= "number" or v ~= v then error(k .. " must be a number", 3) end
		if k == "ClockTime" and (v < 0 or v >= 24) then finding("clocktime-range", "Lighting.ClockTime = %s", tostring(v)) end
		if k == "Density" and (v < 0 or v > 1) then finding("atmosphere-density-range", "Atmosphere.Density = %s", tostring(v)) end
		if k == "StreamingTargetRadius" and (v < 64 or v > 1024) then finding("streaming-radius-range", "StreamingTargetRadius = %s (Studio accepts 64..1024)", tostring(v)) end
	end
end

INST.__index = function(t, k)
	if type(k) == "string" and string.sub(k, 1, 1) == "_" then return nil end
	local m = METHODS[k]
	if m then return m end
	local im = rawget(t, "_methods")
	if im and im[k] then return im[k] end
	if k == "Name" then return t._name elseif k == "Parent" then return t._parent elseif k == "ClassName" then return t._class end
	local v = t._props[k]
	if v ~= nil then return v end
	if k == "Position" and isA(t._class, "BasePart") then
		local cf = t._props.CFrame
		return cf and cf.Position or v3(0, 0, 0)
	end
	local c = METHODS.FindFirstChild(t, k)
	if c then return c end
	if propAllowed(t._class, k) then
		local d = DEFAULTS[k]
		if d ~= nil then return d end
		if k == "Size" then return v3(4, 1, 2) elseif k == "CFrame" then return CFrame.new() end
		return nil
	end
	finding("invalid-member-read", "%s.%s (%s is not a valid member of %s)", fullName(t), tostring(k), tostring(k), t._class)
	error(tostring(k) .. " is not a valid member of " .. t._class .. " \"" .. fullName(t) .. "\"", 2)
end
INST.__newindex = function(t, k, v)
	if type(k) == "string" and string.sub(k, 1, 1) == "_" then rawset(t, k, v); return end
	if k == "Name" then
		if type(v) ~= "string" then error("Name must be a string", 2) end
		rawset(t, "_name", v); return
	elseif k == "Parent" then setParent(t, v); return
	elseif k == "ClassName" then error("ClassName is read-only", 2)
	end
	if not propAllowed(t._class, k) then
		finding("invalid-property-write", "%s.%s = %s (%s is not a valid member of %s)", fullName(t), tostring(k), tostring(v), tostring(k), t._class)
		error(tostring(k) .. " is not a valid member of " .. t._class .. " \"" .. fullName(t) .. "\"", 2)
	end
	validateProp(t, k, v)
	if k == "Position" then
		local cf = t._props.CFrame or CFrame.new()
		t._props.CFrame = cfraw(v.X, v.Y, v.Z, cf._m)
		return
	end
	t._props[k] = v
end
INST.__tostring = function(t) return t._name end

function METHODS.IsA(t, cls) return isA(t._class, cls) end
function METHODS.FindFirstChild(t, name, recursive)
	for _, c in ipairs(t._children) do if c._name == name then return c end end
	if recursive then
		for _, c in ipairs(t._children) do local r = METHODS.FindFirstChild(c, name, true); if r then return r end end
	end
	return nil
end
function METHODS.WaitForChild(t, name, timeout)
	local c = METHODS.FindFirstChild(t, name)
	if not c then finding("waitforchild-miss", "%s:WaitForChild(%s) would hang or time out", fullName(t), tostring(name)) end
	return c
end
function METHODS.FindFirstChildOfClass(t, cls)
	for _, c in ipairs(t._children) do if c._class == cls then return c end end
	return nil
end
function METHODS.FindFirstChildWhichIsA(t, cls, recursive)
	for _, c in ipairs(t._children) do if isA(c._class, cls) then return c end end
	if recursive then
		for _, c in ipairs(t._children) do local r = METHODS.FindFirstChildWhichIsA(c, cls, true); if r then return r end end
	end
	return nil
end
function METHODS.GetChildren(t) return table.clone(t._children) end
function METHODS.GetDescendants(t)
	local out = {}
	local function walk(n) for _, c in ipairs(n._children) do out[#out + 1] = c; walk(c) end end
	walk(t)
	return out
end
function METHODS.IsDescendantOf(t, a)
	local p, g = t._parent, 0
	while p and g < 64 do if p == a then return true end; p = p._parent; g += 1 end
	return false
end
function METHODS.Destroy(t)
	if t._dead then return end
	setParent(t, nil)
	t._dead = true
	stat("instances-destroyed")
	for _, c in ipairs(table.clone(t._children)) do METHODS.Destroy(c) end
end
function METHODS.ClearAllChildren(t) for _, c in ipairs(table.clone(t._children)) do METHODS.Destroy(c) end end
function METHODS.GetFullName(t) return fullName(t) end
function METHODS.SetAttribute(t, name, v)
	if type(name) ~= "string" then error("attribute name must be a string", 2) end
	if #name > 100 or name:sub(1, 3) == "RBX" or not name:match("^[%w_%.%-/]+$") then
		finding("attribute-name-invalid", "%s:SetAttribute(%q)", fullName(t), name)
		error("Attribute name \"" .. name .. "\" is invalid", 2)
	end
	local ty = type(v)
	if ty == "table" then
		local mt = getmetatable(v)
		if not (mt == V3 or mt == C3 or mt == UD2 or mt == CF or mt == ENUMITEM_MT) then
			finding("attribute-value-type", "%s:SetAttribute(%s) with a plain table", fullName(t), name)
			error("Attribute value type table is not supported", 2)
		end
	elseif ty ~= "string" and ty ~= "number" and ty ~= "boolean" and ty ~= "nil" then
		finding("attribute-value-type", "%s:SetAttribute(%s) with %s", fullName(t), name, ty)
		error("Attribute value type " .. ty .. " is not supported", 2)
	end
	if ty == "number" and (v ~= v or math.abs(v) == math.huge) then finding("attribute-nan", "%s:SetAttribute(%s) = %s", fullName(t), name, tostring(v)) end
	t._attrs[name] = v
	stat("attributes-set")
end
function METHODS.GetAttribute(t, name) return t._attrs[name] end
function METHODS.GetAttributes(t) return table.clone(t._attrs) end

Instance = { new = function(class, parent)
	if type(class) ~= "string" or not CREATABLE[class] then
		finding("instance-new-invalid", "Instance.new(%s)", tostring(class))
		error("Unable to create an Instance of type \"" .. tostring(class) .. "\"", 2)
	end
	local t = mk(class, class)
	stat("instances-created"); stat("new:" .. class)
	if parent ~= nil then setParent(t, parent) end
	return t
end }

-- ---------------------------------------------------------------- JSON
local function jsonDecode(s)
	if type(s) ~= "string" then error("JSONDecode expects a string", 2) end
	local pos, len = 1, #s
	local byte, sub, find = string.byte, string.sub, string.find
	local function skip() local _, e = find(s, "^[ \t\r\n]*", pos); pos = e + 1 end
	local function err(msg) error(string.format("JSONDecode: %s at position %d (near %q)", msg, pos, sub(s, pos, pos + 24)), 0) end
	local parseValue
	local function parseString()
		local out, i = {}, pos + 1
		while true do
			local q = find(s, '["\\]', i)
			if not q then err("unterminated string") end
			out[#out + 1] = sub(s, i, q - 1)
			if byte(s, q) == 34 then pos = q + 1; break end
			local e = byte(s, q + 1)
			if e == 110 then out[#out + 1] = "\n"; i = q + 2
			elseif e == 116 then out[#out + 1] = "\t"; i = q + 2
			elseif e == 114 then out[#out + 1] = "\r"; i = q + 2
			elseif e == 98 then out[#out + 1] = "\b"; i = q + 2
			elseif e == 102 then out[#out + 1] = "\f"; i = q + 2
			elseif e == 34 then out[#out + 1] = "\""; i = q + 2
			elseif e == 92 then out[#out + 1] = "\\"; i = q + 2
			elseif e == 47 then out[#out + 1] = "/"; i = q + 2
			elseif e == 117 then
				local cp = tonumber(sub(s, q + 2, q + 5), 16)
				if not cp then pos = q; err("bad \\u escape") end
				i = q + 6
				if cp >= 0xD800 and cp <= 0xDBFF and sub(s, i, i + 1) == "\\u" then
					local lo = tonumber(sub(s, i + 2, i + 5), 16)
					if lo and lo >= 0xDC00 and lo <= 0xDFFF then cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00); i += 6 end
				end
				out[#out + 1] = utf8.char(cp)
			else pos = q; err("bad escape") end
		end
		return table.concat(out)
	end
	local function parseNumber()
		local _, e, num = find(s, "^(-?%d+%.?%d*[eE]?[-+]?%d*)", pos)
		if not e then err("bad number") end
		pos = e + 1
		local n = tonumber(num)
		if not n then err("bad number " .. num) end
		return n
	end
	function parseValue()
		skip()
		local c = byte(s, pos)
		if c == 123 then
			pos += 1
			local obj = {}
			skip()
			if byte(s, pos) == 125 then pos += 1; return obj end
			while true do
				skip()
				if byte(s, pos) ~= 34 then err("expected string key") end
				local k = parseString()
				skip()
				if byte(s, pos) ~= 58 then err("expected ':'") end
				pos += 1
				obj[k] = parseValue()
				skip()
				local d = byte(s, pos)
				if d == 44 then pos += 1 elseif d == 125 then pos += 1; return obj else err("expected ',' or '}'") end
			end
		elseif c == 91 then
			pos += 1
			local arr, n = {}, 0
			skip()
			if byte(s, pos) == 93 then pos += 1; return arr end
			while true do
				n += 1
				arr[n] = parseValue()
				skip()
				local d = byte(s, pos)
				if d == 44 then pos += 1 elseif d == 93 then pos += 1; return arr else err("expected ',' or ']'") end
			end
		elseif c == 34 then return parseString()
		elseif c == 116 then if sub(s, pos, pos + 3) == "true" then pos += 4; return true end; err("bad literal")
		elseif c == 102 then if sub(s, pos, pos + 4) == "false" then pos += 5; return false end; err("bad literal")
		elseif c == 110 then if sub(s, pos, pos + 3) == "null" then pos += 4; return nil end; err("bad literal")
		elseif c == 45 or (c and c >= 48 and c <= 57) then return parseNumber()
		end
		err("unexpected character")
	end
	local v = parseValue()
	skip()
	if pos <= len then err("trailing characters") end
	return v
end
H.jsonDecode = jsonDecode

-- ---------------------------------------------------------------- require (ModuleScripts compiled by the generator)
local MODULE_CACHE = {}
require = function(inst)
	if not isInst(inst) or not isA(inst._class, "ModuleScript") then error("Attempted to call require with invalid argument(s).", 2) end
	local cached = MODULE_CACHE[inst]
	if cached ~= nil then return cached end
	local f = __MODULE_FUNCS[inst._name]
	if not f then error("harness: no compiled module for ModuleScript '" .. inst._name .. "'", 2) end
	local want = __MODULE_SRCLEN[inst._name]
	local src = inst._props.Source
	if type(src) ~= "string" or #src ~= want then
		finding("module-source-mismatch", "%s.Source has %s bytes, generator compiled %s", fullName(inst), tostring(src and #src), tostring(want))
	end
	stat("require")
	local r = f(inst)
	if r == nil then error("Module code did not return exactly one value", 2) end
	MODULE_CACHE[inst] = r
	return r
end

-- ---------------------------------------------------------------- Terrain voxel column store
local VOX = 4
local SX0, SX1, SZ0, SZ1 = -2048, 8192, -4096, 4096
if type(__STORE) == "table" then SX0, SX1, SZ0, SZ1 = __STORE[1], __STORE[2], __STORE[3], __STORE[4] end
local NCX, NCZ = (SX1 - SX0) // VOX, (SZ1 - SZ0) // VOX
local TOP = buffer.create(NCX * NCZ * 4)
local BOT = buffer.create(NCX * NCZ * 4)
for i = 0, NCX * NCZ - 1 do buffer.writef32(TOP, i * 4, -1e9); buffer.writef32(BOT, i * 4, 1e9) end
local function colIndex(x, z)
	local cx = math.floor((x - SX0) / VOX)
	local cz = math.floor((z - SZ0) / VOX)
	if cx < 0 or cx >= NCX or cz < 0 or cz >= NCZ then return nil end
	return (cx * NCZ + cz) * 4
end
function H.surfaceAt(x, z)
	local ci = colIndex(x, z)
	if not ci then return nil end
	local t = buffer.readf32(TOP, ci)
	if t < -1e8 then return nil end
	return t, buffer.readf32(BOT, ci)
end

-- vertical extent (world y range) of an oriented box, or a wedge (volume under the plane rising
-- from the local -Z edge to the local +Z face), along the vertical line through (x, z)
local function solidInterval(cf, size, wedge, x, z)
	local ox, oy, oz = mtvec(cf._m, x - cf._x, 0 - cf._y, z - cf._z)
	local dx, dy, dz = mtvec(cf._m, 0, 1, 0)
	local t0, t1 = -math.huge, math.huge
	local o = { ox, oy, oz }
	local d = { dx, dy, dz }
	local hs = { size.X / 2, size.Y / 2, size.Z / 2 }
	for a = 1, 3 do
		if math.abs(d[a]) < 1e-9 then
			if math.abs(o[a]) > hs[a] then return nil end
		else
			local ta = (-hs[a] - o[a]) / d[a]
			local tb = (hs[a] - o[a]) / d[a]
			if ta > tb then ta, tb = tb, ta end
			if ta > t0 then t0 = ta end
			if tb < t1 then t1 = tb end
			if t0 > t1 then return nil end
		end
	end
	if wedge then
		-- inside the wedge: ly <= (hy/hz) * lz   (zero height at lz = -hz, full at lz = +hz)
		local k = hs[2] / hs[3]
		local a = dy - k * dz
		local rhs = k * oz - oy
		if math.abs(a) < 1e-9 then
			if rhs < 0 then return nil end
		elseif a > 0 then
			if rhs / a < t1 then t1 = rhs / a end
		else
			if rhs / a > t0 then t0 = rhs / a end
		end
		if t0 > t1 then return nil end
	end
	return t0, t1
end
local function carveInterval(c, x, z) return solidInterval(c.cf, c.size, c.wedge, x, z) end
-- a Roblox cylinder part: axis along local X, radius = Size.Y / 2 (Size.Z is ignored beyond the
-- bounding box). Along a vertical line: |lx| <= h/2 and ly^2 + lz^2 <= r^2.
local function cylinderInterval(cf, size, x, z)
	local ox, oy, oz = mtvec(cf._m, x - cf._x, 0 - cf._y, z - cf._z)
	local dx, dy, dz = mtvec(cf._m, 0, 1, 0)
	local t0, t1 = -math.huge, math.huge
	local hx = size.X / 2
	if math.abs(dx) < 1e-9 then
		if math.abs(ox) > hx then return nil end
	else
		local ta, tb = (-hx - ox) / dx, (hx - ox) / dx
		if ta > tb then ta, tb = tb, ta end
		t0, t1 = math.max(t0, ta), math.min(t1, tb)
		if t0 > t1 then return nil end
	end
	local r = math.min(size.Y, size.Z) / 2
	local A = dy * dy + dz * dz
	local B = 2 * (oy * dy + oz * dz)
	local C = oy * oy + oz * oz - r * r
	if A < 1e-12 then
		if C > 0 then return nil end
	else
		local disc = B * B - 4 * A * C
		if disc < 0 then return nil end
		local sq = math.sqrt(disc)
		local ta, tb = (-B - sq) / (2 * A), (-B + sq) / (2 * A)
		t0, t1 = math.max(t0, ta), math.min(t1, tb)
		if t0 > t1 then return nil end
	end
	return t0, t1
end

local TERRAIN_METHODS = {}
function TERRAIN_METHODS.WriteVoxels(self, region, res, mats, occs)
	stat("WriteVoxels-calls")
	if getmetatable(region) ~= R3 then error("WriteVoxels: region must be a Region3", 2) end
	if res ~= 4 then error("WriteVoxels: resolution must be 4", 2) end
	local mn, mx = region._min, region._max
	for _, v in ipairs({ mn.X, mn.Y, mn.Z, mx.X, mx.Y, mx.Z }) do
		if v % 4 ~= 0 then error("WriteVoxels: region is not aligned to the 4-stud grid (" .. tostring(mn) .. " .. " .. tostring(mx) .. ")", 2) end
	end
	local nx, ny, nz = (mx.X - mn.X) // 4, (mx.Y - mn.Y) // 4, (mx.Z - mn.Z) // 4
	if nx < 1 or ny < 1 or nz < 1 then error("WriteVoxels: empty region", 2) end
	if nx * ny * nz > 4194304 then error("WriteVoxels: region has " .. nx * ny * nz .. " voxels, over the 4194304 cap", 2) end
	if type(mats) ~= "table" or type(occs) ~= "table" or #mats ~= nx or #occs ~= nx then
		error(string.format("WriteVoxels: materials/occupancy X size %s/%s, region wants %d", tostring(type(mats) == "table" and #mats), tostring(type(occs) == "table" and #occs), nx), 2)
	end
	for ix = 1, nx do
		local mcol, ocol = mats[ix], occs[ix]
		if type(mcol) ~= "table" or type(ocol) ~= "table" or #mcol ~= ny or #ocol ~= ny then
			error(string.format("WriteVoxels: Y size mismatch at ix %d (%s/%s vs %d)", ix, tostring(type(mcol) == "table" and #mcol), tostring(type(ocol) == "table" and #ocol), ny), 2)
		end
		for iy = 1, ny do
			local mrow, orow = mcol[iy], ocol[iy]
			if type(mrow) ~= "table" or type(orow) ~= "table" or #mrow ~= nz or #orow ~= nz then
				error(string.format("WriteVoxels: Z size mismatch at ix %d iy %d (%s/%s vs %d)", ix, iy, tostring(type(mrow) == "table" and #mrow), tostring(type(orow) == "table" and #orow), nz), 2)
			end
		end
	end
	local solid, water = 0, 0
	local MAT = Enum.Material
	for ix = 1, nx do
		local mcol, ocol = mats[ix], occs[ix]
		local wx = mn.X + (ix - 0.5) * 4
		for iz = 1, nz do
			local wz = mn.Z + (iz - 0.5) * 4
			local top, bot = -1e9, 1e9
			local nsolid, firstSolid, lastSolid = 0, nil, nil
			for iy = 1, ny do
				local m, o = mcol[iy][iz], ocol[iy][iz]
				if getmetatable(m) ~= ENUMITEM_MT or m.EnumType ~= MAT then error("WriteVoxels: material entry is not an Enum.Material item", 2) end
				if not TERRAIN_MATERIAL[m.Name] then
					finding("non-terrain-material", "WriteVoxels with Enum.Material.%s", m.Name)
					error("WriteVoxels: " .. m.Name .. " is not a terrain material", 2)
				end
				if type(o) ~= "number" or o ~= o or o < 0 or o > 1 then error("WriteVoxels: occupancy must be a number in 0..1 (got " .. tostring(o) .. ")", 2) end
				local vb = mn.Y + (iy - 1) * 4
				if o > 0 then
					if m.Name == "Water" then water += 1
					elseif m.Name == "Air" then finding("air-with-occupancy", "Air voxel with occupancy %.2f at (%d, %d, %d)", o, wx, vb, wz)
					else
						solid += 1
						nsolid += 1
						if not firstSolid then firstSolid = iy end
						lastSolid = iy
						local t = vb + o * 4
						if t > top then top = t end
						if vb < bot then bot = vb end
					end
				end
			end
			if nsolid > 0 and (lastSolid - firstSolid + 1) ~= nsolid then finding("column-air-gap", "solid column at (%d, %d) has an air gap inside the written slab", wx, wz) end
			local ci = colIndex(wx, wz)
			if ci then
				if top > buffer.readf32(TOP, ci) then buffer.writef32(TOP, ci, top) end
				if bot < buffer.readf32(BOT, ci) then buffer.writef32(BOT, ci, bot) end
			else
				finding("voxel-outside-store", "column (%d, %d) is outside the stub's store", wx, wz)
			end
		end
	end
	H.cells += solid + water
	stat("voxels-solid", solid); stat("voxels-water", water)
end
function TERRAIN_METHODS.FillBlock(self, cf, size, material)
	stat("FillBlock-calls")
	if getmetatable(cf) ~= CF or getmetatable(size) ~= V3 then error("FillBlock: expects (CFrame, Vector3, Enum.Material)", 2) end
	if getmetatable(material) ~= ENUMITEM_MT or material.EnumType ~= Enum.Material then error("FillBlock: material must be an Enum.Material item", 2) end
	if material.Name ~= "Air" then finding("fillblock-solid", "FillBlock with %s (the stub only models Air carves)", material.Name) end
	H.carves[#H.carves + 1] = { cf = cf, size = size, name = material.Name }
end
function TERRAIN_METHODS.FillWedge(self, cf, size, material)
	stat("FillWedge-calls")
	if getmetatable(cf) ~= CF or getmetatable(size) ~= V3 then error("FillWedge: expects (CFrame, Vector3, Enum.Material)", 2) end
	if getmetatable(material) ~= ENUMITEM_MT or material.EnumType ~= Enum.Material then error("FillWedge: material must be an Enum.Material item", 2) end
	if material.Name ~= "Air" then finding("fillwedge-solid", "FillWedge with %s (the stub only models Air carves)", material.Name) end
	H.carves[#H.carves + 1] = { cf = cf, size = size, name = material.Name, wedge = true }
end
function TERRAIN_METHODS.CountCells(self) return H.cells end
function TERRAIN_METHODS.Clear(self) finding("terrain-clear-called", "Terrain:Clear() was called"); error("Terrain:Clear() is forbidden in this harness", 2) end

local TERRAIN
-- terrain-only hit of a downward ray from (x, y0, z): the written column, minus the carves
local function terrainHitY(x, z, y0, depth, quiet)
	local ci = colIndex(x, z)
	if not ci then stat("ray-miss-outside-store"); return nil end
	local top, bot = buffer.readf32(TOP, ci), buffer.readf32(BOT, ci)
	if top < -1e8 then stat("ray-miss-no-terrain"); return nil end
	local ivs
	for _, c in ipairs(H.carves) do
		local a, b = carveInterval(c, x, z)
		if a then ivs = ivs or {}; ivs[#ivs + 1] = { a, b } end
	end
	local function inCarve(y)
		if not ivs then return nil end
		for _, iv in ipairs(ivs) do if y > iv[1] and y < iv[2] then return iv end end
		return nil
	end
	local y = y0
	if y < bot then stat("ray-miss-below-shell"); return nil end
	if y > top then y = top end
	local hit
	for _ = 1, 64 do
		local iv = inCarve(y)
		if iv then
			y = iv[1]
			if y < bot then break end
		else
			if y == y0 and y0 < top then
				if not quiet then stat("ray-start-inside-solid") end
				return nil
			end
			hit = y
			break
		end
	end
	if not hit then stat("ray-miss-carved-through"); return nil end
	if y0 - hit > depth then stat("ray-miss-depth"); return nil end
	return hit
end
H.terrainHitY = terrainHitY

-- parts: a spatial hash of every BasePart under the given roots, built on first use
local PART_CELL = 32
local partIndex, partIndexStamp = nil, nil
local function buildPartIndex(roots)
	local idx, n = {}, 0
	local function add(p)
		local x0, x1, _, _, z0, z1 = H.partAABB(p)
		for cx = math.floor(x0 / PART_CELL), math.floor(x1 / PART_CELL) do
			for cz = math.floor(z0 / PART_CELL), math.floor(z1 / PART_CELL) do
				local key = cx * 1000003 + cz
				local list = idx[key]
				if not list then list = {}; idx[key] = list end
				list[#list + 1] = p
			end
		end
		n += 1
	end
	for _, r in ipairs(roots) do
		for _, inst in ipairs(METHODS.GetDescendants(r)) do
			if isA(inst._class, "BasePart") and inst._class ~= "Terrain" then add(inst) end
		end
	end
	stat("part-index-builds")
	return idx, n
end
local function partHitY(roots, x, z, y0, depth, respectCollide)
	local stamp = tostring(H.stats["instances-created"] or 0) .. ":" .. tostring(#roots)
	if not partIndex or partIndexStamp ~= stamp then partIndex = buildPartIndex(roots); partIndexStamp = stamp end
	local list = partIndex[math.floor(x / PART_CELL) * 1000003 + math.floor(z / PART_CELL)]
	if not list then return nil end
	local best, bestPart
	for _, p in ipairs(list) do
		if not (respectCollide and p._props.CanCollide == false) then
			local cf, size = p._props.CFrame or CFrame.new(), p._props.Size or v3(4, 1, 2)
			local shape = p._props.Shape
			local a, b
			if shape and shape.Name == "Cylinder" then a, b = cylinderInterval(cf, size, x, z)
			else a, b = solidInterval(cf, size, p._class == "WedgePart", x, z) end
			if a and b then
				-- the ray enters from above: the surface hit is the top of the solid, if it is under y0
				if b <= y0 and y0 - b <= depth and (not best or b > best) then best, bestPart = b, p end
			end
		end
	end
	return best, bestPart
end
H.partHitY = partHitY

local WS_METHODS = {}
function WS_METHODS.Raycast(self, origin, dir, params)
	stat("raycasts")
	if getmetatable(origin) ~= V3 or getmetatable(dir) ~= V3 then error("Raycast expects (Vector3, Vector3, RaycastParams)", 2) end
	if math.abs(dir.X) > 1e-6 or math.abs(dir.Z) > 1e-6 then finding("non-vertical-ray", "Raycast dir %s (stub models vertical rays only)", tostring(dir)); return nil end
	if dir.Y >= 0 then finding("upward-ray", "Raycast dir %s", tostring(dir)); return nil end
	local x, z, y0 = origin.X, origin.Z, origin.Y
	local depth = -dir.Y
	local wantTerrain, roots = false, {}
	if params and type(params.FilterDescendantsInstances) == "table" then
		for _, inst in ipairs(params.FilterDescendantsInstances) do
			if inst == TERRAIN then wantTerrain = true elseif isInst(inst) then roots[#roots + 1] = inst end
		end
	else
		wantTerrain = true
	end
	local hitY, hitInst
	if wantTerrain then
		local t = terrainHitY(x, z, y0, depth)
		if t then hitY, hitInst = t, TERRAIN end
	end
	if #roots > 0 then
		local py, pp = partHitY(roots, x, z, y0, depth, params and params.RespectCanCollide)
		if py and (not hitY or py > hitY) then hitY, hitInst = py, pp; stat("ray-hit-part") end
	end
	if not hitY then return nil end
	return { Position = v3(x, hitY, z), Normal = v3(0, 1, 0), Material = Enum.Material.Rock, Instance = hitInst, Distance = y0 - hitY }
end

-- ---------------------------------------------------------------- services
local GAME = mk("DataModel", "Game")
GAME._props.PlaceId = 424242
local WS = mk("Workspace", "Workspace"); WS._parent = GAME; GAME._children[#GAME._children + 1] = WS
WS._methods = WS_METHODS
TERRAIN = mk("Terrain", "Terrain"); setParent(TERRAIN, WS); TERRAIN._methods = TERRAIN_METHODS
local RS = mk("ReplicatedStorage", "ReplicatedStorage"); setParent(RS, GAME)
local LIGHT = mk("Lighting", "Lighting"); setParent(LIGHT, GAME)
local SP = mk("StarterPlayer", "StarterPlayer"); setParent(SP, GAME)
local SCS = mk("StarterCharacterScripts", "StarterCharacterScripts"); setParent(SCS, SP)
local HTTP = mk("HttpService", "HttpService"); setParent(HTTP, GAME)
HTTP._methods = { JSONDecode = function(_, s) stat("JSONDecode"); return jsonDecode(s) end }
local SERVICES = { Workspace = WS, ReplicatedStorage = RS, Lighting = LIGHT, StarterPlayer = SP, HttpService = HTTP }
GAME._methods = { GetService = function(_, name)
	local s = SERVICES[name]
	if not s then
		if CLASS_PARENT[name] then s = mk(name, name); setParent(s, GAME); SERVICES[name] = s; return s end
		finding("unknown-service", "game:GetService(%s)", tostring(name))
		error("'" .. tostring(name) .. "' is not a valid Service name", 2)
	end
	return s
end }
game = GAME
workspace = WS
task = {
	wait = function(t) stat("task.wait"); return t or 0 end,
	spawn = function(f, ...) return f(...) end,
	defer = function(f, ...) return f(...) end,
	delay = function(_, f, ...) return f(...) end,
}
tick = os.clock
wait = task.wait
H.TERRAIN = TERRAIN

-- ---------------------------------------------------------------- report + post-build audit
local function partAABB(p)
	local cf, size = p._props.CFrame or CFrame.new(), p._props.Size or v3(4, 1, 2)
	local hx, hy, hz = size.X / 2, size.Y / 2, size.Z / 2
	local m = cf._m
	local ex = math.abs(m[1]) * hx + math.abs(m[2]) * hy + math.abs(m[3]) * hz
	local ey = math.abs(m[4]) * hx + math.abs(m[5]) * hy + math.abs(m[6]) * hz
	local ez = math.abs(m[7]) * hx + math.abs(m[8]) * hy + math.abs(m[9]) * hz
	return cf._x - ex, cf._x + ex, cf._y - ey, cf._y + ey, cf._z - ez, cf._z + ez
end
H.partAABB = partAABB
local function kindOf(inst)
	local n, g = inst, 0
	while n and g < 16 do
		local k = n._attrs.kind
		if k then return k end
		n = n._parent; g += 1
	end
	return "?"
end
function H.audit()
	local root = WS:FindFirstChild("Okenkartan_Ritning")
	if not root then print("AUDIT: no Workspace.Okenkartan_Ritning (the parts pass did not run)"); return end
	local perClass, perKind = {}, {}
	local buried, floating, floatingByKind, buriedByKind = 0, 0, {}, {}
	local nparts, over, nan = 0, 0, 0
	local examplesB, examplesF = {}, {}
	for _, inst in ipairs(METHODS.GetDescendants(root)) do
		perClass[inst._class] = (perClass[inst._class] or 0) + 1
		if isA(inst._class, "BasePart") then
			nparts += 1
			local kind = kindOf(inst)
			perKind[kind] = (perKind[kind] or 0) + 1
			local x0, x1, y0, y1, z0, z1 = partAABB(inst)
			if x0 ~= x0 or y0 ~= y0 then nan += 1 end
			local cx, cz = (x0 + x1) / 2, (z0 + z1) / 2
			local g = terrainHitY(cx, cz, 5000, 10000, true)   -- through the carves: a slab in a cut floor is not buried
			if g then
				if y1 < g - 1 then
					buried += 1; buriedByKind[kind] = (buriedByKind[kind] or 0) + 1
					if buriedByKind[kind] <= 3 then examplesB[#examplesB + 1] = string.format("%s (%s) top %.1f < mark %.1f at (%.0f, %.0f)", fullName(inst), kind, y1, g, cx, cz) end
				elseif y0 > g + 6 then
					floating += 1; floatingByKind[kind] = (floatingByKind[kind] or 0) + 1
					if #examplesF < 8 and kind ~= "lina" and kind ~= "monorail" and kind ~= "skybridge" and kind ~= "r\195\182r" then
						examplesF[#examplesF + 1] = string.format("%s (%s) bottom %.1f > mark %.1f + 6 at (%.0f, %.0f)", fullName(inst), kind, y0, g, cx, cz)
					end
				end
			else
				over += 1
			end
		end
	end
	print(string.format("AUDIT: %d BaseParts under Okenkartan_Ritning; %d over columns with no terrain; %d with NaN bounds", nparts, over, nan))
	local ks = {}
	for k in pairs(perClass) do ks[#ks + 1] = k end
	table.sort(ks)
	for _, k in ipairs(ks) do print(string.format("  class %-16s %d", k, perClass[k])) end
	print(string.format("AUDIT: buried (top < ground-1): %d, floating (bottom > ground+6): %d", buried, floating))
	local kk = {}
	for k in pairs(perKind) do kk[#kk + 1] = k end
	table.sort(kk)
	for _, k in ipairs(kk) do
		print(string.format("  kind %-16s parts %5d  buried %4d  floating %4d", k, perKind[k], buriedByKind[k] or 0, floatingByKind[k] or 0))
	end
	for _, e in ipairs(examplesB) do print("   buried: " .. e) end
	for _, e in ipairs(examplesF) do print("   floating: " .. e) end

	-- tunnel mouths against the written surface
	local data = RS:FindFirstChild("OkenkartanData")
	local links = data and data:FindFirstChild("Links")
	if links then
		local L = jsonDecode(require(links))
		local closed, open, far = 0, 0, 0
		for _, t in ipairs(L.tunnels or {}) do
			local pts = t.pts or {}
			-- a vertical shaft has one mouth: its top. Its bottom joins a tunnel underground by design.
			local lowIdx = nil
			if t.kind == "shaft" and pts[1] and pts[#pts] then lowIdx = (pts[1][2] < pts[#pts][2]) and 1 or #pts end
			for _, idx in ipairs({ 1, #pts }) do
				local p = pts[idx]
				if p and idx ~= lowIdx then
					local g = H.surfaceAt(p[1], p[3])
					if g then
						local d = g - p[2]
						-- walk OUT of the mouth: the carved surface at 2, 6 and 10 studs outward must climb in
						-- auto-steps (<= 2.2 per 4 studs) from the floor to the ground
						local other = pts[idx == 1 and 2 or (#pts - 1)]
						local ox, oz = p[1] - other[1], p[3] - other[3]
						local om = math.sqrt(ox * ox + oz * oz)
						-- steps along the way out. The stub's surface is one flat top per 4-stud column,
						-- so a 50-degree slope shows up as 4-stud treads rising up to 4.8; only a rise
						-- above that between neighbouring samples is a real lip, not quantisation
						local lip, profile = 0, {}
						if om > 0.5 then
							ox, oz = ox / om, oz / om
							local prev = p[2]
							for dd = 1, 14 do
								local yy = terrainHitY(p[1] + ox * dd, p[3] + oz * dd, p[2] + 80, 200, true)
								profile[#profile + 1] = yy and string.format("%.1f", yy) or "-"
								if yy then
									if yy - prev > lip then lip = yy - prev end
									prev = yy
								end
							end
						end
						if lip > 4.8 then closed += 1; print(string.format("   tunnel mouth LIP: %s pt %d at (%d, %d): floor %.1f, ground outside %.1f, worst 1-stud rise %.1f; profile out: %s", tostring(t.name), idx, p[1], p[3], p[2], g, lip, table.concat(profile, " ")))
						elseif d < -6 then far += 1; print(string.format("   tunnel mouth ABOVE surface: %s pt %d at (%d, %d): floor %.1f, surface %.1f", tostring(t.name), idx, p[1], p[3], p[2], g))
						else open += 1 end
					end
				end
			end
		end
		print(string.format("AUDIT: tunnel mouths: %d walkable out, %d with a lip over 4.8 studs (column resolution), %d floating > 6 studs", open, closed, far))
		-- extract pads / pods against the surface
		local function pads(list, label)
			local ok, off = 0, 0
			for _, e in ipairs(list or {}) do
				local g = H.surfaceAt(e.x, e.z)
				local y = e.y
				if g and y then
					if math.abs(g - y) > 2 then off += 1; print(string.format("   %s '%s' y %.1f vs surface %.1f at (%d, %d)", label, tostring(e.n), y, g, e.x, e.z)) else ok += 1 end
				end
			end
			print(string.format("AUDIT: %s: %d on the surface (within 2), %d off", label, ok, off))
		end
		pads(L.extracts, "extract")
		pads(L.pods, "pod")
	end
	-- walk into every hollow house in numbers: the door lands on the floor slab, the hatch is open
	local objects = data and data:FindFirstChild("Objects")
	if objects then
		local O = jsonDecode(require(objects))
		local roots = { root }
		local doorsOK, doorsBad, hatchOK, hatchBad, hatchNone, checked = 0, 0, 0, 0, 0, 0
		local shown = 0
		for _, b in ipairs(O.buildings or {}) do
			if b.shell == "hollow" and b.door then
				checked += 1
				local rot = b.rot or 0
				local cr, sr = math.cos(rot), math.sin(rot)
				local fy = b.floorY or b.y
				-- door: one stud inside the wall plane, from head height down, expect the slab top (fy + 1)
				local nx, nz = 0, 0
				if b.door.face == "+x" then nx, nz = cr, sr elseif b.door.face == "-x" then nx, nz = -cr, -sr
				elseif b.door.face == "+z" then nx, nz = -sr, cr else nx, nz = sr, -cr end
				local px, pz = b.door.x - nx * 2, b.door.z - nz * 2
				local hy, hp = partHitY(roots, px, pz, fy + 6.5, 30, true)   -- under the lowest roof (7 over the floor)
				local ty = terrainHitY(px, pz, fy + 6.5, 30, true)
				local land = hy
				if ty and (not land or ty > land) then land = ty end
				if land and math.abs(land - (fy + 1)) <= 0.6 then doorsOK += 1
				else
					doorsBad += 1
					if shown < 6 then shown += 1; print(string.format("   door lands wrong: '%s' at (%d, %d) face %s: floorY %.1f, landed %s on %s", tostring(b.n or b.k), b.x, b.z, tostring(b.door.face), fy, land and string.format("%.1f", land) or "nothing", hp and hp._name or "terrain")) end
				end
				-- hatch: over the stairwell, from just above the roof, must not hit the roof slab
				if b.roof == "taklucka" and b.stair then
					local lx = (b.stair.x - b.x) * cr + (b.stair.z - b.z) * sr
					local lz = -(b.stair.x - b.x) * sr + (b.stair.z - b.z) * cr
					local hx = math.clamp(lx - 2, -b.w / 2, b.w / 2 - 4) + 2
					local hz = math.clamp(lz + math.max(b.stair.runPerFloor or 12, 4) / 2 - 2, -b.l / 2, b.l / 2 - 4) + 2
					local wx, wz = b.x + hx * cr - hz * sr, b.z + hx * sr + hz * cr
					local top = b.y + b.h
					local yy, pp = partHitY(roots, wx, wz, top + 2, 40, true)
					if not yy then hatchNone += 1
					elseif pp and string.sub(pp._name, 1, 3) == "tak" then
						hatchBad += 1
						if shown < 12 then shown += 1; print(string.format("   hatch closed: '%s' at (%d, %d): ray at the hatch hit %s at %.1f (roof top %.1f)", tostring(b.n or b.k), b.x, b.z, pp._name, yy, top)) end
					else hatchOK += 1 end
				end
			end
		end
		print(string.format("AUDIT: houses: %d hollow; doors landing on the floor slab %d, wrong %d; hatches open %d, closed by the roof %d, nothing under %d", checked, doorsOK, doorsBad, hatchOK, hatchBad, hatchNone))
	end
end
function H.report()
	print("\n==================== HARNESS REPORT ====================")
	print(string.format("run time %.1f s, terrain cells %d, carves %d", os.clock() - H.t0, H.cells, #H.carves))
	local keys = {}
	for k in pairs(H.stats) do keys[#keys + 1] = k end
	table.sort(keys)
	for _, k in ipairs(keys) do print(string.format("  stat %-30s %d", k, H.stats[k])) end
	local fk = {}
	for k in pairs(H.counts) do fk[#fk + 1] = k end
	table.sort(fk)
	print(string.format("FINDINGS: %d kinds", #fk))
	for _, k in ipairs(fk) do print(string.format("  %-32s %d", k, H.counts[k])) end
	for _, f in ipairs(H.findings) do print("   " .. f) end
	local ok, err = pcall(H.audit)
	if not ok then print("AUDIT ERROR: " .. tostring(err)) end
	local rep = WS:FindFirstChild("Okenkartan_Ritning")
	rep = rep and rep:FindFirstChild("_Rapport")
	if rep then print("\n---- _Rapport ----\n" .. tostring(rep._props.Value)) end
end
-- ==========================================================================================
-- EXTENSIONS 2026-09-14 (blender/roblox/tests copy of dryrun/roblox_stub.lua)
-- Spliced in by run_tests.mjs before the stub's closing `end`, so the stub's locals (INST,
-- METHODS, CLASS_PARENT, PROPS, V3, CF, ...) are in scope. Adds: CollectionService, MeshPart +
-- Clone (with simulated collision boxes), ProximityPrompt, RemoteEvent/BindableEvent, TweenService
-- (instant, with a hook), Players, RunService, Debris, Humanoid, Sound, OverlapParams +
-- GetPartBoundsInBox/InRadius, raycasts in any direction with Include/Exclude against oriented
-- boxes and MeshPart collision boxes, Spherecast (as a ray), typeof, Random, a controllable clock,
-- JSONEncode, require of pure `return [==[...]==]` ModuleScripts. The builder's own vertical
-- Include rays still go through the original terrain + part-index path unless H.generalRays.
-- ==========================================================================================
local T = { now = 1000, fakeClock = false, fired = {}, debris = {}, tweenHook = nil, running = false, loopback = true }
__TEST = T
H.generalRays = false

-- ---------------------------------------------------------------- clock, Random, typeof
local realOs = os
local realClock = os.clock
os = setmetatable({ clock = function() if T.fakeClock then return T.now end return realClock() end }, { __index = realOs })

local RND = {}
RND.__index = RND
Random = { new = function(seed)
	local s = math.floor(tonumber(seed) or 20260914) % 2147483647
	if s <= 0 then s = 12345 end
	return setmetatable({ _s = s }, RND)
end }
function RND:_next() self._s = (self._s * 48271) % 2147483647; return self._s / 2147483647 end
function RND:NextNumber(a, b) a = a or 0; b = b or 1; return a + (b - a) * self:_next() end
function RND:NextInteger(a, b) return a + math.floor((b - a + 1) * self:_next()) end

local SIG = {}
SIG.__index = SIG
local function newSignal() return setmetatable({ _h = {} }, SIG) end
function SIG:Connect(fn)
	if type(fn) ~= "function" then error("Signal:Connect expects a function", 2) end
	local c = { fn = fn, Connected = true }
	c.Disconnect = function() c.Connected = false end
	table.insert(self._h, c)
	return c
end
function SIG:Once(fn)
	local c
	c = self:Connect(function(...) c.Disconnect(); fn(...) end)
	return c
end
function SIG:Fire(...)
	local list = table.clone(self._h)
	for _, c in ipairs(list) do if c.Connected then c.fn(...) end end
end
function SIG:Wait() error("Signal:Wait is not modelled by the stub", 2) end
T.newSignal = newSignal

local OPM = {}
OPM.__index = OPM
OverlapParams = { new = function()
	return setmetatable({ FilterDescendantsInstances = {}, FilterType = Enum.RaycastFilterType.Exclude, MaxParts = 0,
		RespectCanCollide = false, CollisionGroup = "Default" }, OPM)
end }

typeof = function(v)
	if type(v) == "table" then
		local mt = getmetatable(v)
		if mt == V3 then return "Vector3" elseif mt == CF then return "CFrame" elseif mt == C3 then return "Color3"
		elseif mt == INST then return "Instance" elseif mt == ENUMITEM_MT then return "EnumItem"
		elseif mt == RP then return "RaycastParams" elseif mt == OPM then return "OverlapParams"
		elseif mt == SIG then return "RBXScriptSignal" elseif mt == R3 then return "Region3" end
	end
	return type(v)
end

-- ---------------------------------------------------------------- CFrame additions
local baseCFIndex = CF.__index
CF.__index = function(t, k)
	if k == "Rotation" then return cfraw(0, 0, 0, t._m)
	elseif k == "ToObjectSpace" then return function(a, b) return a:Inverse() * b end
	end
	return baseCFIndex(t, k)
end
CF.__add = function(a, b)
	if getmetatable(b) ~= V3 then error("CFrame + " .. type(b) .. " is not supported", 2) end
	return cfraw(a._x + b.X, a._y + b.Y, a._z + b.Z, a._m)
end
CF.__sub = function(a, b)
	if getmetatable(b) ~= V3 then error("CFrame - " .. type(b) .. " is not supported", 2) end
	return cfraw(a._x - b.X, a._y - b.Y, a._z - b.Z, a._m)
end
function CFrame.fromAxisAngle(axis, angle)
	local u = axis.Unit
	local x, y, z = u.X, u.Y, u.Z
	local c, s = math.cos(angle), math.sin(angle)
	local C = 1 - c
	return cfraw(0, 0, 0, {
		c + x * x * C, x * y * C - z * s, x * z * C + y * s,
		y * x * C + z * s, c + y * y * C, y * z * C - x * s,
		z * x * C - y * s, z * y * C + x * s, c + z * z * C,
	})
end

-- ---------------------------------------------------------------- enums, classes, properties
ENUM_ITEMS.CollisionFidelity = { "Default", "Hull", "Box", "PreciseConvexDecomposition" }
ENUM_ITEMS.RenderFidelity = { "Automatic", "Precise", "Performance" }
ENUM_ITEMS.KeyCode = { "Unknown", "E", "F", "G", "Q", "R", "ButtonX", "ButtonY" }
ENUM_ITEMS.EasingStyle = { "Linear", "Sine", "Back", "Quad", "Quart", "Quint", "Bounce", "Elastic", "Exponential", "Circular", "Cubic" }
ENUM_ITEMS.EasingDirection = { "In", "Out", "InOut" }
ENUM_ITEMS.PlaybackState = { "Begin", "Delayed", "Playing", "Paused", "Completed", "Cancelled" }
ENUM_ITEMS.ProximityPromptStyle = { "Default", "Custom" }

for cls, parent in pairs({ Humanoid = "Instance", Player = "Instance", ProximityPrompt = "Instance", RemoteEvent = "Instance",
	BindableEvent = "Instance", BindableFunction = "Instance", Sound = "Instance", Debris = "Instance",
	TweenService = "Instance", ServerScriptService = "Instance", ServerStorage = "Instance", Camera = "Instance",
	ObjectValue = "ValueBase", Configuration = "Instance", Accessory = "Instance" }) do
	CLASS_PARENT[cls] = parent
end
for _, cls in ipairs({ "RemoteEvent", "BindableEvent", "BindableFunction", "ProximityPrompt", "Sound", "Humanoid",
	"ObjectValue", "Configuration", "Accessory" }) do
	CREATABLE[cls] = true
end
PROPS.MeshPart = { MeshId = true, TextureID = true, CollisionFidelity = true, RenderFidelity = true, DoubleSided = true, MeshSize = true }
PROPS.Humanoid = { Health = true, MaxHealth = true, WalkSpeed = true, JumpPower = true, DisplayName = true }
PROPS.Player = { Character = true, UserId = true, DisplayName = true }
PROPS.ProximityPrompt = { ActionText = true, ObjectText = true, KeyboardKeyCode = true, GamepadKeyCode = true, HoldDuration = true,
	MaxActivationDistance = true, RequiresLineOfSight = true, Enabled = true, Style = true, UIOffset = true, Exclusivity = true,
	ClickablePrompt = true }
PROPS.Sound = { SoundId = true, Volume = true, PlaybackSpeed = true, RollOffMaxDistance = true, RollOffMinDistance = true,
	Playing = true, Looped = true, TimePosition = true }
PROPS.Attachment = { Position = true, CFrame = true, WorldPosition = true, WorldCFrame = true, Orientation = true, Visible = true }
PROPS.Camera = { CFrame = true, FieldOfView = true }
PROPS.Players = { LocalPlayer = true, MaxPlayers = true }
PROPS.ObjectValue = { Value = true }
for k, v in pairs({ CanQuery = true, CanTouch = true, CastShadow = true, Reflectance = 0, Gravity = 196.2, Health = 100,
	MaxHealth = 100, HoldDuration = 0, MaxActivationDistance = 10, RequiresLineOfSight = true, ActionText = "",
	ObjectText = "", Volume = 0.5, PlaybackSpeed = 1, Material = Enum.Material.Plastic,
	CollisionFidelity = Enum.CollisionFidelity.Default }) do
	DEFAULTS[k] = v
end

local EXTRA_TYPES = {
	CanQuery = "boolean", CanTouch = "boolean", CastShadow = "boolean", Massless = "boolean", Locked = "boolean",
	RequiresLineOfSight = "boolean", Reflectance = "number", HoldDuration = "number", MaxActivationDistance = "number",
	Volume = "number", PlaybackSpeed = "number", RollOffMaxDistance = "number", Health = "number", MaxHealth = "number",
	ActionText = "string", ObjectText = "string", SoundId = "string", CollisionFidelity = "Enum:CollisionFidelity",
	RenderFidelity = "Enum:RenderFidelity", KeyboardKeyCode = "Enum:KeyCode", WorldPosition = "Vector3",
}

local function inGame(t)
	local p, g = t, 0
	while p and g < 64 do
		if p == GAME then return true end
		p = p._parent; g += 1
	end
	return false
end

-- per-class signals and methods, looked up before the stub's generic __index
local SIGNAL_NAMES = {
	Humanoid = { Died = true, HealthChanged = true },
	ProximityPrompt = { Triggered = true, TriggerEnded = true, PromptShown = true, PromptHidden = true },
	RemoteEvent = { OnClientEvent = true, OnServerEvent = true },
	BindableEvent = { Event = true },
	Players = { PlayerAdded = true, PlayerRemoving = true },
	RunService = { Heartbeat = true, RenderStepped = true, Stepped = true },
	BasePart = { Touched = true, TouchEnded = true },
	Instance = { AncestryChanged = true, ChildAdded = true, ChildRemoved = true, Destroying = true },
}
local CLASS_METHODS = {}
T.CLASS_METHODS = CLASS_METHODS
local EXTRA_CACHE = {}
local function extraFor(class)
	local e = EXTRA_CACHE[class]
	if e then return e end
	e = {}
	local chain, c, g = {}, class, 0
	while c and g < 24 do chain[#chain + 1] = c; c = CLASS_PARENT[c]; g += 1 end
	for i = #chain, 1, -1 do
		local cls = chain[i]
		for name in pairs(SIGNAL_NAMES[cls] or {}) do e[name] = "signal" end
		for name, fn in pairs(CLASS_METHODS[cls] or {}) do e[name] = fn end
	end
	EXTRA_CACHE[class] = e
	return e
end
local baseIndex = INST.__index
INST.__index = function(t, k)
	if type(k) == "string" then
		-- a service's own methods win over the generic instance methods (CollectionService:AddTag(inst, tag)
		-- must not resolve to Instance:AddTag(tag) on the service itself) - fixed 2026-09-14
		local im = rawget(t, "_methods")
		if im and im[k] then
			return im[k]
		end
		local e = extraFor(t._class)[k]
		if e == "signal" then
			local sg = rawget(t, "_signals")
			if not sg then sg = {}; rawset(t, "_signals", sg) end
			local s = sg[k]
			if not s then s = newSignal(); sg[k] = s end
			return s
		elseif e then
			return e
		end
	end
	return baseIndex(t, k)
end

-- CollectionService state
local TAG_ADDED, TAG_REMOVED = {}, {}
local function tagSignal(map, tag)
	local s = map[tag]
	if not s then s = newSignal(); map[tag] = s end
	return s
end
local function fireTagAddedTree(t)
	local list = { t }
	for _, d in ipairs(METHODS.GetDescendants(t)) do list[#list + 1] = d end
	for _, inst in ipairs(list) do
		if inst._tags then
			for tag in pairs(inst._tags) do tagSignal(TAG_ADDED, tag):Fire(inst) end
		end
	end
end

local baseNewindex = INST.__newindex
INST.__newindex = function(t, k, v)
	if type(k) == "string" and string.sub(k, 1, 1) ~= "_" then
		local want = EXTRA_TYPES[k]
		if want and propAllowed(t._class, k) then
			if string.sub(want, 1, 5) == "Enum:" then
				local et = string.sub(want, 6)
				if getmetatable(v) ~= ENUMITEM_MT or v.EnumType ~= Enum[et] then error(k .. " must be an Enum." .. et .. " item", 2) end
			elseif want == "Vector3" then
				if getmetatable(v) ~= V3 then error(k .. " must be a Vector3", 2) end
			elseif type(v) ~= want then
				error(k .. " must be a " .. want .. " (got " .. type(v) .. ")", 2)
			end
		end
		if k == "Parent" then
			local was = inGame(t)
			baseNewindex(t, k, v)
			if not was and inGame(t) then fireTagAddedTree(t) end
			return
		end
	end
	return baseNewindex(t, k, v)
end

-- ---------------------------------------------------------------- generic instance methods
function METHODS.WaitForChild(t, name, timeout)
	local c = METHODS.FindFirstChild(t, name)
	if not c and timeout == nil then finding("waitforchild-miss", "%s:WaitForChild(%s) would hang", fullName(t), tostring(name)) end
	return c
end
function METHODS.FindFirstAncestorOfClass(t, cls)
	local p, g = t._parent, 0
	while p and g < 64 do if p._class == cls then return p end; p = p._parent; g += 1 end
	return nil
end
function METHODS.FindFirstAncestorWhichIsA(t, cls)
	local p, g = t._parent, 0
	while p and g < 64 do if isA(p._class, cls) then return p end; p = p._parent; g += 1 end
	return nil
end
function METHODS.FindFirstAncestor(t, name)
	local p, g = t._parent, 0
	while p and g < 64 do if p._name == name then return p end; p = p._parent; g += 1 end
	return nil
end
function METHODS.AddTag(t, tag)
	if type(tag) ~= "string" then error("tag must be a string", 2) end
	if not t._tags then t._tags = {} end
	if t._tags[tag] then return end
	t._tags[tag] = true
	stat("tags-added")
	if inGame(t) then tagSignal(TAG_ADDED, tag):Fire(t) end
end
function METHODS.HasTag(t, tag) return t._tags ~= nil and t._tags[tag] == true end
function METHODS.RemoveTag(t, tag)
	if t._tags and t._tags[tag] then
		t._tags[tag] = nil
		if inGame(t) then tagSignal(TAG_REMOVED, tag):Fire(t) end
	end
end
function METHODS.GetTags(t)
	local out = {}
	if t._tags then for k in pairs(t._tags) do out[#out + 1] = k end end
	table.sort(out)
	return out
end
function METHODS.Clone(t)
	if t._props.Archivable == false then return nil end
	local function copy(src)
		local c = mk(src._class, src._name)
		for k, v in pairs(src._props) do c._props[k] = v end
		for k, v in pairs(src._attrs) do c._attrs[k] = v end
		for k, v in pairs(src) do
			if type(k) == "string" and string.sub(k, 1, 5) == "_mesh" then rawset(c, k, v) end
		end
		if src._tags then rawset(c, "_tags", table.clone(src._tags)) end
		stat("instances-created"); stat("clone:" .. src._class)
		for _, ch in ipairs(src._children) do
			local cc = copy(ch)
			cc._parent = c
			c._children[#c._children + 1] = cc
		end
		return c
	end
	return copy(t)
end
local baseDestroy = METHODS.Destroy
function METHODS.Destroy(t)
	if t._dead then return end
	local tagged = {}
	if inGame(t) then
		if t._tags then tagged[#tagged + 1] = t end
		for _, d in ipairs(METHODS.GetDescendants(t)) do if d._tags then tagged[#tagged + 1] = d end end
	end
	baseDestroy(t)
	for _, inst in ipairs(tagged) do
		for tag in pairs(inst._tags) do tagSignal(TAG_REMOVED, tag):Fire(inst) end
	end
end

CLASS_METHODS.Humanoid = {
	TakeDamage = function(h, n)
		local hp = math.max(0, (h._props.Health or 100) - n)
		h._props.Health = hp
		if hp <= 0 then h.Died:Fire() end
	end,
}
CLASS_METHODS.RemoteEvent = {
	FireClient = function(ev, player, ...)
		if not (isInst(player) and player._class == "Player") then error("FireClient: argument 1 must be a Player", 2) end
		T.fired[#T.fired + 1] = { ev = ev, kind = "client", player = player, args = table.pack(...) }
		if T.loopback then ev.OnClientEvent:Fire(...) end
	end,
	FireAllClients = function(ev, ...)
		T.fired[#T.fired + 1] = { ev = ev, kind = "all", args = table.pack(...) }
		if T.loopback then ev.OnClientEvent:Fire(...) end
	end,
	FireServer = function(ev, ...)
		T.fired[#T.fired + 1] = { ev = ev, kind = "server", args = table.pack(...) }
	end,
}
CLASS_METHODS.BindableEvent = { Fire = function(ev, ...) ev.Event:Fire(...) end }
CLASS_METHODS.Sound = {
	Play = function(s) s._props.Playing = true; stat("sound-play") end,
	Stop = function(s) s._props.Playing = false end,
}

-- ---------------------------------------------------------------- services
local function service(class, methods)
	local s = SERVICES[class]
	if not s then
		s = mk(class, class)
		setParent(s, GAME)
		SERVICES[class] = s
	end
	s._methods = methods
	return s
end

local CS = service("CollectionService", {
	AddTag = function(_, inst, tag) METHODS.AddTag(inst, tag) end,
	RemoveTag = function(_, inst, tag) METHODS.RemoveTag(inst, tag) end,
	HasTag = function(_, inst, tag) return isInst(inst) and inst._tags ~= nil and inst._tags[tag] == true end,
	GetTags = function(_, inst) return METHODS.GetTags(inst) end,
	GetTagged = function(_, tag)
		local out = {}
		for _, d in ipairs(METHODS.GetDescendants(GAME)) do if d._tags and d._tags[tag] then out[#out + 1] = d end end
		return out
	end,
	GetInstanceAddedSignal = function(_, tag) return tagSignal(TAG_ADDED, tag) end,
	GetInstanceRemovedSignal = function(_, tag) return tagSignal(TAG_REMOVED, tag) end,
})

local PLAYERS = service("Players", {
	GetPlayers = function()
		local out = {}
		for _, c in ipairs(SERVICES.Players._children) do if c._class == "Player" then out[#out + 1] = c end end
		return out
	end,
	GetPlayerFromCharacter = function(_, char)
		for _, c in ipairs(SERVICES.Players._children) do
			if c._class == "Player" and c._props.Character == char then return c end
		end
		return nil
	end,
})
function T.addPlayer(name, character)
	local p = mk("Player", name)
	setParent(p, PLAYERS)
	p._props.Character = character
	p._props.UserId = #PLAYERS._children
	PLAYERS.PlayerAdded:Fire(p)
	return p
end

service("RunService", {
	IsRunning = function() return T.running end,
	IsStudio = function() return true end,
	IsEdit = function() return not T.running end,
	IsServer = function() return not T.client end,
	IsClient = function() return T.client == true end,
})

service("TweenService", {
	Create = function(_, inst, info, goals)
		if not isInst(inst) then error("TweenService:Create expects an Instance", 2) end
		if type(goals) ~= "table" then error("TweenService:Create: goals must be a table", 2) end
		local tw = { Completed = newSignal(), PlaybackState = Enum.PlaybackState.Begin, Instance = inst, Info = info }
		function tw.Play(self)
			stat("tweens-played")
			if T.tweenHook then T.tweenHook(inst, goals) end
			for k, v in pairs(goals) do inst[k] = v end
			self.PlaybackState = Enum.PlaybackState.Completed
			self.Completed:Fire(Enum.PlaybackState.Completed)
		end
		function tw.Cancel(self) end
		function tw.Pause(self) end
		return tw
	end,
})
TweenInfo = { new = function(time, style, dir) return { Time = time or 1, EasingStyle = style, EasingDirection = dir } end }

service("Debris", {
	AddItem = function(_, inst, life)
		T.debris[#T.debris + 1] = { inst = inst, at = os.clock() + (life or 10) }
	end,
})
function T.advance(dt)
	T.now += dt
	local n = 0
	for i = #T.debris, 1, -1 do
		if T.debris[i].at <= T.now then
			local d = table.remove(T.debris, i)
			METHODS.Destroy(d.inst)
			n += 1
		end
	end
	return n
end

service("ServerScriptService", {})
service("ServerStorage", {})

-- JSON encode (sorted object keys, integers without a decimal point)
local function jsonEncode(v, depth)
	depth = depth or 0
	if depth > 64 then error("JSONEncode: nesting too deep", 2) end
	local ty = type(v)
	if v == nil then return "null"
	elseif ty == "boolean" then return tostring(v)
	elseif ty == "number" then
		if v ~= v or v == math.huge or v == -math.huge then error("JSONEncode: NaN or inf", 2) end
		if v == math.floor(v) and math.abs(v) < 1e15 then return string.format("%d", v) end
		return string.format("%.14g", v)
	elseif ty == "string" then
		return '"' .. (string.gsub(v, '[%c"\\]', function(c)
			local map = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
			return map[c] or string.format("\\u%04x", string.byte(c))
		end)) .. '"'
	elseif ty == "table" then
		if #v > 0 or next(v) == nil then
			local parts = {}
			for i = 1, #v do parts[i] = jsonEncode(v[i], depth + 1) end
			return "[" .. table.concat(parts, ",") .. "]"
		end
		local keys = {}
		for k in pairs(v) do keys[#keys + 1] = tostring(k) end
		table.sort(keys)
		local parts = {}
		for i, k in ipairs(keys) do parts[i] = jsonEncode(k) .. ":" .. jsonEncode(v[k], depth + 1) end
		return "{" .. table.concat(parts, ",") .. "}"
	end
	error("JSONEncode: unsupported type " .. ty, 2)
end
HTTP._methods.JSONEncode = function(_, v) stat("JSONEncode"); return jsonEncode(v) end

-- require: the generator's compiled funcs first; else a ModuleScript whose Source is exactly
-- `return [==[ ... ]==]` returns that long string (what Luau would return)
require = function(inst)
	if not isInst(inst) or not isA(inst._class, "ModuleScript") then error("Attempted to call require with invalid argument(s).", 2) end
	local cached = MODULE_CACHE[inst]
	if cached ~= nil then return cached end
	local f = __MODULE_FUNCS[inst._name]
	if f then
		local want = __MODULE_SRCLEN[inst._name]
		local src = inst._props.Source
		if want ~= nil and (type(src) ~= "string" or #src ~= want) then
			finding("module-source-mismatch", "%s.Source has %s bytes, generator compiled %s", fullName(inst), tostring(src and #src), tostring(want))
		end
		stat("require")
		local r = f(inst)
		if r == nil then error("Module code did not return exactly one value", 2) end
		MODULE_CACHE[inst] = r
		return r
	end
	local src = inst._props.Source
	if type(src) == "string" then
		local s, e, eq = string.find(src, "^%s*return%s*%[(=*)%[")
		if s then
			local close = "]" .. eq .. "]"
			local cs, ce = string.find(src, close, e + 1, true)
			if cs and string.find(src, "^%s*$", ce + 1) then
				local body = string.sub(src, e + 1, cs - 1)
				if string.sub(body, 1, 2) == "\r\n" then body = string.sub(body, 3)
				elseif string.sub(body, 1, 1) == "\n" then body = string.sub(body, 2) end
				stat("require-longstring")
				MODULE_CACHE[inst] = body
				return body
			end
		end
	end
	error("harness: no compiled module for ModuleScript '" .. inst._name .. "'", 2)
end

-- ---------------------------------------------------------------- raycasts and overlaps
local function rayBox(cf, size, o, ux, uy, uz, maxT)
	local m = cf._m
	local lx, ly, lz = mtvec(m, o.X - cf._x, o.Y - cf._y, o.Z - cf._z)
	local dx, dy, dz = mtvec(m, ux, uy, uz)
	local lo, ld = { lx, ly, lz }, { dx, dy, dz }
	local hs = { size.X / 2, size.Y / 2, size.Z / 2 }
	local t0, t1, axis, sgn = 0, maxT, 0, 0
	local inside = true
	for a = 1, 3 do
		if math.abs(lo[a]) > hs[a] then inside = false end
		if math.abs(ld[a]) < 1e-12 then
			if math.abs(lo[a]) > hs[a] then return nil end
		else
			local ta, tb = (-hs[a] - lo[a]) / ld[a], (hs[a] - lo[a]) / ld[a]
			local s = -1
			if ta > tb then ta, tb = tb, ta; s = 1 end
			if ta > t0 then t0, axis, sgn = ta, a, s end
			if tb < t1 then t1 = tb end
			if t0 > t1 then return nil end
		end
	end
	if inside or axis == 0 then return nil end   -- Roblox rays do not hit a part they start inside
	local n = { 0, 0, 0 }
	n[axis] = sgn
	local wx, wy, wz = mvec(m, n[1], n[2], n[3])
	return t0, wx, wy, wz
end

local function collectParts(list, filterType)
	local include = filterType ~= nil and (filterType.Name == "Include" or filterType.Name == "Whitelist")
	local parts, wantTerrain = {}, false
	if include then
		for _, inst in ipairs(list or {}) do
			if inst == TERRAIN then wantTerrain = true
			elseif isInst(inst) then
				if isA(inst._class, "BasePart") then parts[#parts + 1] = inst end
				for _, d in ipairs(METHODS.GetDescendants(inst)) do
					if isA(d._class, "BasePart") and d ~= TERRAIN then parts[#parts + 1] = d end
				end
			end
		end
	else
		local ex = {}
		for _, inst in ipairs(list or {}) do if isInst(inst) then ex[inst] = true end end
		wantTerrain = not ex[TERRAIN]
		local function walk(n)
			for _, c in ipairs(n._children) do
				if not ex[c] then
					if isA(c._class, "BasePart") and c ~= TERRAIN then parts[#parts + 1] = c end
					walk(c)
				end
			end
		end
		walk(WS)
	end
	return parts, wantTerrain
end

-- a MeshPart's simulated collision: _meshBoxes = { {c = Vector3 centre, s = Vector3 size} } in the
-- part's local frame at _meshSize; a resized part scales them
local function meshBoxesOf(p)
	local boxes = rawget(p, "_meshBoxes")
	if not boxes then return nil end
	local native = rawget(p, "_meshSize") or p._props.Size
	local size = p._props.Size or native
	return boxes, size.X / native.X, size.Y / native.Y, size.Z / native.Z
end

function H.generalRaycast(origin, dir, params)
	stat("raycasts-general")
	local len = dir.Magnitude
	if len < 1e-9 then return nil end
	local ux, uy, uz = dir.X / len, dir.Y / len, dir.Z / len
	local parts, wantTerrain = collectParts(params and params.FilterDescendantsInstances, params and params.FilterType)
	local respect = params and params.RespectCanCollide
	local bestT, bestPart, bnx, bny, bnz = len + 1e-9, nil, 0, 0, 0
	for _, p in ipairs(parts) do
		if p._props.CanQuery ~= false and not (respect and p._props.CanCollide == false) then
			local cf = p._props.CFrame or CFrame.new()
			local boxes, sx, sy, sz = meshBoxesOf(p)
			if boxes then
				for _, b in ipairs(boxes) do
					local bcf = cf * CFrame.new(b.c.X * sx, b.c.Y * sy, b.c.Z * sz)
					local t, nx, ny, nz = rayBox(bcf, v3(b.s.X * sx, b.s.Y * sy, b.s.Z * sz), origin, ux, uy, uz, bestT)
					if t and t < bestT then bestT, bestPart, bnx, bny, bnz = t, p, nx, ny, nz end
				end
			else
				local t, nx, ny, nz = rayBox(cf, p._props.Size or v3(4, 1, 2), origin, ux, uy, uz, bestT)
				if t and t < bestT then bestT, bestPart, bnx, bny, bnz = t, p, nx, ny, nz end
			end
		end
	end
	if wantTerrain and math.abs(ux) < 1e-6 and math.abs(uz) < 1e-6 and uy < 0 then
		local ty = terrainHitY(origin.X, origin.Z, origin.Y, len, true)
		if ty then
			local t = origin.Y - ty
			if t < bestT then bestT, bestPart, bnx, bny, bnz = t, TERRAIN, 0, 1, 0 end
		end
	end
	if not bestPart then return nil end
	return {
		Position = v3(origin.X + ux * bestT, origin.Y + uy * bestT, origin.Z + uz * bestT),
		Normal = v3(bnx, bny, bnz), Instance = bestPart, Distance = bestT,
		Material = bestPart._props.Material or Enum.Material.Plastic,
	}
end

local baseRaycast = WS_METHODS.Raycast
WS_METHODS.Raycast = function(self, origin, dir, params)
	if getmetatable(origin) ~= V3 or getmetatable(dir) ~= V3 then error("Raycast expects (Vector3, Vector3, RaycastParams)", 2) end
	local ft = params and params.FilterType
	local exclude = ft ~= nil and (ft.Name == "Exclude" or ft.Name == "Blacklist")
	local vertical = math.abs(dir.X) <= 1e-6 and math.abs(dir.Z) <= 1e-6 and dir.Y < 0
	if H.generalRays or exclude or not vertical then
		stat("raycasts")
		return H.generalRaycast(origin, dir, params)
	end
	return baseRaycast(self, origin, dir, params)
end
WS_METHODS.Spherecast = function(self, origin, radius, dir, params)
	stat("spherecasts")
	if type(radius) ~= "number" or radius <= 0 then error("Spherecast: radius must be a positive number", 2) end
	return H.generalRaycast(origin, dir, params)
end
WS_METHODS.GetPartBoundsInBox = function(self, cf, size, op)
	stat("overlap-box")
	if getmetatable(cf) ~= CF or getmetatable(size) ~= V3 then error("GetPartBoundsInBox expects (CFrame, Vector3, OverlapParams)", 2) end
	local qx0, qx1, qy0, qy1, qz0, qz1 = partAABB({ _props = { CFrame = cf, Size = size } })
	local out = {}
	local maxParts = op and op.MaxParts or 0
	local parts = collectParts(op and op.FilterDescendantsInstances, op and op.FilterType or Enum.RaycastFilterType.Exclude)
	for _, p in ipairs(parts) do
		if p._props.CanQuery ~= false then
			local x0, x1, y0, y1, z0, z1 = partAABB(p)
			if x1 >= qx0 and x0 <= qx1 and y1 >= qy0 and y0 <= qy1 and z1 >= qz0 and z0 <= qz1 then
				out[#out + 1] = p
				if maxParts > 0 and #out >= maxParts then break end
			end
		end
	end
	return out
end
WS_METHODS.GetPartBoundsInRadius = function(self, pos, radius, op)
	stat("overlap-radius")
	if getmetatable(pos) ~= V3 or type(radius) ~= "number" then error("GetPartBoundsInRadius expects (Vector3, number, OverlapParams)", 2) end
	local out = {}
	local maxParts = op and op.MaxParts or 0
	local parts = collectParts(op and op.FilterDescendantsInstances, op and op.FilterType or Enum.RaycastFilterType.Exclude)
	for _, p in ipairs(parts) do
		if p._props.CanQuery ~= false then
			local x0, x1, y0, y1, z0, z1 = partAABB(p)
			local cx = math.clamp(pos.X, x0, x1)
			local cy = math.clamp(pos.Y, y0, y1)
			local cz = math.clamp(pos.Z, z0, z1)
			local dx, dy, dz = cx - pos.X, cy - pos.Y, cz - pos.Z
			if dx * dx + dy * dy + dz * dz <= radius * radius then
				out[#out + 1] = p
				if maxParts > 0 and #out >= maxParts then break end
			end
		end
	end
	return out
end

-- ---------------------------------------------------------------- crowbar service support (2026-09-14)
-- Weld, Model:GetPivot/PivotTo, CFrame.fromMatrix, Player.CharacterAdded/CharacterRemoving and
-- Instance:GetAttributeChangedSignal (fired by SetAttribute on a change): what the live
-- CrowbarMeleeService touches while drawing the crowbar.
CLASS_PARENT.JointInstance = "Instance"
CLASS_PARENT.Weld = "JointInstance"
CREATABLE.Weld = true
PROPS.JointInstance = { Part0 = true, Part1 = true, C0 = true, C1 = true, Enabled = true }
SIGNAL_NAMES.Player = { CharacterAdded = true, CharacterRemoving = true }
function CFrame.fromMatrix(pos, vX, vY, vZ)
	if getmetatable(pos) ~= V3 or getmetatable(vX) ~= V3 or getmetatable(vY) ~= V3 then error("CFrame.fromMatrix expects Vector3s", 2) end
	if vZ == nil then vZ = vX:Cross(vY).Unit end
	return cfraw(pos.X, pos.Y, pos.Z, { vX.X, vY.X, vZ.X, vX.Y, vY.Y, vZ.Y, vX.Z, vY.Z, vZ.Z })
end
local function modelPivot(m)
	local pp = m._props.PrimaryPart
	if pp then return pp._props.CFrame or CFrame.new() end
	return m._props.WorldPivot or CFrame.new()
end
CLASS_METHODS.Model = CLASS_METHODS.Model or {}
CLASS_METHODS.Model.GetPivot = function(m) return modelPivot(m) end
CLASS_METHODS.Model.PivotTo = function(m, cf)
	if getmetatable(cf) ~= CF then error("Model:PivotTo expects a CFrame", 2) end
	local delta = cf * modelPivot(m):Inverse()
	for _, d in ipairs(METHODS.GetDescendants(m)) do
		if isA(d._class, "BasePart") then d._props.CFrame = delta * (d._props.CFrame or CFrame.new()) end
	end
	if not m._props.PrimaryPart then m._props.WorldPivot = cf end
end
function METHODS.GetAttributeChangedSignal(t, name)
	local map = rawget(t, "_attrSignals")
	if not map then map = {}; rawset(t, "_attrSignals", map) end
	local s = map[name]
	if not s then s = newSignal(); map[name] = s end
	return s
end
local baseSetAttribute = METHODS.SetAttribute
function METHODS.SetAttribute(t, name, v)
	local old = t._attrs[name]
	baseSetAttribute(t, name, v)
	local map = rawget(t, "_attrSignals")
	if map and map[name] and old ~= t._attrs[name] then map[name]:Fire() end
end

-- ---------------------------------------------------------------- test helpers
T.METHODS = METHODS
T.GAME = GAME
T.WS = WS
function T.inst(class, name, parent, props)
	local t = mk(class, name or class)
	stat("instances-created")
	for k, v in pairs(props or {}) do t[k] = v end
	if parent then t.Parent = parent end
	return t
end
function T.rawset(inst, k, v) rawset(inst, k, v) end
function T.rawget(inst, k) return rawget(inst, k) end

end
