-- test_combat.lua: the PATCHED CombatServer copy with its services mocked. Shots and the KNIFE (combat_fire
-- with melee = true; the crowbar is its own remote crowbar_swing, see test_crowbar.lua)
-- through breakable panes, the 3-pane cap, range, pellets, GlassService absent, and the
-- unpatched original for contrast.
local T = __TEST
T.fakeClock = true
__HARNESS.generalRays = true
local RS = game:GetService("ReplicatedStorage")
local SSS = game:GetService("ServerScriptService")
local CS = game:GetService("CollectionService")

local REM = { handlers = {} }
local WEAPON = {}
local CALLS = { fireShot = 0, fire = 0, down = 0, awardKill = 0 }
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
		fireAllExcept = function() end,
		fireClient = function() end,
	}
end)
mockModule(T.inst("Folder", "Config", shared), "Balance", function() return { damage = function(dmg) return dmg end } end)
mockModule(T.inst("Folder", "Util", shared), "WeaponSfx", function() return { classOf = function() return "rifle" end } end)
local raid = T.inst("Folder", "Raid", SSS)
mockModule(raid, "LootContainerService", function() return { drop = function() end } end)
mockModule(raid, "ConsumedTracker", function() return { add = function() end } end)
mockModule(raid, "GearService", function()
	return {
		isBusy = function() return false end,
		activeWeapon = function() return 1, { uid = "u1" }, WEAPON end,
		consumeShot = function() return true, WEAPON, { uid = "u1", def = "test_weapon" } end,
		sync = function() end,
	}
end)
mockModule(raid, "DownService", function()
	return { damage = function(hum, dmg)
		CALLS.down += 1
		hum.Health = math.max(0, hum.Health - dmg)
		return hum.Health <= 0 and "killed" or "hit"
	end }
end)
mockModule(raid, "ProgressionService", function() return { awardKill = function() CALLS.awardKill += 1; return 10, false end } end)
mockModule(raid, "QuestService", function() return { noteKill = function() end } end)
mockModule(raid, "HitRouter", function()
	return { fireShot = function() CALLS.fireShot += 1 end, fire = function() CALLS.fire += 1 end }
end)
mockModule(raid, "PartyService", function() return { same = function() return false end } end)
local okFolder = T.inst("Folder", "Okenkartan", SSS)
T.inst("ModuleScript", "GlassService", okFolder) -- the real GlassService (compiled by run_tests.mjs)

local shooterChar = T.inst("Model", "Shooter", workspace)
T.inst("Humanoid", "Humanoid", shooterChar)
T.inst("Part", "Head", shooterChar, { Size = Vector3.new(1, 1, 1), CFrame = CFrame.new(0, 5, 0), Anchored = true })
T.inst("Part", "HumanoidRootPart", shooterChar, { Size = Vector3.new(2, 2, 1), CFrame = CFrame.new(0, 3, 0), Anchored = true })
local shooter = T.addPlayer("Shooter", shooterChar)

local dummy = T.inst("Model", "Dummy", workspace)
local dhum = T.inst("Humanoid", "Humanoid", dummy)
local torso = T.inst("Part", "Torso", dummy, { Size = Vector3.new(2, 2, 1), CFrame = CFrame.new(0, 5, -20), Anchored = true })

local panesMade = {}
local function paneAt(name, z, hp)
	local p = T.inst("Part", name, workspace, { Size = Vector3.new(4, 4, 0.15), CFrame = CFrame.new(0, 5, z),
		Anchored = true, CanCollide = true, CanQuery = true, Transparency = 0.35 })
	p:SetAttribute("MaxHP", hp)
	p:SetAttribute("HP", hp)
	CS:AddTag(p, "BreakableGlass")
	panesMade[#panesMade + 1] = p
	return p
end
local function clearPanes()
	for _, p in ipairs(panesMade) do p:Destroy() end
	table.clear(panesMade)
	dhum.Health = 100
end
local function rifle()
	table.clear(WEAPON)
	WEAPON.damage = 30; WEAPON.pellets = 1; WEAPON.range = 300; WEAPON.ammo = "ammo_rifle"
	WEAPON.ammoPen = 3; WEAPON.rpm = 600; WEAPON.auto = true
end
local function knife()
	table.clear(WEAPON)
	WEAPON.damage = 30; WEAPON.melee = true; WEAPON.rpm = 60; WEAPON.auto = false
end
local function shoot()
	T.advance(3)
	REM.handlers.combat_fire(shooter, Vector3.new(0, 5, 0), Vector3.new(0, 0, -1), nil)
end
local function shatterEvents()
	local n = 0
	for _, f in ipairs(T.fired) do if f.ev.Name == "GlassShatter" then n += 1 end end
	return n
end

__SCRIPTS.CombatPatched(T.inst("Script", "CombatServer"))
check("combat: patched copy registers combat_fire", type(REM.handlers.combat_fire) == "function")

do
	rifle(); clearPanes()
	shoot()
	check("combat: no glass - the dummy takes the rifle damage", dhum.Health == 70, dhum.Health)
	check("combat: HitRouter.fire for the machine-style target", CALLS.fire == 1 and CALLS.fireShot == 1, CALLS.fire)
end

do
	rifle(); clearPanes()
	local p = paneAt("Pane20", -10, 20)
	local ev0 = shatterEvents()
	shoot()
	check("combat: the shot breaks a 20 HP pane", p:GetAttribute("Broken") == true and p.CanQuery == false)
	check("combat: ... and continues into the dummy behind it", dhum.Health == 70, dhum.Health)
	check("combat: ... and the shooter gets the shard event", shatterEvents() - ev0 == 1, shatterEvents() - ev0)
end

do
	rifle(); clearPanes()
	local p = paneAt("Pane100", -10, 100)
	shoot()
	check("combat: an intact pane is damaged, not broken", p:GetAttribute("HP") == 70 and p:GetAttribute("Broken") ~= true, p:GetAttribute("HP"))
	check("combat: a bullet passes a damaged pane too", dhum.Health == 70, dhum.Health)
end

do
	rifle(); clearPanes()
	local ps = { paneAt("Q1", -6, 100), paneAt("Q2", -8, 100), paneAt("Q3", -10, 100), paneAt("Q4", -12, 100) }
	shoot()
	check("combat: three panes are passed", ps[1]:GetAttribute("HP") == 70 and ps[2]:GetAttribute("HP") == 70 and ps[3]:GetAttribute("HP") == 70)
	check("combat: the fourth pane stops the pellet untouched", ps[4]:GetAttribute("HP") == 100 and dhum.Health == 100, dhum.Health)
end

do
	rifle(); clearPanes()
	WEAPON.range = 11
	local p = paneAt("RangePane", -10, 100)
	shoot()
	check("combat: range is spent through the pane (11 studs does not reach the dummy)", p:GetAttribute("HP") == 70 and dhum.Health == 100, dhum.Health)
end

do
	rifle(); clearPanes()
	WEAPON.pellets = 8
	local p = paneAt("ShotgunPane", -10, 20)
	local before = CALLS.awardKill
	shoot()
	check("combat: 8 pellets - the first breaks the pane, all 8 reach the dummy (240 dmg, killed)",
		p:GetAttribute("Broken") == true and dhum.Health == 0 and CALLS.awardKill == before + 1, dhum.Health)
end

do
	rifle(); clearPanes()
	local p = paneAt("Broken", -10, 20)
	p:SetAttribute("Broken", true)
	p.CanQuery = false
	p.Transparency = 1
	shoot()
	check("combat: an already broken pane is not in the way", dhum.Health == 70 and p:GetAttribute("HP") == 20, dhum.Health)
end

do
	knife(); clearPanes()
	torso.CFrame = CFrame.new(0, 5, -4)
	local p = paneAt("KnifePane20", -2, 20)
	shoot()
	check("combat: the knife breaks a 20 HP pane", p:GetAttribute("Broken") == true)
	check("combat: ... and reaches the dummy behind the broken pane", dhum.Health == 70, dhum.Health)
	clearPanes()
	local p2 = paneAt("KnifePane100", -2, 100)
	shoot()
	check("combat: the knife damages a 100 HP pane", p2:GetAttribute("HP") == 70 and p2:GetAttribute("Broken") ~= true)
	check("combat: ... and does NOT reach through intact glass", dhum.Health == 100, dhum.Health)
	torso.CFrame = CFrame.new(0, 5, -20)
end

do
	-- the pane InstallOkenkartanBlender makes from a windows[] record: 2.9 x 3.4 x 0.15, yawed with the
	-- building, MaxHP = clamp(round(w * h * 1.2), 10, 40) = 12
	rifle(); clearPanes()
	local p = T.inst("Part", "InstallerPane", workspace, { Size = Vector3.new(2.9, 3.4, 0.15),
		CFrame = CFrame.new(0, 5, -10) * CFrame.Angles(0, 0.3, 0), Anchored = true, CanCollide = true, CanQuery = true,
		Transparency = 0.35, Material = Enum.Material.Glass, Reflectance = 0 })
	p:SetAttribute("MaxHP", 12)
	p:SetAttribute("HP", 12)
	CS:AddTag(p, "BreakableGlass")
	panesMade[#panesMade + 1] = p
	shoot()
	check("combat: a yawed installer pane (rot 0.3) breaks and the shot continues into the dummy",
		p:GetAttribute("Broken") == true and p.CanCollide == false and dhum.Health == 70, dhum.Health)
end

do
	okFolder.Name = "Okenkartan_off"
	__SCRIPTS.CombatPatched(T.inst("Script", "CombatServerNoGlass"))
	rifle(); clearPanes()
	local p = paneAt("NoService", -10, 20)
	shoot()
	check("combat: without GlassService the bullet still passes the glass", dhum.Health == 70, dhum.Health)
	check("combat: ... and nothing breaks", p:GetAttribute("Broken") ~= true and p:GetAttribute("HP") == 20)
	okFolder.Name = "Okenkartan"
end

do
	__SCRIPTS.CombatOriginal(T.inst("Script", "CombatServerOriginal"))
	rifle(); clearPanes()
	shoot()
	check("original: no glass - same damage as the patched copy", dhum.Health == 70, dhum.Health)
	clearPanes()
	local p = paneAt("OriginalPane", -10, 20)
	shoot()
	check("original: the unpatched copy stops at the pane (the bug the patch fixes)", dhum.Health == 100 and p:GetAttribute("Broken") ~= true, dhum.Health)
end

finish("combat")
