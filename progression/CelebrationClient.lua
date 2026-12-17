--!strict
-- CELEBRATIONCLIENT (08-31, PROGRESSIONSDJUP): fyrverkerier vid extrakt / nivå / prestige.
-- Servern skickar bara (vem, vad); raketerna byggs HELT lokalt — samma verktygslåda som
-- mynningsflamman (Neon-delar + ParticleEmitter-engångs-Emit + PointLight + Debris).
-- Ankrade delar som flyttas för hand i Heartbeat: ingen fysik, inget som kan puttas.
-- (Diskkopia av SPS.CelebrationClient — Studio är sanningen.)

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")

local Remotes = require(RS.Shared.Net.Remotes)

local rng = Random.new()

-- Färgspråk per anledning (husstilen: amber = extrakt/interager, teal = maskin/framsteg)
local PALETTES: { [string]: { Color3 } } = {
	extract = {
		Color3.fromRGB(255, 176, 64), Color3.fromRGB(255, 214, 120), Color3.fromRGB(255, 240, 200),
	},
	level = {
		Color3.fromRGB(64, 200, 255), Color3.fromRGB(120, 235, 190), Color3.fromRGB(220, 250, 255),
	},
	prestige = {
		Color3.fromRGB(255, 90, 60), Color3.fromRGB(255, 200, 60), Color3.fromRGB(120, 200, 255),
		Color3.fromRGB(230, 120, 255), Color3.fromRGB(180, 255, 140),
	},
}
local ROCKETS = { extract = 4, level = 3, prestige = 8 }

local function burst(at: Vector3, color: Color3, big: boolean)
	local core = Instance.new("Part")
	core.Anchored = true
	core.CanCollide = false
	core.CanQuery = false
	core.CanTouch = false
	core.CastShadow = false
	core.Transparency = 1
	core.Size = Vector3.new(0.5, 0.5, 0.5)
	core.CFrame = CFrame.new(at)
	core.Parent = workspace

	local att = Instance.new("Attachment")
	att.Parent = core

	local p = Instance.new("ParticleEmitter")
	p.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	p.Color = ColorSequence.new(color)
	p.LightEmission = 1
	p.LightInfluence = 0
	p.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, big and 2.4 or 1.6),
		NumberSequenceKeypoint.new(1, 0),
	})
	p.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.05),
		NumberSequenceKeypoint.new(1, 1),
	})
	p.Lifetime = NumberRange.new(0.7, 1.4)
	p.Speed = NumberRange.new(big and 22 or 14, big and 34 or 22)
	p.SpreadAngle = Vector2.new(180, 180)
	p.Drag = 2.5
	p.Acceleration = Vector3.new(0, -14, 0) -- gnistorna faller som riktiga fyrverkerier
	p.Rate = 0
	p.Parent = att
	p:Emit(big and 90 or 50)

	local light = Instance.new("PointLight")
	light.Color = color
	light.Range = big and 48 or 32
	light.Brightness = big and 8 or 5
	light.Shadows = false
	light.Parent = core
	task.delay(0.35, function()
		if light.Parent then
			light.Enabled = false
		end
	end)

	Debris:AddItem(core, 2.2)
end

local function rocket(from: Vector3, color: Color3, big: boolean, delayS: number)
	task.delay(delayS, function()
		local r = Instance.new("Part")
		r.Shape = Enum.PartType.Ball
		r.Size = Vector3.new(0.35, 0.35, 0.35)
		r.Color = color
		r.Material = Enum.Material.Neon
		r.Anchored = true
		r.CanCollide = false
		r.CanQuery = false
		r.CanTouch = false
		r.CastShadow = false
		r.CFrame = CFrame.new(from)
		r.Parent = workspace

		local top = Instance.new("Attachment")
		top.Position = Vector3.new(0, 0.2, 0)
		top.Parent = r
		local bottom = Instance.new("Attachment")
		bottom.Position = Vector3.new(0, -0.2, 0)
		bottom.Parent = r
		local trail = Instance.new("Trail")
		trail.Attachment0 = top
		trail.Attachment1 = bottom
		trail.Color = ColorSequence.new(color)
		trail.Lifetime = 0.35
		trail.LightEmission = 1
		trail.LightInfluence = 0
		trail.FaceCamera = true
		trail.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.2),
			NumberSequenceKeypoint.new(1, 1),
		})
		trail.Parent = r

		local height = big and rng:NextNumber(34, 46) or rng:NextNumber(24, 34)
		local speed = 55
		local drift = Vector3.new(rng:NextNumber(-6, 6), 0, rng:NextNumber(-6, 6))
		local apex = from + Vector3.new(0, height, 0) + drift
		local dir = (apex - from).Unit
		local dist = (apex - from).Magnitude
		local travelled = 0
		local conn: RBXScriptConnection? = nil
		conn = RunService.Heartbeat:Connect(function(dt)
			if not r.Parent then
				if conn then
					conn:Disconnect()
				end
				return
			end
			travelled += speed * dt
			if travelled >= dist then
				if conn then
					conn:Disconnect()
				end
				burst(apex, color, big)
				r:Destroy()
				return
			end
			r.CFrame = CFrame.new(from + dir * travelled)
		end)
		Debris:AddItem(r, 3) -- säkerhetsnät om loopen tappas
	end)
end

Remotes.onClient("celebrate", function(who: Player, kind: string)
	if typeof(who) ~= "Instance" or not who:IsA("Player") then
		return
	end
	local char = who.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if not (root and root:IsA("BasePart")) then
		return
	end
	local palette = PALETTES[kind]
	if not palette then
		return
	end
	local n = ROCKETS[kind] or 3
	local base = (root :: BasePart).Position
	for i = 1, n do
		local from = base + Vector3.new(rng:NextNumber(-3, 3), 1, rng:NextNumber(-3, 3))
		local color = palette[rng:NextInteger(1, #palette)]
		rocket(from, color, kind == "prestige", (i - 1) * rng:NextNumber(0.15, 0.3))
	end
end)
