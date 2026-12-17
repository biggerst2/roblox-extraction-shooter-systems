--!nocheck
-- KNAPPRADEN (2026-09-06): tangenthjalpen nere till vanster, alltid synlig medan man spelar.
-- SAMMA fil i BADA platserna: StarterPlayer.StarterPlayerScripts.HudKeysClient.
-- Repo: party/HudKeysClient.client.lua
--
-- Varje chip ar tangent + vad den gor, och chipet ar en KNAPP: klick/tryck gor samma sak som tangenten
-- (PanelSignal = RS.Shared.UI.PanelSignal, samma BindableEvent som stationsprompterna anvander):
--   TAB  STASH (lobbyn) / BAG (raiden)  -> "inventory"  (InventoryClient)
--   P    SQUAD                           -> "party"      (PartyClient)
--   J    JOBS                            -> "jobs"       (QuestJournalClient)
--   M    MAP                             -> "map"        (HandMapClient, bara raiden)
--   ALT  hall nere = musen slapps. Attributet CursorFree satts pa spelaren; CombatClient laser det,
--        slutar lasa pekaren i mitten och skjuter/siktar/svingar inte medan den ar fri.
-- Raden goms nar en panel ar oppen (InventoryOpen): da ligger JOBS-knappen och panelernas egna hints dar.
-- Forsta 10 s efter spawn i lobbyn lyser TAB-chipet "OPEN YOUR STASH" (design note: "make sure players know
-- that Tab is to open their stash").

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local UIS = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")

local Theme = require(RS.Shared.Theme)
local P = Theme.Palette

local player = Players.LocalPlayer
local pg = player:WaitForChild("PlayerGui")

-- Plats: raid om MapRegistry kanner igen placeId (samma grind som HandMapClient); spelarrummen = lobbyn.
local isRaid = false
pcall(function()
	local MR = require(RS.Shared.MapRegistry)
	isRaid = MR.mapIdForPlace(game.PlaceId) ~= nil
end)
if workspace:FindFirstChild("PlayerRooms") then
	isRaid = false
end

local touchOnly = UIS.TouchEnabled and not UIS.KeyboardEnabled
local SPAWN_GLOW = 10 -- s: TAB-chipet lyser efter spawn (lobbyn)
local CHIP_H = 36

local function fire(which)
	local sig = RS:FindFirstChild("Shared")
	sig = sig and sig:FindFirstChild("UI")
	sig = sig and sig:FindFirstChild("PanelSignal")
	if sig and sig:IsA("BindableEvent") then
		sig:Fire(which)
	end
end

-- ---------- raden ----------
local gui = Instance.new("ScreenGui")
gui.Name = "HudKeys"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = Theme.DisplayOrder.Hud + 1
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui.Parent = pg

local row = Instance.new("Frame")
row.Name = "Row"
row.AnchorPoint = Vector2.new(0, 1)
row.Position = UDim2.new(0, 14, 1, -14)
row.AutomaticSize = Enum.AutomaticSize.X
row.Size = UDim2.fromOffset(0, CHIP_H)
row.BackgroundTransparency = 1
row.Parent = gui
local layout = Instance.new("UIListLayout")
layout.FillDirection = Enum.FillDirection.Horizontal
layout.VerticalAlignment = Enum.VerticalAlignment.Center
layout.SortOrder = Enum.SortOrder.LayoutOrder
layout.Padding = UDim.new(0, 8)
layout.Parent = row

local function chip(order, key, label, onClick)
	local b = Instance.new("TextButton")
	b.Name = label
	b.LayoutOrder = order
	b.AutomaticSize = Enum.AutomaticSize.X
	b.Size = UDim2.fromOffset(0, CHIP_H)
	b.BackgroundColor3 = P.Ink
	b.BackgroundTransparency = 0.28
	b.BorderSizePixel = 0
	b.Text = ""
	b.AutoButtonColor = onClick ~= nil
	b.Parent = row
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, Theme.Radius.Chip)
	corner.Parent = b
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 6)
	pad.PaddingRight = UDim.new(0, 12)
	pad.Parent = b
	local inner = Instance.new("UIListLayout")
	inner.FillDirection = Enum.FillDirection.Horizontal
	inner.VerticalAlignment = Enum.VerticalAlignment.Center
	inner.SortOrder = Enum.SortOrder.LayoutOrder
	inner.Padding = UDim.new(0, 8)
	inner.Parent = b

	local cap = Instance.new("TextLabel")
	cap.Name = "Key"
	cap.LayoutOrder = 1
	cap.AutomaticSize = Enum.AutomaticSize.X
	cap.Size = UDim2.fromOffset(0, 24)
	cap.BackgroundColor3 = P.Chalk
	cap.BorderSizePixel = 0
	cap.Font = Theme.Font.UIExtra
	cap.TextSize = 13
	cap.TextColor3 = P.Ink
	cap.Text = key
	cap.Visible = not touchOnly
	cap.Parent = b
	local capCorner = Instance.new("UICorner")
	capCorner.CornerRadius = UDim.new(0, 5)
	capCorner.Parent = cap
	local capPad = Instance.new("UIPadding")
	capPad.PaddingLeft = UDim.new(0, 7)
	capPad.PaddingRight = UDim.new(0, 7)
	capPad.Parent = cap

	local l = Instance.new("TextLabel")
	l.Name = "Label"
	l.LayoutOrder = 2
	l.AutomaticSize = Enum.AutomaticSize.X
	l.Size = UDim2.fromOffset(0, CHIP_H)
	l.BackgroundTransparency = 1
	l.Font = Theme.Font.UIBold
	l.TextSize = Theme.TextSize.Caption
	l.TextColor3 = P.Chalk
	l.Text = label
	l.Parent = b

	if onClick then
		b.Activated:Connect(onClick)
	end

	local self = { button = b, label = l, text = label }
	-- glow(true, text): amber chip med svart text (uppmarksamhet); glow(false): tillbaka till normal.
	function self.glow(on, text)
		l.Text = text or self.text
		l.TextColor3 = on and P.Ink or P.Chalk
		TweenService:Create(b, TweenInfo.new(0.18), {
			BackgroundColor3 = on and P.SolarAmber or P.Ink,
			BackgroundTransparency = on and 0 or 0.28,
		}):Play()
	end
	return self
end

local chips = {}
chips.stash = chip(1, "TAB", isRaid and "BAG" or "STASH", function() fire("inventory") end)
chips.squad = chip(2, "P", "SQUAD", function() fire("party") end)
if script.Parent:FindFirstChild("QuestJournalClient") then
	chips.jobs = chip(3, "J", "JOBS", function() fire("jobs") end)
end
if isRaid and script.Parent:FindFirstChild("HandMapClient") then
	chips.map = chip(4, "M", "MAP", function() fire("map") end)
end
if not touchOnly then
	chips.alt = chip(5, "ALT", "HOLD = FREE CURSOR", nil)
end

-- ---------- fri pekare (Alt) ----------
local free = false
local function setFree(on)
	if free == on then
		return
	end
	free = on
	player:SetAttribute("CursorFree", on or nil)
	if chips.alt then
		chips.alt.glow(on, on and "CURSOR FREE  -  CLICK A BUTTON" or nil)
	end
end
local function isAlt(input)
	return input.KeyCode == Enum.KeyCode.LeftAlt or input.KeyCode == Enum.KeyCode.RightAlt
end
UIS.InputBegan:Connect(function(input)
	if isAlt(input) then
		setFree(true)
	end
end)
UIS.InputEnded:Connect(function(input)
	if isAlt(input) then
		setFree(false)
	end
end)
UIS.WindowFocusReleased:Connect(function()
	setFree(false)
end)

-- ---------- synlighet + spawn-glow ----------
local glowToken = 0
local function refresh()
	local panel = player:GetAttribute("InventoryOpen") == true
	gui.Enabled = not panel
	if panel then
		-- stashen (eller nagon annan panel) ar oppen: da har spelaren hittat den, slack uppmaningen
		glowToken += 1
		chips.stash.glow(false)
	end
end
player:GetAttributeChangedSignal("InventoryOpen"):Connect(refresh)
refresh()

local function spawnGlow()
	if isRaid then
		return
	end
	glowToken += 1
	local tk = glowToken
	chips.stash.glow(true, "OPEN YOUR STASH")
	task.delay(SPAWN_GLOW, function()
		if tk == glowToken then
			chips.stash.glow(false)
		end
	end)
end
player.CharacterAdded:Connect(function()
	task.delay(1.5, spawnGlow)
end)
if player.Character then
	task.delay(1.5, spawnGlow)
end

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
