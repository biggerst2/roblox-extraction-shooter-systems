--[[ GlassService (ModuleScript)                                                   2026-09-14
	Place:  ServerScriptService.Okenkartan.GlassService      (started by GlassServiceBoot)
	Server-authoritative breakable glass for the Okenkartan Blender build (BUILD_CONTRACT_v2.md 9:
	glass is made IN THE GAME, never as a mesh).

	Panes are real glass Parts tagged "BreakableGlass": InstallOkenkartanBlender.lua makes one per
	windows[] record of every per-item manifest (Material Glass, Transparency 0.35, Reflectance 0,
	CanCollide, CanQuery). There is NO client -> server remote: only server code breaks glass.
	CombatServer.glass_hook.lua (shots, knife) and CrowbarMeleeService.glass.lua (the crowbar's
	crowbar_swing ray fan, one blow per pane per swing) call hit() and continue the ray behind a pane.

	  GlassService.hit(part, pos, dir, damage, attacker) -> "broken" | "damaged" | "ignored" | "limited"
	  GlassService.explode(pos, radius [, attacker])     -> number of panes broken
	  GlassService.resetAll()                            -> number of panes restored (raid reset)
	  GlassService.init()                                -> idempotent; GlassServiceBoot calls it
	  GlassService.onBroken(fn)                          -> fn(part, pos, attacker) after a break (<= 16)

	HP     attribute "HP" (current) and "MaxHP" on the pane; no MaxHP = CONFIG.defaultHP.
	Break  Transparency 1, CanCollide false, CanQuery false, CastShadow false, attribute Broken = true.
	       The values before the break are kept as attributes GlassOrigT / GlassOrigCC /
	       GlassOrigCQ / GlassOrigCS, so resetAll restores them even after a script restart.
	FX     ReplicatedStorage.OkenkartanRemotes.GlassShatter (RemoteEvent, server -> client only):
	       FireClient(player, paneCFrame, paneSize, impactPos, dir) to players within CONFIG.fxRadius.
	Limits per-attacker token bucket on hit() and explode(), a server-wide bucket on FX events,
	       damage clamp, pane size clamp (a mis-tagged wall is ignored).
	Studio-Luau rule: every loop has a hard iteration cap; long loops yield with task.wait().
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local GlassService = {}

GlassService.TAG = "BreakableGlass"
GlassService.CONFIG = {
	defaultHP = 20,            -- MaxHP when the pane carries none
	maxDamagePerHit = 500,
	hitRatePerSec = 60,        -- per attacker; a 16-pellet shotgun through 3 panes = 48 calls
	hitBurst = 96,
	explodeRatePerSec = 8,     -- per attacker
	fxRatePerSec = 40,         -- server-wide shatter events
	fxBurst = 60,
	fxRadius = 600,            -- studs from the impact; farther players get no shards
	maxPaneAxis = 64,          -- a "pane" larger than this on any axis is ignored
	explodeMaxRadius = 64,
	explodeMaxParts = 512,
	capPanes = 60000,
	capPlayers = 200,
	capListeners = 16,
	yieldEvery = 500,
	remoteFolder = "OkenkartanRemotes",
	remoteName = "GlassShatter",
}
local CFG = GlassService.CONFIG

-- the clock; tests replace it
GlassService._now = function()
	return os.clock()
end

local panes = {}             -- [BasePart] = true
local paneCount = 0
local warnedCap = false
local hitBuckets = {}        -- [Player | "world"] = { tokens, last }
local explodeBuckets = {}
local fxBucket = { tokens = CFG.fxBurst, last = -1 }
local listeners = {}
local remote = nil
local started = false

local function finite(v)
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function finiteV3(v)
	return typeof(v) == "Vector3" and finite(v.X) and finite(v.Y) and finite(v.Z)
end

local function keyOf(attacker)
	if typeof(attacker) == "Instance" and attacker:IsA("Player") then
		return attacker
	end
	return "world"
end

local function take(buckets, key, rate, burst)
	local now = GlassService._now()
	local b = buckets[key]
	if not b then
		b = { tokens = burst, last = now }
		buckets[key] = b
	end
	b.tokens = math.min(burst, b.tokens + math.max(0, now - b.last) * rate)
	b.last = now
	if b.tokens >= 1 then
		b.tokens -= 1
		return true
	end
	return false
end

local function isPane(part)
	return typeof(part) == "Instance"
		and part:IsA("BasePart")
		and CollectionService:HasTag(part, GlassService.TAG)
		and part:IsDescendantOf(workspace)
end

local function sizeOk(part)
	local s = part.Size
	return s.X <= CFG.maxPaneAxis and s.Y <= CFG.maxPaneAxis and s.Z <= CFG.maxPaneAxis
end

local function maxHpOf(part)
	local mx = part:GetAttribute("MaxHP")
	if finite(mx) and mx > 0 then
		return mx
	end
	return CFG.defaultHP
end

local function ensureRemote()
	if remote and remote.Parent then
		return remote
	end
	local folder = ReplicatedStorage:FindFirstChild(CFG.remoteFolder)
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = CFG.remoteFolder
		folder.Parent = ReplicatedStorage
	end
	local ev = folder:FindFirstChild(CFG.remoteName)
	if ev and not ev:IsA("RemoteEvent") then
		warn("[Glass] " .. ev:GetFullName() .. " is a " .. ev.ClassName .. ", not a RemoteEvent - no shard FX")
		return nil
	end
	if not ev then
		ev = Instance.new("RemoteEvent")
		ev.Name = CFG.remoteName
		ev.Parent = folder
	end
	remote = ev
	return ev
end

-- the impact point, clamped onto the pane box
local function clampToPane(part, pos)
	if not finiteV3(pos) then
		return part.Position
	end
	local cf, s = part.CFrame, part.Size
	local lp = cf:PointToObjectSpace(pos)
	return cf * Vector3.new(
		math.clamp(lp.X, -s.X / 2, s.X / 2),
		math.clamp(lp.Y, -s.Y / 2, s.Y / 2),
		math.clamp(lp.Z, -s.Z / 2, s.Z / 2))
end

local function sendFx(part, pos, dir)
	local ev = ensureRemote()
	if not ev then
		return 0
	end
	local now = GlassService._now()
	if fxBucket.last < 0 then
		fxBucket.last = now
	end
	fxBucket.tokens = math.min(CFG.fxBurst, fxBucket.tokens + math.max(0, now - fxBucket.last) * CFG.fxRatePerSec)
	fxBucket.last = now
	if fxBucket.tokens < 1 then
		return 0
	end
	fxBucket.tokens -= 1
	local cf, size = part.CFrame, part.Size
	local list = Players:GetPlayers()
	local n = math.min(#list, CFG.capPlayers)
	local r2 = CFG.fxRadius * CFG.fxRadius
	local sent = 0
	for i = 1, n do
		local plr = list[i]
		local char = plr.Character
		local root = char and (char:FindFirstChild("HumanoidRootPart") or char:FindFirstChild("Head"))
		if root and root:IsA("BasePart") then
			local d = root.Position - pos
			if d.X * d.X + d.Y * d.Y + d.Z * d.Z <= r2 then
				ev:FireClient(plr, cf, size, pos, dir)
				sent += 1
			end
		end
	end
	return sent
end

local function saveOriginal(part)
	if part:GetAttribute("GlassOrigT") == nil then
		part:SetAttribute("GlassOrigT", part.Transparency)
		part:SetAttribute("GlassOrigCC", part.CanCollide)
		part:SetAttribute("GlassOrigCQ", part.CanQuery)
		part:SetAttribute("GlassOrigCS", part.CastShadow)
	end
end

local function breakPane(part, pos, dir, attacker)
	saveOriginal(part)
	part:SetAttribute("HP", 0)
	part:SetAttribute("Broken", true)
	part.Transparency = 1
	part.CanCollide = false
	part.CanQuery = false
	part.CastShadow = false
	sendFx(part, pos, dir)
	local n = math.min(#listeners, CFG.capListeners)
	for i = 1, n do
		local ok, err = pcall(listeners[i], part, pos, attacker)
		if not ok then
			warn("[Glass] onBroken listener failed: " .. tostring(err))
		end
	end
end

function GlassService.register(part)
	if not isPane(part) then
		return false
	end
	if panes[part] then
		return true
	end
	if paneCount >= CFG.capPanes then
		if not warnedCap then
			warnedCap = true
			warn(string.format("[Glass] more than %d tagged panes - the rest are not pre-registered", CFG.capPanes))
		end
		return false
	end
	panes[part] = true
	paneCount += 1
	if part:GetAttribute("Broken") ~= true then
		local mx = maxHpOf(part)
		local hp = part:GetAttribute("HP")
		if not finite(hp) or hp <= 0 or hp > mx then
			part:SetAttribute("HP", mx)
		end
	end
	return true
end

function GlassService.hit(part, pos, dir, damage, attacker)
	if not isPane(part) then
		return "ignored"
	end
	if part:GetAttribute("Broken") == true or not sizeOk(part) then
		return "ignored"
	end
	if not finite(damage) or damage <= 0 then
		return "ignored"
	end
	damage = math.min(damage, CFG.maxDamagePerHit)
	if not take(hitBuckets, keyOf(attacker), CFG.hitRatePerSec, CFG.hitBurst) then
		return "limited"
	end
	GlassService.register(part)
	pos = clampToPane(part, pos)
	if finiteV3(dir) and dir.Magnitude > 1e-6 then
		dir = dir.Unit
	else
		dir = part.CFrame.LookVector
	end
	local hp = part:GetAttribute("HP")
	if not finite(hp) then
		hp = maxHpOf(part)
	end
	hp -= damage
	if hp > 0 then
		part:SetAttribute("HP", hp)
		return "damaged"
	end
	breakPane(part, pos, dir, attacker)
	return "broken"
end

function GlassService.explode(pos, radius, attacker)
	if not finiteV3(pos) or not finite(radius) or radius <= 0 then
		return 0
	end
	radius = math.min(radius, CFG.explodeMaxRadius)
	if not take(explodeBuckets, keyOf(attacker), CFG.explodeRatePerSec, CFG.explodeRatePerSec) then
		return 0
	end
	local params = OverlapParams.new()
	params.MaxParts = CFG.explodeMaxParts
	local found = workspace:GetPartBoundsInRadius(pos, radius, params)
	local n = math.min(#found, CFG.explodeMaxParts)
	local broken = 0
	for i = 1, n do
		local p = found[i]
		if isPane(p) and p:GetAttribute("Broken") ~= true and sizeOk(p) then
			GlassService.register(p)
			local away = p.Position - pos
			local dir = (away.Magnitude > 1e-6) and away.Unit or p.CFrame.LookVector
			breakPane(p, clampToPane(p, pos), dir, attacker)
			broken += 1
		end
	end
	return broken
end

function GlassService.resetAll()
	local list = CollectionService:GetTagged(GlassService.TAG)
	if #list > CFG.capPanes then
		warn(string.format("[Glass] resetAll: %d tagged panes, only the first %d are reset", #list, CFG.capPanes))
	end
	local n = math.min(#list, CFG.capPanes)
	local restored = 0
	for i = 1, n do
		local p = list[i]
		if p:IsA("BasePart") then
			if p:GetAttribute("Broken") == true then
				local t = p:GetAttribute("GlassOrigT")
				p.Transparency = finite(t) and t or 0.35
				p.CanCollide = p:GetAttribute("GlassOrigCC") ~= false
				p.CanQuery = p:GetAttribute("GlassOrigCQ") ~= false
				p.CastShadow = p:GetAttribute("GlassOrigCS") ~= false
				p:SetAttribute("Broken", false)
				restored += 1
			end
			p:SetAttribute("HP", maxHpOf(p))
		end
		if i % CFG.yieldEvery == 0 then
			task.wait()
		end
	end
	return restored
end

function GlassService.onBroken(fn)
	if type(fn) ~= "function" or #listeners >= CFG.capListeners then
		return false
	end
	table.insert(listeners, fn)
	return true
end

function GlassService.stats()
	return { panes = paneCount, started = started }
end

function GlassService.init()
	if started then
		return GlassService
	end
	started = true
	ensureRemote()
	local list = CollectionService:GetTagged(GlassService.TAG)
	local n = math.min(#list, CFG.capPanes + 1)
	for i = 1, n do
		GlassService.register(list[i])
		if i % CFG.yieldEvery == 0 then
			task.wait()
		end
	end
	CollectionService:GetInstanceAddedSignal(GlassService.TAG):Connect(function(inst)
		GlassService.register(inst)
	end)
	CollectionService:GetInstanceRemovedSignal(GlassService.TAG):Connect(function(inst)
		if panes[inst] then
			panes[inst] = nil
			paneCount -= 1
		end
	end)
	Players.PlayerRemoving:Connect(function(plr)
		hitBuckets[plr] = nil
		explodeBuckets[plr] = nil
	end)
	return GlassService
end

return GlassService
