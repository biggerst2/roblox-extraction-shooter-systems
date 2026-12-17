-- test_crowbar.lua (2026-09-14, review v2 MAJOR 1): the crowbar (kofot) breaks BreakableGlass.
-- The live game sends a crowbar hit as its own remote, crowbar_swing, handled by
-- ServerScriptService.Raid.CrowbarMeleeService (not CombatServer's combat_fire, whose melee = true path
-- is the knife). Here: the PATCHED copy CrowbarMeleeService.glass.lua with its services mocked, driven
-- through its own crowbar_draw / crowbar_swing handlers, so every hit comes from the service's real ray
-- fan and the REAL CrowbarSwing module (RANGE 6.5 from the head, 7 yaws x 2 pitches over +-ARC_DEG 42,
-- DAMAGE 42). The unpatched live original (tests/fixtures/crowbar) for contrast.
local T = __TEST
T.fakeClock = true
__HARNESS.generalRays = true
local RS = game:GetService("ReplicatedStorage")
local SSS = game:GetService("ServerScriptService")
local CS = game:GetService("CollectionService")

-- task.spawn runs the outer level and QUEUES nested spawns: the service's drawn-guard (a loop that lives
-- as long as the crowbar is drawn) is spawned from inside the draw thread and is never run by the stub.
local realSpawn = task.spawn
local spawnDepth, queuedSpawns = 0, 0
task.spawn = function(f, ...)
	if spawnDepth > 0 then
		queuedSpawns += 1
		return nil
	end
	spawnDepth += 1
	local ok, err = pcall(f, ...)
	spawnDepth -= 1
	if not ok then
		error(err, 0)
	end
	return nil
end

local REM = { handlers = {} }
local BUSY = false
local ACTIVE_SLOT = nil -- a gear weapon in the hand; setActive(nil) holsters it and sets busy, like EquipmentVisuals
local CALLS = { down = 0, fireShot = 0, fire = 0, setBusy = 0 }
local function mockModule(parent, name, fn)
	local m = T.inst("ModuleScript", name, parent)
	__MODULE_FUNCS[name] = fn
	return m
end
local shared = T.inst("Folder", "Shared", RS)
local net = T.inst("Folder", "Net", shared)
mockModule(net, "Remotes", function()
	return {
		declare = function() end,
		onServer = function(name, _spec, handler) REM.handlers[name] = handler end,
		fireClient = function() end,
		fireAllExcept = function() end,
	}
end)
mockModule(T.inst("Folder", "Config", shared), "Balance", function() return { damage = function(dmg) return dmg end } end)
T.inst("ModuleScript", "CrowbarSwing", T.inst("Folder", "Util", shared)) -- the REAL live module (run_tests.mjs registers it)
local raid = T.inst("Folder", "Raid", SSS)
mockModule(raid, "CrowbarBuild", function()
	return { build = function(name)
		local m = Instance.new("Model")
		m.Name = name
		local grip = Instance.new("Part")
		grip.Name = "Grip"
		grip.Size = Vector3.new(0.3, 0.3, 1.2)
		grip.CanCollide = false
		grip.CanQuery = false
		grip.Parent = m
		m.PrimaryPart = grip
		return m
	end }
end)
mockModule(raid, "GearService", function()
	return {
		isBusy = function() return BUSY end,
		activeWeapon = function() return ACTIVE_SLOT end,
		setActive = function(_, slot)
			if slot == nil and ACTIVE_SLOT ~= nil then
				ACTIVE_SLOT = nil
				BUSY = true
			end
			return true
		end,
		setBusy = function() CALLS.setBusy += 1 end,
		onChanged = function() end,
	}
end)
mockModule(raid, "DownService", function()
	return { damage = function(hum, dmg)
		CALLS.down += 1
		hum.Health = math.max(0, hum.Health - dmg)
		return hum.Health <= 0 and "killed" or "hit"
	end }
end)
mockModule(raid, "ProgressionService", function() return { awardKill = function() return 10, false end } end)
mockModule(raid, "QuestService", function() return { noteKill = function() end } end)
mockModule(raid, "HitRouter", function()
	return { fireShot = function() CALLS.fireShot += 1 end, fire = function() CALLS.fire += 1 end }
end)
mockModule(raid, "PartyService", function() return { same = function() return false end } end)
local okFolder = T.inst("Folder", "Okenkartan", SSS)
T.inst("ModuleScript", "GlassService", okFolder) -- the real GlassService (run_tests.mjs registers it)

-- the swinger at the origin, facing -z; head at y 4.5
local swingerChar = T.inst("Model", "Swinger", workspace)
T.inst("Humanoid", "Humanoid", swingerChar)
T.inst("Part", "HumanoidRootPart", swingerChar, { Size = Vector3.new(2, 2, 1), CFrame = CFrame.new(0, 3, 0), Anchored = true, CanCollide = false })
local headPart = T.inst("Part", "Head", swingerChar, { Size = Vector3.new(1, 1, 1), CFrame = CFrame.new(0, 4.5, 0), Anchored = true })
T.inst("Part", "RightHand", swingerChar, { Size = Vector3.new(0.5, 0.5, 0.5), CFrame = CFrame.new(1, 3, -0.5), Anchored = true })
local swinger = T.addPlayer("Swinger", swingerChar)

-- a dummy behind the glass line: torso face at z = -3.5 (inside RANGE 6.5 from the head)
local dummy = T.inst("Model", "Dummy", workspace)
local dhum = T.inst("Humanoid", "Humanoid", dummy)
local torso = T.inst("Part", "Torso", dummy, { Size = Vector3.new(2, 2, 1), CFrame = CFrame.new(0, 4.5, -4), Anchored = true })

local panesMade = {}
local function paneAt(name, cf, hp, size)
	local p = T.inst("Part", name, workspace, { Size = size or Vector3.new(4, 4, 0.15), CFrame = cf,
		Anchored = true, CanCollide = true, CanQuery = true, Transparency = 0.35, Material = Enum.Material.Glass })
	p:SetAttribute("MaxHP", hp)
	p:SetAttribute("HP", hp)
	CS:AddTag(p, "BreakableGlass")
	panesMade[#panesMade + 1] = p
	return p
end
local function reset()
	for _, p in ipairs(panesMade) do
		p:Destroy()
	end
	table.clear(panesMade)
	dhum.Health = 100
	torso.CFrame = CFrame.new(0, 4.5, -4)
end
local function shatterEvents()
	local n = 0
	for _, f in ipairs(T.fired) do
		if f.ev.Name == "GlassShatter" then
			n += 1
		end
	end
	return n
end
local function swing(side)
	T.advance(1) -- past CrowbarSwing.COOLDOWN
	REM.handlers.crowbar_swing(swinger, Vector3.new(0, 0, -1), side or 1)
end
local function load(scriptKey, label)
	table.clear(REM.handlers)
	__SCRIPTS[scriptKey](T.inst("Script", "CrowbarMeleeService", raid))
	check(label .. ": registers crowbar_draw and crowbar_swing", type(REM.handlers.crowbar_draw) == "function"
		and type(REM.handlers.crowbar_swing) == "function")
	swinger:SetAttribute("CrowbarDrawn", false)
	REM.handlers.crowbar_draw(swinger, true)
	check(label .. ": the crowbar is drawn (CrowbarDrawn on the player, CrowbarMelee in the hand)",
		swinger:GetAttribute("CrowbarDrawn") == true and swingerChar:FindFirstChild("CrowbarMelee") ~= nil)
end

-- ============================================================ the patched copy
load("CrowbarPatched", "crowbar patched")
do
	local CrowbarSwing = require(shared.Util.CrowbarSwing)
	check("crowbar: the real CrowbarSwing constants (RANGE 6.5, ARC_DEG 42, DAMAGE 42)",
		CrowbarSwing.RANGE == 6.5 and CrowbarSwing.ARC_DEG == 42 and CrowbarSwing.DAMAGE == 42)
end

do
	reset()
	local d0 = CALLS.down
	swing(1)
	check("crowbar: no glass - the fan hits the dummy once for 42", dhum.Health == 58 and CALLS.down == d0 + 1, dhum.Health)
end

do
	reset()
	local p = paneAt("Pane20", CFrame.new(0, 4.5, -2), 20)
	local ev0 = shatterEvents()
	swing(-1)
	check("crowbar: the swing breaks a 20 HP pane", p:GetAttribute("Broken") == true and p.CanQuery == false and p.CanCollide == false)
	check("crowbar: ... one shatter event for the pane (one blow, not one per ray)", shatterEvents() - ev0 == 1, shatterEvents() - ev0)
	check("crowbar: ... and reaches the dummy behind the broken pane", dhum.Health == 58, dhum.Health)
end

do
	reset()
	-- every one of the 14 rays reaches this 4-wide pane 2 studs out (2 * tan 42 = 1.8 < 2)
	local p = paneAt("Pane100", CFrame.new(0, 4.5, -2), 100)
	swing(1)
	check("crowbar: a 100 HP pane takes ONE blow of 42 per swing, not one per ray", p:GetAttribute("HP") == 58 and p:GetAttribute("Broken") ~= true, p:GetAttribute("HP"))
	check("crowbar: ... and intact glass stops the crowbar (dummy untouched)", dhum.Health == 100, dhum.Health)
	swing(-1)
	check("crowbar: second swing -> 16 HP", p:GetAttribute("HP") == 16 and p:GetAttribute("Broken") ~= true, p:GetAttribute("HP"))
	swing(1)
	check("crowbar: third swing breaks it and reaches the dummy", p:GetAttribute("Broken") == true and dhum.Health == 58, dhum.Health)
end

do
	reset()
	-- 1-wide panes 3 studs out at 36 degrees left and right, facing the head: only the +-42 degree rays of
	-- the fan reach them (half width atan(0.5 / 3) = 9.5 degrees); the centre ray never does
	local hp = headPart.Position
	local function side(s)
		local a = math.rad(36)
		local pos = hp + Vector3.new(s * 3 * math.sin(a), 0, -3 * math.cos(a))
		return paneAt("Side" .. s, CFrame.lookAt(pos, hp), 20, Vector3.new(1, 4, 0.15))
	end
	local l, r = side(-1), side(1)
	local q = RaycastParams.new()
	q.FilterType = Enum.RaycastFilterType.Exclude
	q.FilterDescendantsInstances = { swingerChar }
	local centre = workspace:Raycast(hp, Vector3.new(0, 0, -6.5), q)
	check("crowbar: (setup) the centre ray does not touch the side panes", centre == nil or (centre.Instance ~= l and centre.Instance ~= r),
		centre and centre.Instance.Name)
	swing(1)
	check("crowbar: the edge rays of the fan break panes to the left AND the right", l:GetAttribute("Broken") == true and r:GetAttribute("Broken") == true,
		tostring(l:GetAttribute("Broken")) .. "/" .. tostring(r:GetAttribute("Broken")))
end

do
	reset()
	local p = paneAt("Far", CFrame.new(0, 4.5, -7.5), 20)
	torso.CFrame = CFrame.new(0, 4.5, -20)
	swing(1)
	check("crowbar: a pane beyond RANGE 6.5 is untouched", p:GetAttribute("HP") == 20 and p:GetAttribute("Broken") ~= true, p:GetAttribute("HP"))
end

do
	reset()
	local ps = { paneAt("Row1", CFrame.new(0, 4.5, -1.2), 20), paneAt("Row2", CFrame.new(0, 4.5, -2.0), 20), paneAt("Row3", CFrame.new(0, 4.5, -2.8), 20) }
	swing(-1)
	check("crowbar: three 20 HP panes in a row break and the dummy behind them is hit",
		ps[1]:GetAttribute("Broken") == true and ps[2]:GetAttribute("Broken") == true and ps[3]:GetAttribute("Broken") == true and dhum.Health == 58, dhum.Health)
end

do
	reset()
	local GS = require(okFolder.GlassService)
	local tank = paneAt("Tank", CFrame.new(0, 4.5, 40), 1e9)
	T.advance(1)
	local limited = 0
	for _ = 1, 200 do
		if GS.hit(tank, tank.Position, Vector3.new(0, 0, 1), 1, swinger) == "limited" then
			limited += 1
		end
	end
	local p = paneAt("Limited", CFrame.new(0, 4.5, -2), 20)
	REM.handlers.crowbar_swing(swinger, Vector3.new(0, 0, -1), 1) -- no T.advance: the bucket stays empty
	check("crowbar: a rate-limited blow leaves the pane intact AND stops the crowbar",
		limited > 0 and p:GetAttribute("HP") == 20 and p:GetAttribute("Broken") ~= true and dhum.Health == 100, dhum.Health)
end

do
	-- the draw wait has a hard round cap: with GearService busy forever and a frozen clock the original
	-- while-loop (isBusy and os.clock() < deadline) would never end in this harness
	-- (draw refuses outright while busy; the wait runs after it holsters an active weapon, which sets busy)
	table.clear(REM.handlers)
	__SCRIPTS.CrowbarPatched(T.inst("Script", "CrowbarMeleeService", raid))
	swinger:SetAttribute("CrowbarDrawn", false)
	ACTIVE_SLOT = 1
	local w0 = __HARNESS.stats["task.wait"] or 0
	REM.handlers.crowbar_draw(swinger, true)
	local waits = (__HARNESS.stats["task.wait"] or 0) - w0
	BUSY = false
	ACTIVE_SLOT = nil
	check("crowbar: draw's busy wait ends after DRAW_WAIT_ROUNDS (100) on a frozen clock", waits == 100, waits)
	check("crowbar: the drawn guard was spawned (queued by this harness, never run)", queuedSpawns >= 1, queuedSpawns)
end

do
	okFolder.Name = "Okenkartan_off"
	load("CrowbarPatched", "crowbar patched, no GlassService")
	reset()
	local p = paneAt("NoService", CFrame.new(0, 4.5, -2), 20)
	swing(1)
	check("crowbar: without GlassService the glass stops the swing and nothing breaks",
		p:GetAttribute("HP") == 20 and p:GetAttribute("Broken") ~= true and dhum.Health == 100, dhum.Health)
	okFolder.Name = "Okenkartan"
end

-- ============================================================ the unpatched live original
do
	load("CrowbarOriginal", "crowbar original")
	reset()
	swing(1)
	check("original: no glass - same damage as the patched copy", dhum.Health == 58, dhum.Health)
	reset()
	local p = paneAt("OriginalPane", CFrame.new(0, 4.5, -2), 20)
	swing(-1)
	check("original: the live service cannot break glass (the bug the copy fixes)",
		p:GetAttribute("HP") == 20 and p:GetAttribute("Broken") ~= true and dhum.Health == 100, dhum.Health)
end

task.spawn = realSpawn
finish("crowbar")
