-- test_glass_door.lua: GlassService hit / break / reset / explode / limits, and DoorService (contract v2):
-- opening records, the leaf layout inside the opening, the open leaf's stand-zone clearance, candidate
-- choice around hard/soft zones, buildLeaf, E toggle, segmented swing, cooldown / reach / rate,
-- anti-trap (before the swing and during it), reset.
local T = __TEST
T.fakeClock = true
__HARNESS.generalRays = true
local RS = game:GetService("ReplicatedStorage")
local SSS = game:GetService("ServerScriptService")
local CS = game:GetService("CollectionService")

local okFolder = T.inst("Folder", "Okenkartan", SSS)
local gsMod = T.inst("ModuleScript", "GlassService", okFolder)
local dsMod = T.inst("ModuleScript", "DoorService", okFolder)

local function character(name, pos)
	local m = T.inst("Model", name, workspace)
	T.inst("Humanoid", "Humanoid", m)
	T.inst("Part", "HumanoidRootPart", m, { Size = Vector3.new(2, 2, 1), CFrame = CFrame.new(pos), Anchored = true, CanCollide = false })
	T.inst("Part", "Head", m, { Size = Vector3.new(1, 1, 1), CFrame = CFrame.new(pos + Vector3.new(0, 2, 0)), Anchored = true })
	return m
end
local function pane(name, pos, size, hp)
	local p = T.inst("Part", name, workspace, { Size = size or Vector3.new(4, 3, 0.15), CFrame = CFrame.new(pos),
		Anchored = true, CanCollide = true, CanQuery = true, Transparency = 0.35, Material = Enum.Material.Glass })
	if hp then p:SetAttribute("MaxHP", hp) end
	CS:AddTag(p, "BreakableGlass")
	return p
end
local function firedCount(name, player)
	local n = 0
	for _, f in ipairs(T.fired) do
		if f.ev.Name == name and (player == nil or f.player == player) then n += 1 end
	end
	return n
end

-- ================================================================ GlassService
local plrA = T.addPlayer("A", character("CharA", Vector3.new(0, 3, 10)))
local plrFar = T.addPlayer("Far", character("CharFar", Vector3.new(5000, 3, 5000)))
local p1 = pane("P1", Vector3.new(0, 3, 0), nil, 20)
local p2 = pane("P2", Vector3.new(10, 3, 0))
local GS = require(gsMod)
GS.init()

do
	local rf = RS:FindFirstChild("OkenkartanRemotes")
	local remote = rf and rf:FindFirstChild("GlassShatter")
	check("glass: init creates the RemoteEvent", remote ~= nil and remote:IsA("RemoteEvent"))
	check("glass: init registers the tagged panes", GS.stats().panes == 2, GS.stats().panes)
	check("glass: MaxHP attribute -> HP", p1:GetAttribute("HP") == 20, p1:GetAttribute("HP"))
	check("glass: no MaxHP -> defaultHP", p2:GetAttribute("HP") == GS.CONFIG.defaultHP, p2:GetAttribute("HP"))
end

do
	local dir = Vector3.new(0, 0, -1)
	local r1 = GS.hit(p1, Vector3.new(0.5, 3, 0.2), dir, 8, plrA)
	check("glass: first hit damages", r1 == "damaged" and p1:GetAttribute("HP") == 12, r1)
	local r2 = GS.hit(p1, Vector3.new(0.5, 3, 0.2), dir, 8, plrA)
	check("glass: second hit damages", r2 == "damaged" and p1:GetAttribute("HP") == 4, r2)
	local before = firedCount("GlassShatter")
	local r3 = GS.hit(p1, Vector3.new(50, 3, 0.2), dir, 8, plrA)
	check("glass: third hit breaks", r3 == "broken", r3)
	check("glass: broken pane Transparency 1", p1.Transparency == 1)
	check("glass: broken pane CanCollide false", p1.CanCollide == false)
	check("glass: broken pane CanQuery false", p1.CanQuery == false)
	check("glass: broken pane CastShadow false", p1.CastShadow == false)
	check("glass: Broken attribute and HP 0", p1:GetAttribute("Broken") == true and p1:GetAttribute("HP") == 0)
	check("glass: pre-break values kept for reset", p1:GetAttribute("GlassOrigT") == 0.35 and p1:GetAttribute("GlassOrigCC") == true
		and p1:GetAttribute("GlassOrigCQ") == true and p1:GetAttribute("GlassOrigCS") == true)
	check("glass: one shatter event, to the near player only", firedCount("GlassShatter") - before == 1 and firedCount("GlassShatter", plrFar) == 0,
		firedCount("GlassShatter") - before)
	local f = T.fired[#T.fired]
	check("glass: payload is (pane CFrame, pane Size, impact clamped onto the pane, dir)",
		typeof(f.args[1]) == "CFrame" and typeof(f.args[2]) == "Vector3" and f.args[2] == p1.Size
		and typeof(f.args[3]) == "Vector3" and near(f.args[3].X, 2, 1e-9) and typeof(f.args[4]) == "Vector3", f.args[3])
	check("glass: a broken pane ignores hits", GS.hit(p1, p1.Position, dir, 50, plrA) == "ignored")
end

do
	local plain = T.inst("Part", "Plain", workspace, { Size = Vector3.new(4, 3, 0.15), CFrame = CFrame.new(0, 3, -30), Anchored = true })
	check("glass: untagged part ignored", GS.hit(plain, plain.Position, nil, 10, plrA) == "ignored")
	check("glass: NaN damage ignored", GS.hit(p2, p2.Position, nil, 0 / 0, plrA) == "ignored")
	check("glass: string damage ignored", GS.hit(p2, p2.Position, nil, "10", plrA) == "ignored")
	check("glass: negative damage ignored", GS.hit(p2, p2.Position, nil, -5, plrA) == "ignored")
	check("glass: non-Instance ignored", GS.hit({}, Vector3.new(), nil, 10, plrA) == "ignored")
	local huge = pane("Huge", Vector3.new(0, 40, -60), Vector3.new(100, 30, 1), 10)
	check("glass: a 100-stud 'pane' is ignored", GS.hit(huge, huge.Position, nil, 50, plrA) == "ignored" and huge:GetAttribute("Broken") ~= true)
	local loose = T.inst("Part", "Loose", nil, { Size = Vector3.new(2, 2, 0.15) })
	CS:AddTag(loose, "BreakableGlass")
	check("glass: a pane outside workspace is ignored", GS.hit(loose, Vector3.new(), nil, 50, plrA) == "ignored")
	check("glass: a NaN impact falls back to the pane centre", GS.hit(p2, Vector3.new(0 / 0, 0, 0), nil, 1, plrA) == "damaged")
	check("glass: damage is clamped, a huge hit still breaks", GS.hit(p2, p2.Position, nil, 1e9, plrA) == "broken")
end

do
	local n = GS.resetAll()
	check("glass: resetAll restores every broken pane", n == 2, n)
	check("glass: reset restores Transparency/CanCollide/CanQuery/CastShadow",
		p1.Transparency == 0.35 and p1.CanCollide == true and p1.CanQuery == true and p1.CastShadow == true)
	check("glass: reset restores HP and clears Broken", p1:GetAttribute("HP") == 20 and p1:GetAttribute("Broken") == false
		and p2:GetAttribute("HP") == GS.CONFIG.defaultHP)
	check("glass: a reset pane breaks again", GS.hit(p1, p1.Position, nil, 25, plrA) == "broken")
	GS.resetAll()
end

do
	T.advance(5)
	local plrB = T.addPlayer("B", character("CharB", Vector3.new(0, 3, 20)))
	local tank = pane("Tank", Vector3.new(-10, 3, 0), nil, 1e7)
	local damaged, limited = 0, 0
	for _ = 1, 200 do
		local r = GS.hit(tank, tank.Position, nil, 1, plrB)
		if r == "damaged" then damaged += 1 elseif r == "limited" then limited += 1 end
	end
	check("glass: per-attacker burst", damaged == GS.CONFIG.hitBurst and limited == 200 - GS.CONFIG.hitBurst, damaged .. "/" .. limited)
	T.advance(1)
	local more = 0
	for _ = 1, 200 do
		if GS.hit(tank, tank.Position, nil, 1, plrB) == "damaged" then more += 1 end
	end
	check("glass: refills at hitRatePerSec", more == GS.CONFIG.hitRatePerSec, more)
	check("glass: another attacker has its own bucket", GS.hit(tank, tank.Position, nil, 1, plrA) == "damaged")
end

do
	T.advance(5)
	local before = firedCount("GlassShatter", plrA)
	local fx = {}
	for i = 1, 70 do
		fx[i] = pane("Fx" .. i, Vector3.new(-40 + i, 3, 5), Vector3.new(1, 1, 0.15), 1)
	end
	local broken = 0
	for i = 1, 70 do
		if GS.hit(fx[i], fx[i].Position, nil, 5, nil) == "broken" then broken += 1 end
	end
	local sent = firedCount("GlassShatter", plrA) - before
	check("glass: breaks are not limited by the FX budget", broken == 70, broken)
	check("glass: shatter events capped at fxBurst", sent == GS.CONFIG.fxBurst, sent)
end

do
	T.advance(5)
	local center = Vector3.new(200, 3, 0)
	local e1 = pane("E1", center + Vector3.new(2, 0, 0), Vector3.new(2, 2, 0.15), 40)
	local e2 = pane("E2", center + Vector3.new(0, 0, 5), Vector3.new(2, 2, 0.15), 40)
	local e3 = pane("E3", center + Vector3.new(100, 0, 0), Vector3.new(2, 2, 0.15), 40)
	local e4 = pane("E4", center + Vector3.new(50, 0, 0), Vector3.new(2, 2, 0.15), 40)
	local n = GS.explode(center, 10, plrA)
	check("glass: explode breaks the panes inside the radius", n == 2 and e1:GetAttribute("Broken") == true and e2:GetAttribute("Broken") == true, n)
	check("glass: explode leaves the panes outside", e3:GetAttribute("Broken") ~= true and e4:GetAttribute("Broken") ~= true)
	local n2 = GS.explode(center, 1e6, plrA)
	check("glass: explode radius clamped to explodeMaxRadius", n2 == 1 and e4:GetAttribute("Broken") == true and e3:GetAttribute("Broken") ~= true, n2)
	check("glass: explode rejects bad arguments", GS.explode("x", 10) == 0 and GS.explode(center, 0 / 0) == 0 and GS.explode(center, -1) == 0)
	for _ = 1, 10 do GS.explode(center, 5, plrA) end
	local e5 = pane("E5", center + Vector3.new(1, 0, 1), Vector3.new(2, 2, 0.15), 40)
	check("glass: explode is rate limited per attacker", GS.explode(center, 5, plrA) == 0 and e5:GetAttribute("Broken") ~= true)
	T.advance(1)
	check("glass: explode works again after the refill", GS.explode(center, 5, plrA) == 1 and e5:GetAttribute("Broken") == true)
end

do
	T.advance(5)
	local count = GS.stats().panes
	GS.CONFIG.capPanes = count + 1
	local c1 = pane("Cap1", Vector3.new(300, 3, 0))
	local c2 = pane("Cap2", Vector3.new(305, 3, 0))
	check("glass: capPanes bounds the registry", GS.stats().panes == count + 1, GS.stats().panes)
	check("glass: a pane over the cap still breaks (lazy HP)", GS.hit(c2, c2.Position, nil, 100, plrA) == "broken")
	GS.CONFIG.capPanes = 60000
	local got = nil
	check("glass: onBroken accepts a listener", GS.onBroken(function(part, _pos, attacker) got = { part, attacker } end))
	GS.onBroken(function() error("listener boom") end)
	local c3 = pane("Cap3", Vector3.new(310, 3, 0), nil, 5)
	check("glass: a failing listener does not stop the break", GS.hit(c3, c3.Position, nil, 10, plrA) == "broken"
		and got ~= nil and got[1] == c3 and got[2] == plrA)
	local before = GS.stats().panes
	c3:Destroy()
	check("glass: a destroyed pane leaves the registry", GS.stats().panes == before - 1, GS.stats().panes)
	check("glass: init is idempotent", GS.init() == GS and GS.stats().panes == before - 1)
	c1:Destroy()
	c2:Destroy()
end

-- ================================================================ DoorService (contract v2 openings)
local DS = require(dsMod)
local house = T.inst("Folder", "Hus_1", workspace)

do
	local op = DS.parseOpening({ id = "a", center = { 0, 2.95, 8 }, size = { 3.3, 5.9 }, face = "+z", hingeSide = "right", openInto = "in" })
	check("door: parseOpening, center form", op ~= nil and nearV3(op.centre, Vector3.new(0, 2.95, 8), 1e-9) and op.w == 3.3 and op.h == 5.9
		and op.face == "+z" and op.hingeSign == 1 and op.openSign == -1 and op.wallT == 1 and op.plane == "face")
	local op2 = DS.parseOpening({ threshold = { -3.5, 0, 5 }, size = { 3.3, 5.9 }, face = "front", hingeSide = "-x", openInto = "out" })
	check("door: threshold form, 'front' = +z, axis hingeSide -x = left, out", op2 ~= nil and near(op2.centre.Y, 2.95, 1e-9)
		and op2.face == "+z" and op2.hingeSign == -1 and op2.openSign == 1)
	-- face +x: right as seen from +x is -z, so a hinge toward +z is on the LEFT; openInto -x = inward
	local op3 = DS.parseOpening({ x = 1, y = 0, z = 2, w = 3.3, h = 5.9, face = "+x", hingeSide = "+z", openInto = "-x" })
	check("door: x/y/z form, face +x, hingeSide +z = left, openInto -x = in", op3 ~= nil and op3.hingeSign == -1 and op3.openSign == -1
		and near(op3.centre.Y, 2.95, 1e-9))
	local function refused(rec) return DS.parseOpening(rec) == nil end
	check("door: bad opening records are refused",
		refused({ center = { 0, 3, 0 }, size = { 3.3, 5.9 }, face = "+y", hingeSide = "left", openInto = "in" })
		and refused({ center = { 0, 3, 0 }, size = { 3.3, 5.9 }, face = "+z", hingeSide = "+z", openInto = "in" })
		and refused({ center = { 0, 3, 0 }, size = { 3.3, 5.9 }, face = "+z", hingeSide = "left" })
		and refused({ center = { 0, 3, 0 }, size = { 3.3 }, face = "+z", hingeSide = "left", openInto = "in" })
		and refused({ center = { 0, 3, 0 }, size = { 3.3, 5.9 }, face = "+z", hingeSide = "left", openInto = "in", plane = "x" })
		and refused({ size = { 3.3, 5.9 }, face = "+z", hingeSide = "left", openInto = "in" })
		and refused({ center = { 0, 3, 0 }, size = { 3.3, 5.9 }, face = "+z", hingeSide = "left", openInto = "+x" }))
end

do
	check("door: rectsOverlap - overlap, touch, rotated, vertical separation",
		DS.rectsOverlap(DS.makeRect(0, 0, 1, 0, 1, 1, 0, 5), DS.makeRect(1.5, 0, 1, 0, 1, 1, 0, 5))
		and not DS.rectsOverlap(DS.makeRect(0, 0, 1, 0, 1, 1, 0, 5), DS.makeRect(2, 0, 1, 0, 1, 1, 0, 5))
		and DS.rectsOverlap(DS.makeRect(0, 0, 1, 0, 1, 1, 0, 5), DS.makeRect(2.3, 0, 1, 1, 1, 1, 0, 5))
		and not DS.rectsOverlap(DS.makeRect(0, 0, 1, 0, 1, 1, 0, 5), DS.makeRect(0, 0, 1, 0, 1, 1, 6, 9)))
end

do
	local O = CFrame.new(100, 2.95, 0) -- face +z
	local L = DS.layout(O, 3.3, 5.9, { hingeSign = 1, openSign = -1 })
	check("door: pivot on the open-side wall surface, just beyond the hinge jamb", nearV3(L.hinge.Position, Vector3.new(101.85, 0, -1), 1e-9), L.hinge.Position)
	check("door: CLOSED leaf fills the opening, flush with the open-side wall surface",
		nearV3(L.closedCF.Position, Vector3.new(100, 2.95, -0.9), 1e-9) and nearV3(L.leafSize, Vector3.new(3.2, 5.8, 0.2), 1e-9), L.closedCF.Position)
	check("door: OPEN leaf flat against the wall beside the opening (180-degree swing)",
		nearV3(L.openCF.Position, Vector3.new(103.7, 2.95, -1.1), 1e-9) and L.openDeg == -180, L.openCF.Position)
	local mid = DS.pose(L, L.openDeg / 2)
	check("door: the swing passes through the open side", mid.Position.Z < -2, mid.Position)

	local bad, n = {}, 0
	for _, w in ipairs({ 2.5, 3.3, 4.0, 5.0, 8.0 }) do
		for _, hs in ipairs({ -1, 1 }) do
			for _, os_ in ipairs({ -1, 1 }) do
				for _, plane in ipairs({ "face", "mid" }) do
					for _, yaw in ipairs({ 0, 90, 180, -90, 37 }) do
						n += 1
						local cf = CFrame.new(10, 3, -20) * CFrame.Angles(0, math.rad(yaw), 0)
						local Lx = DS.layout(cf, w, 5.9, { hingeSign = hs, openSign = os_, plane = plane })
						-- measured from the open pose itself, not from openRect
						local lp = cf:PointToObjectSpace(Lx.openCF.Position)
						local nearEdge = math.abs(lp.X) - Lx.leafSize.X / 2
						local sideOk = (lp.X * hs) > 0
						if DS.rectsOverlap(Lx.openRect, Lx.zoneFront) or DS.rectsOverlap(Lx.openRect, Lx.zoneBack)
							or nearEdge < math.max(2, w / 2) + DS.CONFIG.zoneMargin - 1e-6 or not sideOk then
							bad[#bad + 1] = string.format("w %g hs %d os %d %s yaw %d edge %.3f", w, hs, os_, plane, yaw, nearEdge)
						end
					end
				end
			end
		end
	end
	check("door: the open leaf never enters either 4 x 4 stand zone (" .. n .. " layouts: 5 widths x 4 handings x 2 planes x 5 yaws)",
		#bad == 0, table.concat(bad, "; "))
end

do
	local O = CFrame.new(200, 2.95, 0)
	local opts = { hingeSign = 1, openSign = -1 }
	local declared = DS.layout(O, 3.3, 5.9, opts)
	local blocker = DS.makeRect(declared.openRect.cx, declared.openRect.cz, 1, 0, 1, 1, 0, 10, "a stair foot")
	local L = DS.chooseLayout(O, 3.3, 5.9, opts, { blocker }, {}, nil)
	check("door: a hard zone on the declared side flips the hinge", L ~= nil and L.hingeFlipped == true and L.openFlipped == false
		and not DS.rectsOverlap(L.openRect, blocker) and L.tried[1] == "a stair foot", L and L.tried[1])
	local b2 = DS.makeRect(200 - 3.7, -1.1, 1, 0, 1, 1, 0, 10, "a cabinet")
	local L2 = DS.chooseLayout(O, 3.3, 5.9, opts, { blocker, b2 }, {}, nil)
	check("door: both hinge sides blocked -> openInto flips", L2 ~= nil and L2.openFlipped == true and L2.hingeFlipped == false,
		L2 and table.concat(L2.tried, "|"))
	local b3 = DS.makeRect(200, 0, 1, 0, 8, 3, 0, 10, "everything")
	local L3, tried = DS.chooseLayout(O, 3.3, 5.9, opts, { b3 }, {}, nil)
	check("door: every candidate blocked -> no layout (the doorway stays open)", L3 == nil and tried ~= nil and #tried == 4)
	local soft = DS.makeRect(declared.openRect.cx, declared.openRect.cz, 1, 0, 1, 1, 0, 10, "window w1")
	local L4 = DS.chooseLayout(O, 3.3, 5.9, opts, {}, { soft }, nil)
	check("door: a soft zone (window) is avoided by flipping", L4 ~= nil and L4.hingeFlipped and L4.softWhy == nil)
	local softAll = DS.makeRect(200, 0, 1, 0, 8, 3, 0, 10, "windows everywhere")
	local L5 = DS.chooseLayout(O, 3.3, 5.9, opts, {}, { softAll }, nil)
	check("door: every candidate soft-blocked -> the declared one, flagged", L5 ~= nil and L5.candidate == 1 and L5.softWhy == "windows everywhere")
	local L6 = DS.chooseLayout(O, 3.3, 5.9, opts, {}, {}, { x0 = 194, x1 = 202.2, z0 = -10, z1 = 10 })
	check("door: a leaf beyond the footprint is avoided", L6 ~= nil and L6.hingeFlipped and L6.softWhy == nil)
end

-- runtime
local frontOp = DS.parseOpening({ id = "front", center = { 300, 2.95, 0 }, size = { 3.3, 5.9 }, face = "+z", hingeSide = "right", openInto = "in" })
local frontCF, frontW, frontH, frontT = DS.openingFrame(frontOp)
local frontL = DS.layout(frontCF, frontW, frontH, { hingeSign = frontOp.hingeSign, openSign = frontOp.openSign, wallT = frontT })
local leaf = DS.buildLeaf(frontL)
leaf.Name = "Door_front"
leaf:SetAttribute("Wave", "okenkartan_blender_v2")
leaf:SetAttribute("ItemId", "t_test")
leaf:SetAttribute("RecordIndex", 77)
check("door: buildLeaf -> anchored Part at the OPEN pose, no collide, tagged, attributes",
	leaf.Anchored == true and leaf.CanCollide == false and CS:HasTag(leaf, "OkenkartanDoor")
	and nearV3(leaf.Position, Vector3.new(303.7, 2.95, -1.1), 1e-9) and leaf:GetAttribute("DoorOpen") == true
	and leaf:GetAttribute("HingeSide") == "right" and leaf:GetAttribute("OpenInto") == "in"
	and typeof(leaf:GetAttribute("OpeningCFrame")) == "CFrame" and leaf:GetAttribute("OpeningSize") == Vector3.new(3.3, 5.9, 1))
leaf.Parent = house
DS.init()
local plrNear = T.addPlayer("Near", character("CharNear", Vector3.new(300, 3, 5)))

do
	local d = DS.get(leaf)
	check("door: init registers the leaf, OPEN", d ~= nil and DS.stats().doors == 1 and d.isOpen == true and leaf.CanCollide == false)
	local anchor = house:FindFirstChild("Door_front_Prompt")
	local prompt = anchor and anchor:FindFirstChildOfClass("ProximityPrompt")
	check("door: prompt anchor in the doorway (closed pose), invisible, stamped", anchor ~= nil
		and nearV3(anchor.Position, Vector3.new(300, 2.95, -0.9), 1e-9) and anchor.Transparency == 1 and anchor.CanCollide == false
		and anchor.CanQuery == false and anchor:GetAttribute("ItemId") == "t_test" and anchor:GetAttribute("RecordIndex") == 77
		and anchor:GetAttribute("Wave") == "okenkartan_blender_v2")
	check("door: ProximityPrompt on E, 'Close' while open", prompt ~= nil and prompt.KeyboardKeyCode == Enum.KeyCode.E
		and prompt.ActionText == "Close" and prompt.HoldDuration == 0 and prompt.MaxActivationDistance == DS.CONFIG.promptDistance)
end

do
	T.advance(5)
	local ok1, why1 = DS.toggle(leaf, plrA)
	check("door: server reach check", ok1 == false and why1 == "reach", why1)
	local tweens0 = __HARNESS.stats["tweens-played"] or 0
	house.Door_front_Prompt.ProximityPrompt.Triggered:Fire(plrNear)
	local nTweens = (__HARNESS.stats["tweens-played"] or 0) - tweens0
	check("door: E closes it - closed pose inside the opening, collides", leaf:GetAttribute("DoorOpen") == false and leaf.CanCollide == true
		and nearV3(leaf.Position, Vector3.new(300, 2.95, -0.9), 1e-6) and near(leaf.CFrame.RightVector.X, 1, 1e-6), leaf.Position)
	check("door: the 180-degree swing is 6 tweens of 30 degrees", nTweens == 6, nTweens)
	check("door: prompt text flips to Open", house.Door_front_Prompt.ProximityPrompt.ActionText == "Open")
	local ok2, why2 = DS.toggle(leaf, plrNear)
	check("door: cooldown", ok2 == false and why2 == "cooldown", why2)
	T.advance(1)
	local ok3, why3 = DS.toggle(leaf, plrNear)
	check("door: E opens it again after the cooldown", ok3 == true and why3 == "opening" and leaf.CanCollide == false
		and leaf:GetAttribute("DoorOpen") == true and nearV3(leaf.Position, Vector3.new(303.7, 2.95, -1.1), 1e-6), why3)
end

do
	T.advance(1)
	local trapped = character("Trapped", Vector3.new(301.5, 3, -2.8))
	local ok, why = DS.toggle(leaf, plrNear)
	check("door: refuses to close on a character in the swing", ok == false and why == "blocked"
		and leaf:GetAttribute("DoorOpen") == true and leaf.CanCollide == false, why)
	trapped:Destroy()
	local outside = character("Outside", Vector3.new(300, 3, 2.2))
	local ok2 = DS.toggle(leaf, plrNear)
	check("door: a character on the other side of the wall does not block", ok2 == true and leaf:GetAttribute("DoorOpen") == false)
	outside:Destroy()
end

do
	T.advance(5) -- a fresh per-player rate window (6 toggles per 4 s)
	DS.toggle(leaf, plrNear) -- open again
	T.advance(1)
	local sneak, plays = nil, 0
	T.tweenHook = function(inst)
		if inst == leaf then
			plays += 1
			if plays == 2 and not sneak then
				sneak = character("Sneak", Vector3.new(301.0, 3, -1.6))
			end
		end
	end
	local ok, why = DS.toggle(leaf, plrNear)
	T.tweenHook = nil
	check("door: the close swing starts", ok == true and why == "closing", why)
	check("door: a character stepping into the rest of the swing snaps the door open again",
		leaf:GetAttribute("DoorOpen") == true and leaf.CanCollide == false and DS.get(leaf).isOpen == true and DS.get(leaf).busy == false
		and nearV3(leaf.Position, Vector3.new(303.7, 2.95, -1.1), 1e-6) and plays == 2, plays)
	check("door: prompt says Close again", house.Door_front_Prompt.ProximityPrompt.ActionText == "Close")
	if sneak then sneak:Destroy() end
end

do
	T.advance(10)
	DS.CONFIG.cooldown = 0
	local results = {}
	for i = 1, 7 do
		local _, why = DS.toggle(leaf, plrNear)
		results[i] = tostring(why)
		T.advance(0.1)
	end
	check("door: per-player toggle rate limit", results[7] == "rate" and results[6] ~= "rate", table.concat(results, ","))
	DS.CONFIG.cooldown = 0.6
end

do
	T.advance(10)
	if DS.get(leaf).isOpen then DS.toggle(leaf, plrNear) end
	check("door: closed before the reset", DS.get(leaf).isOpen == false)
	local n = DS.resetAll()
	check("door: resetAll opens every door", n == 1 and DS.get(leaf).isOpen == true and leaf.CanCollide == false
		and nearV3(leaf.Position, Vector3.new(303.7, 2.95, -1.1), 1e-6), n)
end

do
	local op2 = DS.parseOpening({ id = "side", center = { 400, 2.95, 0 }, size = { 3.3, 5.9 }, face = "+x", hingeSide = "left", openInto = "out", plane = "mid" })
	local cf2, w2, h2, wt2 = DS.openingFrame(op2)
	local L2 = DS.layout(cf2, w2, h2, { hingeSign = op2.hingeSign, openSign = op2.openSign, plane = op2.plane, wallT = wt2 })
	local leaf2 = DS.buildLeaf(L2)
	leaf2.Name = "Door_side"
	leaf2.Parent = house
	check("door: a leaf tagged after init registers", DS.get(leaf2) ~= nil)
	check("door: face +x, mid plane, out, left hinge -> open leaf outside against the wall toward +z",
		nearV3(leaf2.Position, Vector3.new(400.6, 2.95, 3.7), 1e-6), leaf2.Position)
	local bad = T.inst("Part", "Bad", house, { Size = Vector3.new(3, 5, 0.2) })
	local okb, whyb = DS.register(bad)
	check("door: a part without opening attributes is refused", okb == false and whyb == "attributes", whyb)
	check("door: toggling an unknown leaf", select(2, DS.toggle(bad, plrNear)) == "unknown")
end


-- ---------------------------------------------------------------- anti-trap under a crowd (review v2 MAJOR 2)
-- the humanoid candidates are never capped by what a building can fill, and a rig with its parts in a child
-- Model counts; measured at the SHIPPED config
do
	local CFGd = DS.CONFIG
	check("door crowd: shipped caps (NPC query 1024, player-character query 4096)", CFGd.capOverlap == 1024 and CFGd.capCharacterParts == 4096)
	local function crowdDoor(cx, stamped)
		local rec = T.inst("Folder", "Rec_" .. cx, workspace)
		if stamped then
			rec:SetAttribute("RecordIndex", cx)
		end
		local op = DS.parseOpening({ id = "c" .. cx, center = { cx, 2.95, 0 }, size = { 3.3, 5.9 }, face = "+z", hingeSide = "right", openInto = "in" })
		local cf, w, h, t = DS.openingFrame(op)
		local L = DS.layout(cf, w, h, { hingeSign = op.hingeSign, openSign = op.openSign, wallT = t })
		local lf = DS.buildLeaf(L)
		lf.Name = "Door_c" .. cx
		lf.Parent = rec
		if not DS.get(lf) then
			DS.register(lf)
		end
		return lf, rec
	end
	local function rig(name, pos, nParts, parent)
		local m = T.inst("Model", name, parent or workspace)
		T.inst("Humanoid", "Humanoid", m)
		T.inst("Part", "HumanoidRootPart", m, { Size = Vector3.new(2, 2, 1), CFrame = CFrame.new(pos), Anchored = true, CanCollide = false })
		for i = 2, nParts do
			T.inst("Part", "P" .. i, m, { Size = Vector3.new(1, 1, 1),
				CFrame = CFrame.new(pos + Vector3.new(((i % 3) - 1) * 0.5, ((i % 5) - 2) * 0.6, 0)), Anchored = true, CanCollide = false })
		end
		return m
	end
	local function pile(folder, cx, n)
		for i = 1, n do -- static parts whose bounds cover the swing box
			T.inst("Part", "static_" .. i, folder, { Size = Vector3.new(30, 12, 30), CFrame = CFrame.new(cx, 6, -10), Anchored = true, CanQuery = true })
		end
	end
	local function tryClose(lf)
		T.advance(5)
		local ok, why = DS.setOpen(lf, false, false)
		local closed = DS.get(lf).isOpen == false
		local cc = lf.CanCollide
		if closed then
			T.advance(5)
			DS.setOpen(lf, true, true)
		end
		return ok, why, closed, cc
	end

	-- D1: 200 building parts in the door's own stamped record Folder + 40 in a neighbour's (unstamped) + three
	-- 20-part NPC squad mates outside + a 16-part NPC in the swing (the old 64 cap missed this one)
	do
		local lf, rec = crowdDoor(2000, true)
		pile(rec, 2000, 200)
		local nb = T.inst("Folder", "Neighbour_2000", workspace)
		pile(nb, 2000, 40)
		local squad = {}
		for s = 1, 3 do
			squad[s] = rig("NpcMate" .. s, Vector3.new(2000 - 3 + 3 * (s - 1), 3, 4), 20)
		end
		local trapped = rig("NpcInSwing", Vector3.new(2001.5, 3, -2.8), 16)
		local d = DS.get(lf)
		local b, model, why = DS.swingBlocked(d, d.angle, 0)
		check("door crowd D1: the NPC in the swing is FOUND past 240 static + 60 squad parts (not by saturation)",
			b == true and model == trapped and why == "character", tostring(why))
		local ok, whyc, closed, cc = tryClose(lf)
		check("door crowd D1: setOpen(close) is refused, leaf stays open and non-colliding", ok == false and whyc == "blocked" and not closed and cc == false, whyc)
		trapped:Destroy()
		local ok2, why2, closed2, cc2 = tryClose(lf)
		check("door crowd D1: same crowd, nobody in the swing -> closes (no over-blocking)", ok2 == true and why2 == "closing" and closed2 and cc2 == true, why2)
		for s = 1, 3 do squad[s]:Destroy() end
		nb:Destroy()
		rec:Destroy()
	end

	-- D2: real Players - four 20-part squad mates at the door + a fifth in the swing, and 1500 static parts
	-- outside any record Folder: the NPC query saturates, the player query still names the fifth player
	do
		local lf, rec = crowdDoor(2100, true)
		local junk = T.inst("Folder", "Junk_2100", workspace)
		pile(junk, 2100, 1500)
		local mates = {}
		for s = 1, 4 do
			local c = rig("Mate" .. s, Vector3.new(2100 - 4.5 + 3 * (s - 1), 3, 4.5), 20)
			mates[s] = T.addPlayer("Mate" .. s, c)
		end
		local fifthChar = rig("Fifth", Vector3.new(2101.5, 3, -2.8), 16)
		local fifth = T.addPlayer("Fifth", fifthChar)
		local d = DS.get(lf)
		local b, model, why = DS.swingBlocked(d, d.angle, 0)
		check("door crowd D2: a player in the swing is found by the Include query even when the rest of the world saturates",
			b == true and model == fifthChar and why == "character", tostring(why))
		local ok, whyc, closed, cc = tryClose(lf)
		check("door crowd D2: setOpen(close) refused with a squad of four at the door", ok == false and whyc == "blocked" and not closed and cc == false, whyc)
		fifth.Parent = nil
		fifthChar:Destroy()
		local b2, _, why2 = DS.swingBlocked(d, d.angle, 0)
		check("door crowd D2: nobody in the swing but the NPC query is saturated -> fail closed (the door stays open)",
			b2 == true and why2 == "saturated", tostring(why2))
		CFGd.capOverlap = 4096
		local ok3, why3, closed3, cc3 = tryClose(lf)
		check("door crowd D2: with room in the NPC query the same scene closes", ok3 == true and why3 == "closing" and closed3 and cc3 == true, why3)
		CFGd.capOverlap = 1024
		for s = 1, 4 do
			local c = mates[s].Character
			mates[s].Parent = nil
			c:Destroy()
		end
		junk:Destroy()
		rec:Destroy()
	end

	-- D3: a rig whose Humanoid is on the character Model and whose parts are in a child Model "Body"
	do
		local lf, rec = crowdDoor(2200, true)
		local outer = T.inst("Model", "NestedRig", workspace)
		T.inst("Humanoid", "Humanoid", outer)
		local body = T.inst("Model", "Body", outer)
		local limbs = T.inst("Model", "Limbs", body)
		T.inst("Part", "LeftFoot", limbs, { Size = Vector3.new(1, 1, 1), CFrame = CFrame.new(2201.5, 1, -2.8), Anchored = true, CanCollide = false })
		local d = DS.get(lf)
		local b, model, why = DS.swingBlocked(d, d.angle, 0)
		check("door crowd D3: a part two Models below the Humanoid's Model blocks", b == true and model == outer and why == "character", tostring(why))
		local ok, whyc = tryClose(lf)
		check("door crowd D3: setOpen(close) refused", ok == false and whyc == "blocked", whyc)
		outer:Destroy()
		rec:Destroy()
	end

	-- D4: humanoidOwner stops at workspace and ignores Models without a Humanoid
	do
		local loose = T.inst("Part", "Loose", workspace, { Size = Vector3.new(1, 1, 1), Anchored = true })
		local prop = T.inst("Model", "Prop", workspace)
		local inner = T.inst("Part", "Inner", T.inst("Folder", "F", prop), { Size = Vector3.new(1, 1, 1), Anchored = true })
		check("door crowd D4: humanoidOwner is nil for a loose part and a Humanoid-less Model",
			DS.humanoidOwner(loose) == nil and DS.humanoidOwner(inner) == nil)
		loose:Destroy()
		prop:Destroy()
	end
end

finish("glass_door")
