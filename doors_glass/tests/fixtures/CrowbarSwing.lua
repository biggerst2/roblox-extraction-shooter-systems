--!strict
-- CrowbarSwing — TVÅHANDSSVING med KOFOTEN i Fortnite-hacka-stil (09-06, användarorder:
-- "make button 3 be able to take ur crowbar and use it as a melee swinging it from side to side"
-- + "it has to be like fortnite pickaxe swinging" — inte en enhandspinne).
--
-- Delas av klient och server. Klienten driver BÅDA armarna (axel/armbåge/handled) + midjan;
-- servern läser bara TIDERNA (IMPACT_T, COOLDOWN), räckvidden och skadan så träffen landar
-- när hackan passerar framför kroppen. Svingarna växlar sida: side = +1 = uppladdning över
-- HÖGER axel och hugg diagonalt ned åt vänster; side = -1 = spegelvänt.
--
-- GREPPET: kofoten är svetsad i höger hand (CrowbarMeleeService.MELEE_C0). Vänster hand svetsas
-- INTE — båda armarna riktas mot SAMMA greppunkt P (UpperTorso-rymd) så händerna möts på skaftet
-- utan IK-lösare: axelns pitch/yaw räknas ur riktningen axel -> P och armbågen böjs lika mycket
-- på båda sidor. Hackan fortsätter ur de knutna händerna (skaftet längs underarmen, se MELEE_C0).
--
-- ABSOLUT POSE I LEDENS Transform, skriven i PreSimulation EFTER animatorn (Motor6D.Transform
-- eller AnimationConstraint.Transform — våra riggar har det senare). Ett offset på C0/Attachment0
-- räcker inte: Mixamo-klippen har redan armbågen ~70° böjd (dubbelvikt arm, mätt 09-06).
-- Hållposen tonas in/ut mot animatorns eget Transform; midjan skrivs BARA under själva svingen
-- så idle-andningen i bålen lämnas i fred.
-- Teckenkonvention (PoseLib, viloposen = armarna hängande): +X = sving FRAMÅT, +Y = åt VÄNSTER.

local RunService = game:GetService("RunService")

local CrowbarSwing = {}

CrowbarSwing.SWING_T = 0.55    -- s: uppladdning -> hugg -> tillbaka till hållposen
CrowbarSwing.IMPACT_T = 0.21   -- s: händerna passerar mittlinjen — servern slår här
CrowbarSwing.COOLDOWN = 0.60   -- s mellan svingar (håll vänsterknappen = växlande sidor)
CrowbarSwing.RANGE = 6.5       -- studs från HUVUDET (aldrig från kameran — se CombatServer/kniven)
CrowbarSwing.ARC_DEG = 42      -- halv svepvinkel i sidled för serverns strålsolfjäder
CrowbarSwing.DAMAGE = 42       -- basvärde; går genom Balance.damage med pen 1 (kniven: 35)
CrowbarSwing.PEN = 1

-- axelledernas lägen i UpperTorso-rymd (RightShoulderRigAttachment = (1.00, 0.56, 0) på R15-blocky)
local SH_R = Vector3.new(1.0, 0.56, 0)
local SH_L = Vector3.new(-1.0, 0.56, 0)
-- Armarna siktar förbi greppunkten in mot motsatt sida: armbågsböjen vrider underarmarna isär,
-- så utan överkorsningen hamnade händerna 1,6 studs isär (mätt 09-06). 0,5 ger ~0,6.
local CONVERGE = Vector3.new(0.5, 0, 0)

-- nyckelbild: p = greppunkt (UpperTorso-rymd), elbow = armbågsböj (grader), twist = midjevridning
type Key = { t: number, p: Vector3, elbow: number, twist: number }

-- HÅLLPOSE: hackan i beredskap, båda händerna framför bröstet, huvudet snett upp
local HOLD: Key = { t = 0, p = Vector3.new(0.2, -0.3, -1.9), elbow = 55, twist = 0 }

local function keysFor(side: number): { Key }
	return {
		{ t = 0.00, p = HOLD.p, elbow = HOLD.elbow, twist = 0 },
		-- uppladdning: händerna upp över axeln på startsidan, bålen vrids dit
		{ t = 0.13, p = Vector3.new(1.15 * side, 1.6, -0.7), elbow = 75, twist = -22 * side },
		-- hugget: diagonalt ned över kroppen till andra sidan, armarna nästan raka, bålen följer med
		{ t = 0.29, p = Vector3.new(-1.05 * side, -0.55, -1.7), elbow = 8, twist = 28 * side },
		{ t = CrowbarSwing.SWING_T, p = HOLD.p, elbow = HOLD.elbow, twist = 0 },
	}
end

local function smooth(u: number): number
	u = math.clamp(u, 0, 1)
	return u * u * (3 - 2 * u)
end

local function sample(keys: { Key }, t: number): (Vector3, number, number)
	if t <= keys[1].t then
		local k = keys[1]
		return k.p, k.elbow, k.twist
	end
	for i = 1, #keys - 1 do
		local a, b = keys[i], keys[i + 1]
		if t <= b.t then
			local u = smooth((t - a.t) / (b.t - a.t))
			return a.p:Lerp(b.p, u), a.elbow + (b.elbow - a.elbow) * u, a.twist + (b.twist - a.twist) * u
		end
	end
	local k = keys[#keys]
	return k.p, k.elbow, k.twist
end

-- Axelns (pitch, yaw) i radianer så att den hängande armen (0,-1,0) pekar från axeln mot target.
-- Härlett ur d = R_y(yaw) * R_x(pitch) * (0,-1,0) = (-sin p sin y, -cos p, -sin p cos y).
local function armToward(shoulder: Vector3, target: Vector3): (number, number)
	local d = target - shoulder
	if d.Magnitude < 0.05 then
		return 0, 0
	end
	d = d.Unit
	local pitch = math.acos(math.clamp(-d.Y, -1, 1))
	local yaw = 0
	if math.sin(pitch) > 1e-3 then
		yaw = math.atan2(-d.X, -d.Z)
	end
	return pitch, yaw
end

----------------------------------------------------------------------
-- leddrivning (klient)
----------------------------------------------------------------------
type Joint = { get: () -> CFrame, set: (CFrame) -> (), alive: () -> boolean }

-- Leden vars BARN heter childName: Motor6D (Part1) eller AnimationConstraint (Attachment1.Parent).
local function findJoint(char: Model, childName: string): Joint?
	for _, d in char:GetDescendants() do
		if d:IsA("Motor6D") then
			local m = d :: Motor6D
			if m.Part1 and m.Part1.Name == childName then
				return {
					get = function(): CFrame
						return m.Transform
					end,
					set = function(cf: CFrame)
						m.Transform = cf
					end,
					alive = function(): boolean
						return m:IsDescendantOf(char) and m.Part1 ~= nil
					end,
				}
			end
		elseif d:IsA("AnimationConstraint") then
			local ac = d :: AnimationConstraint
			local a1 = ac.Attachment1
			local p1 = a1 and a1.Parent
			if p1 and p1.Name == childName then
				return {
					get = function(): CFrame
						return ac.Transform
					end,
					set = function(cf: CFrame)
						ac.Transform = cf
					end,
					alive = function(): boolean
						return ac:IsDescendantOf(char)
					end,
				}
			end
		end
	end
	return nil
end

local JOINT_CHILD = {
	shR = "RightUpperArm", elR = "RightLowerArm", wrR = "RightHand",
	shL = "LeftUpperArm", elL = "LeftLowerArm", wrL = "LeftHand",
	waist = "UpperTorso",
}
local REQUIRED = { "shR", "elR", "shL", "elL" }

type State = {
	joints: { [string]: Joint },
	hold: boolean,
	blend: number,
	swingT0: number?,
	side: number,
	conn: RBXScriptConnection?,
	lastFind: number,
}
local states: { [Model]: State } = (setmetatable({}, { __mode = "k" }) :: any) :: { [Model]: State }

local function newState(): State
	return { joints = {}, hold = false, blend = 0, swingT0 = nil, side = 1, conn = nil, lastFind = -10 }
end

-- Riggen byggs om sent (CharacterStandardizer): sök om lederna högst varannan halvsekund.
local function ensureJoints(st: State, char: Model, now: number): boolean
	local ok = true
	for _, k in REQUIRED do
		local j = st.joints[k]
		if not (j and j.alive()) then
			ok = false
			break
		end
	end
	if ok then
		return true
	end
	if now - st.lastFind < 0.5 then
		return false
	end
	st.lastFind = now
	for k, childName in JOINT_CHILD do
		st.joints[k] = findJoint(char, childName)
	end
	for _, k in REQUIRED do
		if not st.joints[k] then
			return false
		end
	end
	return true
end

-- w = 1: exakt posen; w < 1: lerp från animatorns Transform (denna bildruta) mot posen
local function setJ(j: Joint?, pose: CFrame, w: number)
	if j and j.alive() then
		j.set(if w >= 1 then pose else j.get():Lerp(pose, w))
	end
end

local function apply(st: State, p: Vector3, elbow: number, twist: number, w: number, withWaist: boolean)
	local pr, yr = armToward(SH_R, p - CONVERGE)
	local pl, yl = armToward(SH_L, p + CONVERGE)
	local J = st.joints
	local poseEl = CFrame.Angles(math.rad(elbow), 0, 0)
	setJ(J.shR, CFrame.Angles(0, yr, 0) * CFrame.Angles(pr, 0, 0), w)
	setJ(J.shL, CFrame.Angles(0, yl, 0) * CFrame.Angles(pl, 0, 0), w)
	setJ(J.elR, poseEl, w)
	setJ(J.elL, poseEl, w)
	setJ(J.wrR, CFrame.identity, w)
	setJ(J.wrL, CFrame.identity, w)
	if withWaist then
		setJ(J.waist, CFrame.Angles(0, math.rad(twist), 0), w)
	end
end

local function stop(char: Model, st: State)
	-- animatorn skriver om Transform nästa bildruta för allt den animerar; identitet = viloposen
	-- för en led som inget klipp rör (annars skulle vår sista skrivning bli kvar).
	for _, j in st.joints do
		if j.alive() then
			j.set(CFrame.identity)
		end
	end
	if st.conn then
		st.conn:Disconnect()
		st.conn = nil
	end
	if states[char] == st then
		states[char] = nil
	end
end

local function step(char: Model, st: State, dt: number)
	if not char.Parent then
		stop(char, st)
		return
	end
	local now = os.clock()
	if not ensureJoints(st, char, now) then
		return
	end
	local target = st.hold and 1 or 0
	st.blend += (target - st.blend) * math.min(1, dt * 9)
	if math.abs(target - st.blend) < 0.01 then
		st.blend = target
	end
	local t0 = st.swingT0
	if t0 then
		local t = now - t0
		if t < CrowbarSwing.SWING_T then
			local p, e, tw = sample(keysFor(st.side), t)
			apply(st, p, e, tw, 1, true)
			return
		end
		st.swingT0 = nil
	end
	if st.blend <= 0 then
		stop(char, st) -- varken sving eller hållning kvar: lämna lederna åt animatorn
		return
	end
	apply(st, HOLD.p, HOLD.elbow, 0, st.blend, false)
end

local function ensureRunning(char: Model, st: State)
	if st.conn then
		return
	end
	-- PreSimulation: animatorn har redan skrivit sina Transform för bildrutan, fysiken läser dem efter
	st.conn = RunService.PreSimulation:Connect(function(dt: number)
		step(char, st, dt)
	end)
end

-- Hållposen på/av (alla klienter, för alla spelare med CrowbarDrawn).
function CrowbarSwing.hold(char: Model, on: boolean)
	local st = states[char]
	if not st then
		if not on then
			return
		end
		st = newState()
		states[char] = st
	end
	st.hold = on
	ensureRunning(char, st)
end

-- En sving. side = +1: uppladdning över höger axel, hugg ned åt vänster; -1: spegelvänt.
function CrowbarSwing.play(char: Model, side: number)
	local st = states[char]
	if not st then
		st = newState()
		states[char] = st
	end
	st.side = (side < 0) and -1 or 1
	st.swingT0 = os.clock()
	ensureRunning(char, st)
end

return CrowbarSwing
