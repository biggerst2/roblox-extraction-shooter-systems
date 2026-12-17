--[[ OkenkartanGlassClient (LocalScript)                                            2026-09-14
	Place: StarterPlayer.StarterPlayerScripts.OkenkartanGlassClient
	Local-only shard FX for GlassService. On ReplicatedStorage.OkenkartanRemotes.GlassShatter
	(paneCFrame, paneSize, impact, dir): 6..14 thin shards cut from the pane rectangle, thrown along
	the shot and away from the impact, gravity, spin, a damped bounce on the floor under the pane,
	fade, Destroy within 2 s (Debris is the safety net). Global cap 200 live shards: the oldest go
	first. Shards are Anchored with CanCollide/CanQuery/CanTouch false: they never touch a
	character and never block a ray. Nothing is sent to the server.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")

local PLACEHOLDER_SOUND_ID = "rbxassetid://0"
-- PLACEHOLDER_SHATTER_SOUND: put an uploaded, moderated shatter sound id here. While it equals the
-- placeholder no Sound is created at all.
local SHATTER_SOUND_ID = PLACEHOLDER_SOUND_ID

local MAX_LIVE = 200
local MIN_SHARDS, MAX_SHARDS = 6, 14
local LIFE_MIN, LIFE_MAX = 1.2, 1.75
local HARD_LIFE = 2.0
local MAX_PANE_AXIS = 64
local MAX_FX_DISTANCE = 700
local FLOOR_RAY = 80
local GLASS_COLOR = Color3.fromRGB(172, 198, 212)
local BOOT_WAIT = 30

local remFolder = ReplicatedStorage:FindFirstChild("OkenkartanRemotes")
	or ReplicatedStorage:WaitForChild("OkenkartanRemotes", BOOT_WAIT)
local remote = remFolder and (remFolder:FindFirstChild("GlassShatter") or remFolder:WaitForChild("GlassShatter", BOOT_WAIT))
if not (remote and remote:IsA("RemoteEvent")) then
	warn("[GlassClient] ReplicatedStorage.OkenkartanRemotes.GlassShatter saknas - inga skarvor i denna plats")
	return
end

local shardFolder = Instance.new("Folder")
shardFolder.Name = "OkenkartanGlassShards"
shardFolder.Parent = workspace

local live = {}            -- oldest first
local rng = Random.new()

local function killOldest()
	local s = table.remove(live, 1)
	if s then
		s.part:Destroy()
	end
end

local function finiteV3(v)
	return typeof(v) == "Vector3" and v.X == v.X and v.Y == v.Y and v.Z == v.Z
		and math.abs(v.X) < 1e7 and math.abs(v.Y) < 1e7 and math.abs(v.Z) < 1e7
end

local function floorUnder(origin)
	local filter = { shardFolder }
	local plist = Players:GetPlayers()
	for i = 1, math.min(#plist, 100) do
		local c = plist[i].Character
		if c then
			table.insert(filter, c)
		end
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = filter
	local r = workspace:Raycast(origin, Vector3.new(0, -FLOOR_RAY, 0), params)
	return r and r.Position.Y or (origin.Y - FLOOR_RAY)
end

local function playSound(pos)
	if SHATTER_SOUND_ID == PLACEHOLDER_SOUND_ID then
		return
	end
	local att = Instance.new("Attachment")
	att.Parent = workspace.Terrain
	att.WorldPosition = pos
	local snd = Instance.new("Sound")
	snd.SoundId = SHATTER_SOUND_ID
	snd.Volume = 0.8
	snd.RollOffMaxDistance = 180
	snd.PlaybackSpeed = rng:NextNumber(0.92, 1.08)
	snd.Parent = att
	snd:Play()
	Debris:AddItem(att, HARD_LIFE)
end

local function onShatter(cf, size, impact, dir)
	if typeof(cf) ~= "CFrame" or not finiteV3(size) then
		return
	end
	if size.X <= 0 or size.Y <= 0 or size.Z <= 0
		or size.X > MAX_PANE_AXIS or size.Y > MAX_PANE_AXIS or size.Z > MAX_PANE_AXIS then
		return
	end
	local cam = workspace.CurrentCamera
	if cam and (cam.CFrame.Position - cf.Position).Magnitude > MAX_FX_DISTANCE then
		return
	end
	if not finiteV3(impact) then
		impact = cf.Position
	end
	if not finiteV3(dir) or dir.Magnitude < 1e-6 then
		dir = cf.LookVector
	end
	dir = dir.Unit

	-- the pane's thin axis is its thickness; the other two span the rectangle (a x b)
	local uAxis, vAxis, tAxis, a, b, thick
	if size.X <= size.Y and size.X <= size.Z then
		tAxis, thick = Vector3.new(1, 0, 0), size.X
		uAxis, a = Vector3.new(0, 0, 1), size.Z
		vAxis, b = Vector3.new(0, 1, 0), size.Y
	elseif size.Z <= size.X and size.Z <= size.Y then
		tAxis, thick = Vector3.new(0, 0, 1), size.Z
		uAxis, a = Vector3.new(1, 0, 0), size.X
		vAxis, b = Vector3.new(0, 1, 0), size.Y
	else
		tAxis, thick = Vector3.new(0, 1, 0), size.Y
		uAxis, a = Vector3.new(1, 0, 0), size.X
		vAxis, b = Vector3.new(0, 0, 1), size.Z
	end
	local n = math.clamp(math.floor(6 + (a * b) / 6 + 0.5), MIN_SHARDS, MAX_SHARDS)
	local cols = math.clamp(math.ceil(math.sqrt(n * a / math.max(b, 0.1))), 1, n)
	local rows = math.ceil(n / cols)
	local cw, ch = a / cols, b / rows

	-- make room under the global cap: the oldest shards go first
	local over = #live + n - MAX_LIVE
	for _ = 1, math.clamp(over, 0, MAX_LIVE) do
		killOldest()
	end

	local rot = cf.Rotation
	local floorY = floorUnder(cf * (vAxis * (-b / 2 + 0.05)))
	local tSize = math.max(thick * 0.6, 0.05)
	for k = 1, n do
		local r = (k - 1) // cols
		local c = (k - 1) % cols
		local lu = -a / 2 + (c + 0.5) * cw + rng:NextNumber(-0.2, 0.2) * cw
		local lv = -b / 2 + (r + 0.5) * ch + rng:NextNumber(-0.2, 0.2) * ch
		local worldPos = cf * (uAxis * lu + vAxis * lv)
		local su = math.max(cw * rng:NextNumber(0.45, 0.9), 0.1)
		local sv = math.max(ch * rng:NextNumber(0.45, 0.9), 0.1)

		local part = Instance.new("Part")
		part.Name = "Shard"
		part.Anchored = true
		part.CanCollide = false
		part.CanQuery = false
		part.CanTouch = false
		part.CastShadow = false
		part.Material = Enum.Material.Glass
		part.Color = GLASS_COLOR
		part.Transparency = 0.35
		part.Reflectance = 0
		part.Size = uAxis * su + vAxis * sv + tAxis * tSize
		part.CFrame = CFrame.new(worldPos) * rot
		part.Parent = shardFolder
		Debris:AddItem(part, HARD_LIFE)

		local away = worldPos - impact
		local awayU = (away.Magnitude > 1e-3) and away.Unit or dir
		local vel = dir * rng:NextNumber(5, 12) + awayU * rng:NextNumber(2, 6) + Vector3.new(0, rng:NextNumber(0, 4), 0)
		local axis = Vector3.new(rng:NextNumber(-1, 1), rng:NextNumber(-1, 1), rng:NextNumber(-1, 1))
		if axis.Magnitude < 1e-3 then
			axis = Vector3.new(0, 1, 0)
		end
		table.insert(live, {
			part = part, pos = worldPos, rot = rot, vel = vel, axis = axis.Unit,
			spin = rng:NextNumber(4, 12), age = 0, life = rng:NextNumber(LIFE_MIN, LIFE_MAX),
			floorY = floorY, half = math.max(su, sv) * 0.25,
		})
	end
	playSound(impact)
end

remote.OnClientEvent:Connect(onShatter)

RunService.Heartbeat:Connect(function(dt)
	if #live == 0 then
		return
	end
	dt = math.clamp(dt, 0, 0.1)
	local g = workspace.Gravity
	local i = #live
	for _ = 1, MAX_LIVE + 32 do
		if i < 1 then
			break
		end
		local s = live[i]
		s.age += dt
		if s.age >= s.life or s.part.Parent == nil then
			table.remove(live, i)
			s.part:Destroy()
		else
			s.vel = s.vel - Vector3.new(0, g * dt, 0)
			local p = s.pos + s.vel * dt
			if p.Y < s.floorY + s.half then
				p = Vector3.new(p.X, s.floorY + s.half, p.Z)
				s.vel = Vector3.new(s.vel.X * 0.45, math.abs(s.vel.Y) * 0.2, s.vel.Z * 0.45)
				s.spin *= 0.5
			end
			s.pos = p
			s.rot = s.rot * CFrame.fromAxisAngle(s.axis, s.spin * dt)
			s.part.CFrame = CFrame.new(p) * s.rot
			local fadeStart = s.life * 0.45
			local f = math.clamp((s.age - fadeStart) / math.max(s.life - fadeStart, 1e-3), 0, 1)
			s.part.Transparency = 0.35 + 0.65 * f
		end
		i -= 1
	end
end)
