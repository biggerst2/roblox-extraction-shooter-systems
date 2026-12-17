--!strict
-- PROGRESSIONCLIENT (2026-08-31) — XP-baren. Utan den är nivåsystemet osynligt för spelaren
-- och "XP-baren rör sig ALLTID" (Progression.lua:s retentionsregel) är ett påstående ingen ser.
--
-- Ritar ENBART serverns sanning (xp_state). Ingen lokal spekulation: `pending` är XP som är
-- BANKAD i raiden och ännu inte utbetald — den visas som ett separat spöke i baren, inte som
-- riktig progress, för det är precis vad den är (dör man utan settle betalas den ändå ut).

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Theme = require(RS.Shared.Theme)
local Remotes = require(RS.Shared.Net.Remotes)

local player = Players.LocalPlayer
local P = Theme.Palette

local gui = Instance.new("ScreenGui")
gui.Name = "ProgressionHud"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = Theme.DisplayOrder.Hud
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui.Parent = player:WaitForChild("PlayerGui")

local root = Instance.new("Frame")
root.Name = "Root"
root.AnchorPoint = Vector2.new(0, 0)
root.Position = UDim2.fromOffset(24, 24)
root.Size = UDim2.fromOffset(232, 46)
root.BackgroundColor3 = P.Ink
root.BackgroundTransparency = 0.28
root.BorderSizePixel = 0
root.Parent = gui
local rc = Instance.new("UICorner")
rc.CornerRadius = UDim.new(0, Theme.Radius.Card)
rc.Parent = root

local function label(parent: Instance, text: string, size: number, font: Enum.Font, color: Color3)
	local l = Instance.new("TextLabel")
	l.BackgroundTransparency = 1
	l.Text = text
	l.TextSize = size
	l.Font = font
	l.TextColor3 = color
	l.TextXAlignment = Enum.TextXAlignment.Left
	l.Parent = parent
	return l
end

-- LVL-plakett
local badge = Instance.new("Frame")
badge.Position = UDim2.fromOffset(8, 8)
badge.Size = UDim2.fromOffset(52, 30)
badge.BackgroundColor3 = P.SolarAmber
badge.BorderSizePixel = 0
badge.Parent = root
local bc = Instance.new("UICorner")
bc.CornerRadius = UDim.new(0, Theme.Radius.Chip)
bc.Parent = badge
local lvlText = label(badge, "1", Theme.TextSize.H2, Theme.Font.Display, P.Ink)
lvlText.Size = UDim2.fromScale(1, 1)
lvlText.TextXAlignment = Enum.TextXAlignment.Center

local lvlCaption = label(root, "LVL", 10, Theme.Font.UIExtra, P.Chalk)
lvlCaption.Position = UDim2.fromOffset(8, 0)
lvlCaption.Size = UDim2.fromOffset(52, 10)
lvlCaption.TextXAlignment = Enum.TextXAlignment.Center
lvlCaption.TextTransparency = 0.35

-- XP-spår
local track = Instance.new("Frame")
track.Position = UDim2.fromOffset(68, 22)
track.Size = UDim2.fromOffset(154, 10)
track.BackgroundColor3 = P.Concrete
track.BackgroundTransparency = 0.55
track.BorderSizePixel = 0
track.Parent = root
local tc = Instance.new("UICorner")
tc.CornerRadius = UDim.new(1, 0)
tc.Parent = track

-- Spöket: bankad XP som ännu inte betalats ut. Ligger UNDER fyllnaden.
local ghost = Instance.new("Frame")
ghost.Size = UDim2.fromScale(0, 1)
ghost.BackgroundColor3 = P.CautionYellow
ghost.BackgroundTransparency = 0.45
ghost.BorderSizePixel = 0
ghost.ZIndex = 2
ghost.Parent = track
local gc = Instance.new("UICorner")
gc.CornerRadius = UDim.new(1, 0)
gc.Parent = ghost

local fill = Instance.new("Frame")
fill.Size = UDim2.fromScale(0, 1)
fill.BackgroundColor3 = P.SolarAmber
fill.BorderSizePixel = 0
fill.ZIndex = 3
fill.Parent = track
local fc = Instance.new("UICorner")
fc.CornerRadius = UDim.new(1, 0)
fc.Parent = fill

local xpText = label(root, "0 / 100", 12, Theme.Font.Numeric, P.Chalk)
xpText.Position = UDim2.fromOffset(68, 6)
xpText.Size = UDim2.fromOffset(154, 14)
xpText.TextTransparency = 0.3

local pendText = label(root, "", 12, Theme.Font.UIBold, P.CautionYellow)
pendText.Position = UDim2.fromOffset(68, 34)
pendText.Size = UDim2.fromOffset(154, 12)
pendText.TextXAlignment = Enum.TextXAlignment.Right

-- Toast för enskilda XP-vinster
local toastHolder = Instance.new("Frame")
toastHolder.BackgroundTransparency = 1
toastHolder.Position = UDim2.fromOffset(24, 74)
toastHolder.Size = UDim2.fromOffset(232, 120)
toastHolder.Parent = gui
local tl = Instance.new("UIListLayout")
tl.SortOrder = Enum.SortOrder.LayoutOrder
tl.Padding = UDim.new(0, 4)
tl.Parent = toastHolder

local SOURCE_TEXT = {
	bot_kill = "Kill",
	player_kill = "Player kill",
	protected_kill = "Protected target",
	extract = "Extracted",
	death_run = "Run complete",
	quest_complete = "Quest",
	daily_task = "Daily",
	first_extract_of_day = "First extract today",
}

local order = 0
local function toast(text: string, color: Color3)
	order += 1
	local f = Instance.new("Frame")
	f.LayoutOrder = order
	f.Size = UDim2.fromOffset(232, 24)
	f.BackgroundColor3 = P.Ink
	f.BackgroundTransparency = 0.3
	f.BorderSizePixel = 0
	f.Parent = toastHolder
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(1, 0)
	c.Parent = f
	local l = label(f, "  " .. text, 13, Theme.Font.UIBold, color)
	l.Size = UDim2.fromScale(1, 1)
	task.delay(2.2, function()
		TweenService:Create(f, TweenInfo.new(0.3), { BackgroundTransparency = 1 }):Play()
		TweenService:Create(l, TweenInfo.new(0.3), { TextTransparency = 1 }):Play()
		task.delay(0.35, function()
			f:Destroy()
		end)
	end)
end

local last = { level = 1 }

local function render(s: any)
	if type(s) ~= "table" then
		return
	end
	last = s
	lvlText.Text = tostring(s.level)
	local maxed = s.level >= s.maxLevel
	xpText.Text = maxed and "MAX" or ("%d / %d"):format(s.xp, s.xpNext)
	local pct = maxed and 1 or math.clamp(s.pct or 0, 0, 1)
	TweenService:Create(fill, TweenInfo.new(0.25), { Size = UDim2.fromScale(pct, 1) }):Play()
	local pend = s.pending or 0
	if pend > 0 and not maxed and s.xpNext > 0 then
		local gp = math.clamp((s.xp + pend) / s.xpNext, 0, 1)
		TweenService:Create(ghost, TweenInfo.new(0.25), { Size = UDim2.fromScale(gp, 1) }):Play()
		pendText.Text = ("+%d banked"):format(pend)
	else
		ghost.Size = UDim2.fromScale(0, 1)
		pendText.Text = ""
	end
	-- Skyddad spelare: visa det, annars är "mina kills gav 2 XP" en osynlig regel
	badge.BackgroundColor3 = s.protected and P.SignalTeal or P.SolarAmber
	lvlCaption.Text = s.protected and "PROTECTED" or "LVL"
end

Remotes.onClient("xp_state", render)
Remotes.onClient("xp_gain", function(source: string, amount: number, _pending: number)
	toast(("+%d  %s"):format(amount, SOURCE_TEXT[source] or source),
		source == "protected_kill" and P.CautionYellow or P.SolarAmber)
end)
Remotes.onClient("xp_levelup", function(level: number)
	toast(("LEVEL %d"):format(level), P.GoGreen)
	local pop = TweenService:Create(badge, TweenInfo.new(0.18, Enum.EasingStyle.Back), { Size = UDim2.fromOffset(60, 34) })
	pop:Play()
	pop.Completed:Connect(function()
		TweenService:Create(badge, TweenInfo.new(0.18), { Size = UDim2.fromOffset(52, 30) }):Play()
	end)
end)

-- Tona ned när inventoryt är öppet (InventoryClient sätter attributet på LocalPlayer)
player:GetAttributeChangedSignal("InventoryOpen"):Connect(function()
	local open = player:GetAttribute("InventoryOpen") == true
	TweenService:Create(root, TweenInfo.new(0.15), { BackgroundTransparency = open and 0.85 or 0.28 }):Play()
end)

-- Skalning som resten av UI:t (canvas 1280x720)
local scale = Instance.new("UIScale")
scale.Parent = gui
local function resize()
	local v = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.new(1280, 720)
	scale.Scale = math.clamp(math.min(v.X / Theme.Canvas.X, v.Y / Theme.Canvas.Y), Theme.ScaleMin, Theme.ScaleMax)
end
resize()
if workspace.CurrentCamera then
	workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(resize)
end

-- Be om läget: servern pushar vid profilladdning, men klienten kan ha kopplat på efteråt.
task.delay(1, function()
	Remotes.fireServer("xp_request")
end)
