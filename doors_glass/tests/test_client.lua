-- test_client.lua: GlassClient shard FX (count, local-only flags, gravity, spin, floor, fade,
-- Destroy within 2 s, the global cap of 200, malformed payloads, the placeholder sound).
local T = __TEST
T.fakeClock = true
T.client = true
__HARNESS.generalRays = true
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local remF = T.inst("Folder", "OkenkartanRemotes", RS)
local remote = T.inst("RemoteEvent", "GlassShatter", remF)
T.inst("Part", "Floor", workspace, { Size = Vector3.new(400, 1, 400), CFrame = CFrame.new(0, -0.5, 0), Anchored = true })
local me = T.inst("Model", "Me", workspace)
T.inst("Part", "HumanoidRootPart", me, { Size = Vector3.new(2, 2, 1), CFrame = CFrame.new(0, 3, 8), Anchored = true })
T.addPlayer("Me", me)

__SCRIPTS.GlassClient(T.inst("LocalScript", "OkenkartanGlassClient"))
local shards = workspace:FindFirstChild("OkenkartanGlassShards")
check("client: shard folder created", shards ~= nil)
local function nShards() return #shards:GetChildren() end
local function step(seconds)
	local frames = math.floor(seconds * 60 + 0.5)
	local minY = math.huge
	for _ = 1, frames do
		T.advance(1 / 60)
		RunService.Heartbeat:Fire(1 / 60)
		for _, s in ipairs(shards:GetChildren()) do
			if s.Position.Y < minY then minY = s.Position.Y end
		end
	end
	return minY
end

do
	remote.OnClientEvent:Fire(CFrame.new(0, 4, 0), Vector3.new(4, 3, 0.15), Vector3.new(0.5, 4, 0), Vector3.new(0, 0, -1))
	local n = nShards()
	check("client: a 4 x 3 pane -> 8 shards (6..14)", n == 8, n)
	local flagsOk, thinOk = true, true
	for _, s in ipairs(shards:GetChildren()) do
		if not (s.Anchored == true and s.CanCollide == false and s.CanQuery == false and s.CanTouch == false
			and s.CastShadow == false and s.Material == Enum.Material.Glass) then flagsOk = false end
		if not (s.Size.Z < 0.1 and s.Size.X <= 1 and s.Size.Y <= 1.5) then thinOk = false end
	end
	check("client: shards are local FX (anchored, no collide/query/touch/shadow, Glass)", flagsOk)
	check("client: shards are thin pieces of the pane's cells", thinOk)
	local y0, right0 = 0, {}
	for i, s in ipairs(shards:GetChildren()) do
		y0 += s.Position.Y
		right0[i] = s.CFrame.RightVector
	end
	local minY = step(0.5)
	local y1, spun = 0, 0
	for i, s in ipairs(shards:GetChildren()) do
		y1 += s.Position.Y
		if (s.CFrame.RightVector - right0[i]).Magnitude > 1e-3 then spun += 1 end
	end
	check("client: shards fall", y1 < y0, string.format("%.2f -> %.2f", y0, y1))
	check("client: shards spin", spun == nShards() and spun == 8, spun)
	local minY2 = step(0.4)
	check("client: shards never sink through the floor under the pane", math.min(minY, minY2) >= -1e-6, math.min(minY, minY2))
	local faded = 0
	for _, s in ipairs(shards:GetChildren()) do
		if s.Transparency > 0.35 then faded += 1 end
	end
	check("client: shards fade", faded == nShards() and faded > 0, faded)
	step(0.9)
	check("client: every shard is gone by 1.8 s (< 2 s)", nShards() == 0, nShards())
end

do
	for _ = 1, 40 do
		remote.OnClientEvent:Fire(CFrame.new(20, 6, 0), Vector3.new(12, 9, 0.15), Vector3.new(20, 6, 0), Vector3.new(0, 0, -1))
	end
	check("client: global cap of 200 live shards", nShards() == 200, nShards())
	step(1.8)
	check("client: a capped burst clears too", nShards() == 0, nShards())
end

do
	remote.OnClientEvent:Fire(CFrame.new(0, 2, 0), Vector3.new(1, 1, 0.15), nil, nil)
	check("client: a 1 x 1 pane -> 6 shards", nShards() == 6, nShards())
	step(1.8)
	remote.OnClientEvent:Fire(CFrame.new(0, 6, 0), Vector3.new(0.15, 9, 12), Vector3.new(0, 6, 0), Vector3.new(1, 0, 0))
	check("client: a 12 x 9 pane (thin on X) -> 14 shards", nShards() == 14, nShards())
	step(1.8)
	remote.OnClientEvent:Fire(CFrame.new(0, 6, 0), Vector3.new(100, 9, 0.15), nil, nil)
	remote.OnClientEvent:Fire("junk", Vector3.new(1, 1, 1), nil, nil)
	remote.OnClientEvent:Fire(CFrame.new(0, 6, 0), Vector3.new(0 / 0, 1, 1), nil, nil)
	remote.OnClientEvent:Fire(CFrame.new(0, 6, 0), Vector3.new(-1, 1, 1), nil, nil)
	check("client: oversize / malformed payloads make no shards", nShards() == 0, nShards())
	check("client: the placeholder sound id creates no Sound", (__HARNESS.stats["new:Sound"] or 0) == 0)
end

do
	remote.OnClientEvent:Fire(CFrame.new(0, 4, 0), Vector3.new(4, 3, 0.15), nil, nil)
	T.advance(2.0)
	check("client: Debris removes shards by 2 s even without Heartbeat", nShards() == 0, nShards())
	RunService.Heartbeat:Fire(1 / 60)
	remote.OnClientEvent:Fire(CFrame.new(0, 4, 0), Vector3.new(4, 3, 0.15), nil, nil)
	check("client: the live list drops Debris-destroyed shards", nShards() == 8, nShards())
	step(1.8)
end

do
	__SCRIPTS.GlassClientSound(T.inst("LocalScript", "OkenkartanGlassClientSound"))
	local before = __HARNESS.stats["new:Sound"] or 0
	remote.OnClientEvent:Fire(CFrame.new(0, 4, 0), Vector3.new(4, 3, 0.15), nil, nil)
	check("client: a real SHATTER_SOUND_ID plays one Sound per shatter",
		(__HARNESS.stats["new:Sound"] or 0) - before == 1 and (__HARNESS.stats["sound-play"] or 0) == 1)
end

finish("client")
