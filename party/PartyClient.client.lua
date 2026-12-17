--!nocheck
-- PARTY / SQUAD, klienten (2026-09-06, v3.1 "party tab", fyrkantig/lugn). PLAYERROOM: StarterPlayer.StarterPlayerScripts.PartyClient.
-- Repo: party/PartyClient.client.lua
--
--   FLIKEN            Tab-menyn har INVENTORY | JOBS | SQUAD hogst upp (flikvaxeln bor i QuestJournalClient,
--                     som for JOBS). SQUAD-fliken oppnar den har panelen OVANPA inventariet ("flikläge"):
--                     inventariet behaller InventoryOpen, panelen foljer inventariet (Tab/CLOSE stanger bada),
--                     INVENTORY-fliken stanger den (PanelSignal "party_close"), JOBS-fliken byter till journalen
--                     (journalen tands -> vi slacker oss). Journalen tand + P -> journalen slacker sig sjalv.
--   P / SQUAD-chipet  samma panel var som helst. Med inventariet uppe = flikläge; annars eget lage
--                     (satter InventoryOpen sjalv sa musen slapps, som arsenal/verkstad/karta).
--   Panelen           helskarmskanvas som journalen (1280x720 + UIScale, samma morka ton): YOUR SQUAD
--                     (Leave / Kick / MY STATION DOOR) till vanster, PLAYERS HERE (Invite) till hoger.
--                     I raiden bara squaden.
--   Inbjudan          ruta upptill: Accept / Decline (60 s). Ligger over alla paneler (DisplayOrder 48).
--   HUD               liten squadlista upptill till vanster (gron prick = i servern).
--   Markorer          BillboardGui over squadkamraternas huvuden, synlig genom vaggar (AlwaysOnTop).
--   Attribut pa PartyView (flikens etikett i QuestJournalClient): SquadCount, SquadMax, Invites.

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local UIS = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local Remotes = require(RS.Shared.Net.Remotes)
local Theme = require(RS.Shared.Theme)
local Components = require(RS.Shared.UI.Components)

local player = Players.LocalPlayer
local pg = player:WaitForChild("PlayerGui")

local P = Theme.Palette
local CANVAS = Theme.Canvas
-- Samma morka kanvas som journalen (QuestJournalClient), sa flikbytet inte hoppar i ton.
local INK = Color3.fromRGB(18, 20, 23)
local PLATE = Color3.fromRGB(38, 43, 50)
local LINE = Color3.fromRGB(74, 82, 92)
local TEXT = P.Chalk
local AMBER = P.SolarAmber
local GOOD = P.GoGreen
local DIM_T = 0.45 -- texttransparens for sekundar text

local state = { role = "lobby", partyId = "", leaderId = 0, members = {}, invites = {}, max = 4 }
local roomState = nil   -- { bay, lot, access } fran PlayerRoomService (bara lobbyn); nil = visa inget
local open = false
local tabMode = false   -- oppen ovanpa inventariet: inventariet ager InventoryOpen, vi ror det inte

-- ---------- helpers ----------
local function label(parent, text, x, y, w, h, size, font, color, xalign)
	local l = Components.label({ text = text, size = size, font = font, color = color, xalign = xalign })
	l.Position = UDim2.fromOffset(x, y)
	l.Size = UDim2.fromOffset(w, h)
	l.Parent = parent
	return l
end

local function button(parent, text, x, y, w, h, primary, fn)
	local b = Instance.new("TextButton")
	b.AutoButtonColor = true
	b.Position = UDim2.fromOffset(x, y)
	b.Size = UDim2.fromOffset(w, h)
	b.BackgroundColor3 = primary and AMBER or PLATE
	b.BackgroundTransparency = primary and 0 or 0.1
	b.BorderSizePixel = 0
	b.Font = Theme.Font.UIExtra
	b.TextSize = Theme.TextSize.Min
	b.TextColor3 = primary and P.Ink or TEXT
	b.Text = text
	Components.corner(b, 6)
	Components.stroke(b, 1, primary and AMBER or LINE, primary and 0.2 or 0.5)
	b.Activated:Connect(fn)
	b.Parent = parent
	return b
end

-- ---------- panel ----------
local gui = Instance.new("ScreenGui")
gui.Name = "PartyView"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = 46 -- samma lager som journalen: over inventariet (20), under flikvaxeln (47)
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui.Enabled = false
gui.Parent = pg

local scrim = Instance.new("Frame")
scrim.Size = UDim2.fromScale(1, 1)
scrim.BackgroundColor3 = Color3.new(0, 0, 0)
scrim.BackgroundTransparency = 0.4
scrim.BorderSizePixel = 0
scrim.Active = true
scrim.Parent = gui

local canvas = Instance.new("Frame")
canvas.Name = "Canvas"
canvas.AnchorPoint = Vector2.new(0.5, 0.5)
canvas.Position = UDim2.fromScale(0.5, 0.5)
canvas.Size = UDim2.fromOffset(CANVAS.X, CANVAS.Y)
canvas.BackgroundColor3 = INK
canvas.BackgroundTransparency = 0 -- tackande, inte genomskinlig: en sida, inte ett lager
canvas.BorderSizePixel = 0
canvas.Parent = scrim
Components.corner(canvas, 10) -- radien kapas av Theme.Radius.Max (0 = fyrkantigt) i Components.corner
Components.stroke(canvas, 1, LINE, 0)

local scale = Instance.new("UIScale")
scale.Parent = canvas
local function fit()
	local vp = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.new(1280, 720)
	scale.Scale = math.max(0.5, math.min(vp.X / CANVAS.X, (vp.Y - 96) / CANVAS.Y, 1))
end
fit()
if workspace.CurrentCamera then
	workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(fit)
end

-- LUGNARE 09-06 (design note: "less crowded, more human made"): bara rubriken. Ingen undertext, inga tangenttips --
-- flikraden och CLOSE sager allt som behovs.
label(canvas, "SQUAD", 28, 18, 400, 32, Theme.TextSize.H1, Theme.Font.Display, TEXT)

local closeBtn = Components.secondaryButton({ text = "CLOSE  X", size = UDim2.fromOffset(120, 32) })
closeBtn.AnchorPoint = Vector2.new(1, 0)
closeBtn.Position = UDim2.new(1, -22, 0, 18)
closeBtn.Parent = canvas

local COL_Y = 96
local COL_H = CANVAS.Y - COL_Y - 28   -- 596
local COL_W = 590
local function column(x, titleText)
	local card = Instance.new("Frame")
	card.Position = UDim2.fromOffset(x, COL_Y)
	card.Size = UDim2.fromOffset(COL_W, COL_H)
	card.BackgroundColor3 = PLATE
	card.BackgroundTransparency = 0
	card.BorderSizePixel = 0
	card.Parent = canvas
	Components.corner(card, 8)
	Components.stroke(card, 1, LINE, 0)
	local head = label(card, titleText, 16, 10, COL_W - 32, 20, Theme.TextSize.Caption, Theme.Font.UIExtra, AMBER)
	local scroll = Instance.new("ScrollingFrame")
	scroll.Position = UDim2.fromOffset(16, 40)
	scroll.Size = UDim2.fromOffset(COL_W - 32, COL_H - 56)
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.ScrollBarThickness = 5
	scroll.ScrollBarImageColor3 = LINE
	scroll.CanvasSize = UDim2.new()
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.Parent = card
	local lay = Instance.new("UIListLayout")
	lay.Padding = UDim.new(0, 8)
	lay.SortOrder = Enum.SortOrder.LayoutOrder
	lay.Parent = scroll
	return scroll, head
end
local leftList = column(28, "YOUR SQUAD")
local rightList, rightTitle = column(28 + COL_W + 44, "PLAYERS HERE")

local order = 0
local function row(parent, h, plain)
	order += 1
	local f = Instance.new("Frame")
	f.LayoutOrder = order
	f.Size = UDim2.new(1, -6, 0, h)
	f.BackgroundColor3 = INK
	f.BackgroundTransparency = plain and 1 or 0
	f.BorderSizePixel = 0
	f.Parent = parent
	if not plain then
		Components.stroke(f, 1, LINE, 0)
	end
	return f
end

local function textRow(parent, s, transparency)
	local f = row(parent, 30, true)
	local l = label(f, s, 4, 0, COL_W - 48, 30, Theme.TextSize.Caption, Theme.Font.UI, TEXT)
	l.TextTransparency = transparency or DIM_T
	return f
end

local function clear(f)
	for _, c in ipairs(f:GetChildren()) do
		if c:IsA("GuiObject") then c:Destroy() end -- UIListLayout ar ingen GuiObject: den star kvar
	end
end

local function inParty() return state.partyId ~= "" end
local function isLeader() return inParty() and state.leaderId == player.UserId end
local function memberIds()
	local s = {}
	for _, m in ipairs(state.members) do s[m.id] = true end
	return s
end

-- MY STATION DOOR (lobbyn): vem som far in i din station. Squaden kommer alltid in.
local ACCESS_BTNS = { { "friends", "FRIENDS" }, { "everyone", "EVERYONE" }, { "owner", "ONLY ME" } }
local function renderRoom()
	if not roomState then return end
	local h = row(leftList, 34, true)
	label(h, "MY STATION DOOR", 4, 10, 400, 20, Theme.TextSize.Caption, Theme.Font.UIExtra, AMBER)
	local rule = Instance.new("Frame")
	rule.AnchorPoint = Vector2.new(0, 1)
	rule.Position = UDim2.new(0, 4, 1, 0)
	rule.Size = UDim2.new(1, -8, 0, 1)
	rule.BackgroundColor3 = AMBER
	rule.BackgroundTransparency = 0.7
	rule.BorderSizePixel = 0
	rule.Parent = h
	if (roomState.bay or 0) == 0 then
		textRow(leftList, "Waiting for a free station...")
		return
	end
	textRow(leftList, ("Station %d  -  who may walk in. Your squad always can."):format(roomState.bay), 0.25)
	local r = row(leftList, 44, true)
	local x = 4
	for _, def in ipairs(ACCESS_BTNS) do
		local mode, lbl = def[1], def[2]
		local sel = roomState.access == mode
		button(r, lbl, x, 6, 130, 32, sel, function()
			if roomState and roomState.access ~= mode then
				pcall(function() Remotes.fireServer("room_access", mode) end)
			end
		end)
		x += 138
	end
end

local function render()
	clear(leftList)
	clear(rightList)
	order = 0
	if not inParty() then
		textRow(leftList, "No squad yet. Invite players from the list on the right.", 0.2)
		textRow(leftList, "A squad drops together, lands together, can't hurt each other")
		textRow(leftList, "and comes home to the leader's station.")
	else
		for _, m in ipairs(state.members) do
			local r = row(leftList, 44)
			local dot = Instance.new("Frame")
			dot.Position = UDim2.fromOffset(14, 17)
			dot.Size = UDim2.fromOffset(10, 10)
			dot.BackgroundColor3 = m.here and GOOD or LINE
			dot.BorderSizePixel = 0
			dot.Parent = r
			Components.corner(dot, 5)
			local suffix = ((m.id == state.leaderId) and "   (leader)" or "") .. (m.here and "" or "   -  away")
			label(r, tostring(m.name) .. suffix, 34, 0, 380, 44, Theme.TextSize.Body, Theme.Font.UIBold,
				(m.id == player.UserId) and AMBER or TEXT)
			if isLeader() and m.id ~= player.UserId then
				local uid = m.id
				local b = button(r, "KICK", 0, 8, 90, 28, false, function() Remotes.fireServer("party_kick", uid) end)
				b.AnchorPoint = Vector2.new(1, 0)
				b.Position = UDim2.new(1, -10, 0, 8)
			end
		end
		local foot = row(leftList, 44, true)
		local cnt = label(foot, ("%d / %d in the squad"):format(#state.members, state.max), 4, 0, 300, 44,
			Theme.TextSize.Caption, Theme.Font.UI, TEXT)
		cnt.TextTransparency = DIM_T
		local lv = button(foot, "LEAVE SQUAD", 0, 6, 150, 32, true, function() Remotes.fireServer("party_leave") end)
		lv.AnchorPoint = Vector2.new(1, 0)
		lv.Position = UDim2.new(1, -10, 0, 6)
	end
	renderRoom()

	if state.role == "raid" then
		rightTitle.Text = "IN THE RAID"
		textRow(rightList, "Squads are formed back in the station.")
		return
	end
	rightTitle.Text = "PLAYERS HERE"
	local ids = memberIds()
	local canInvite = (not inParty()) or (isLeader() and #state.members < state.max)
	local n = 0
	for _, pl in ipairs(Players:GetPlayers()) do
		if pl ~= player and not ids[pl.UserId] then
			n += 1
			local r = row(rightList, 44)
			label(r, pl.DisplayName, 16, 0, 380, 44, Theme.TextSize.Body, Theme.Font.UIBold, TEXT)
			if canInvite then
				local uid = pl.UserId
				local b = button(r, "INVITE", 0, 8, 100, 28, true, function() Remotes.fireServer("party_invite", uid) end)
				b.AnchorPoint = Vector2.new(1, 0)
				b.Position = UDim2.new(1, -10, 0, 8)
			end
		end
	end
	if n == 0 then
		textRow(rightList, "Nobody else here yet.")
	elseif not canInvite then
		textRow(rightList, isLeader() and "The squad is full." or "Only the leader can invite.")
	end
end

-- ---------- oppna / stang ----------
local function invGuiOpen()
	local g = pg:FindFirstChild("InventoryGui")
	return g ~= nil and g:IsA("ScreenGui") and g.Enabled
end

local function setOpen(on)
	if open == on then return end
	if on then
		if invGuiOpen() then
			tabMode = true                          -- flikläge: inventariet ager InventoryOpen
		elseif player:GetAttribute("InventoryOpen") then
			return                                  -- handlare/verkstad/karta ar uppe: ror inte
		else
			tabMode = false
			player:SetAttribute("InventoryOpen", true)
		end
		open = true
		gui.Enabled = true
		render()
	else
		open = false
		gui.Enabled = false
		if not tabMode then
			player:SetAttribute("InventoryOpen", nil)
		end
		tabMode = false
	end
end
closeBtn.Activated:Connect(function() setOpen(false) end)

-- Foljer inventariet och journalen (bada ScreenGui i PlayerGui). InventoryGui byggs om vid varje respawn
-- (InventoryClient bor i StarterCharacterScripts) -- darfor bindning pa ChildAdded, inte en sparad referens.
local function bind(inst)
	if not inst:IsA("ScreenGui") then return end
	if inst.Name == "InventoryGui" then
		inst:GetPropertyChangedSignal("Enabled"):Connect(function()
			if inst.Enabled then
				-- inventariet kom upp under en oppen panel: da ager inventariet InventoryOpen fran och med nu
				if open and not tabMode then tabMode = true end
			elseif open and tabMode then
				setOpen(false)                      -- Tab / CLOSE i inventariet stanger fliken med
			end
		end)
	elseif inst.Name == "QuestJournalGui" then
		inst:GetPropertyChangedSignal("Enabled"):Connect(function()
			if inst.Enabled and open then setOpen(false) end   -- JOBS-fliken: en vy i taget
		end)
	end
end
for _, c in ipairs(pg:GetChildren()) do bind(c) end
pg.ChildAdded:Connect(bind)
-- Langsam puls som i journalen: ett inventarium som forsvinner (respawn) eller byter flagga under en gammal
-- koppling far inte lamna fliken uppe over ingenting.
local nextTick = 0
RunService.Heartbeat:Connect(function()
	if os.clock() < nextTick then return end
	nextTick = os.clock() + 0.1
	if open and tabMode and not invGuiOpen() then setOpen(false) end
end)

UIS.InputBegan:Connect(function(input, gp)
	if gp then return end
	if input.KeyCode == Enum.KeyCode.P then
		setOpen(not open)
	elseif input.KeyCode == Enum.KeyCode.Escape and open then
		setOpen(false)
	end
end)

-- PanelSignal: "party" (SQUAD-chipet nere till vanster, SQUAD-fliken) vaxlar; "party_close" (INVENTORY-fliken) stanger.
do
	local ui = RS:FindFirstChild("Shared")
	ui = ui and ui:FindFirstChild("UI")
	local sig = ui and ui:FindFirstChild("PanelSignal")
	if sig and sig:IsA("BindableEvent") then
		sig.Event:Connect(function(which)
			if which == "party" then
				setOpen(not open)
			elseif which == "party_close" then
				setOpen(false)
			end
		end)
	end
end

-- ---------- inbjudan ----------
local inviteGui = Instance.new("ScreenGui")
inviteGui.Name = "PartyInvite"
inviteGui.ResetOnSpawn = false
inviteGui.IgnoreGuiInset = true
inviteGui.DisplayOrder = 48 -- over inventariet, journalen och flikvaxeln: en inbjudan ska ga att svara pa direkt
inviteGui.Enabled = false
inviteGui.Parent = pg
local invFrame = Instance.new("Frame")
invFrame.AnchorPoint = Vector2.new(0.5, 0)
invFrame.Position = UDim2.new(0.5, 0, 0, 90)
invFrame.Size = UDim2.fromOffset(380, 78)
invFrame.BackgroundColor3 = INK
invFrame.BorderSizePixel = 0
invFrame.Parent = inviteGui
Components.corner(invFrame, 8)
Components.stroke(invFrame, 1, AMBER, 0.3)
local invText = label(invFrame, "", 14, 8, 350, 22, Theme.TextSize.Caption, Theme.Font.UIBold, TEXT)
local currentInvite = nil
button(invFrame, "ACCEPT", 14, 38, 110, 28, true, function()
	if currentInvite then Remotes.fireServer("party_respond", currentInvite.partyId, true) end
end)
button(invFrame, "DECLINE", 134, 38, 110, 28, false, function()
	if currentInvite then Remotes.fireServer("party_respond", currentInvite.partyId, false) end
end)
local altHint = label(invFrame, "hold ALT to click", 254, 42, 120, 20, Theme.TextSize.Min, Theme.Font.UI, TEXT)
altHint.TextTransparency = DIM_T

local function renderInvite()
	currentInvite = state.invites[1]
	if currentInvite then
		invText.Text = tostring(currentInvite.fromName) .. " invited you to a squad"
		inviteGui.Enabled = true
	else
		inviteGui.Enabled = false
	end
end

-- ---------- HUD ----------
local hud = Instance.new("ScreenGui")
hud.Name = "PartyHud"
hud.ResetOnSpawn = false
hud.DisplayOrder = 5
hud.Enabled = false
hud.Parent = pg
local hudFrame = Instance.new("Frame")
hudFrame.Position = UDim2.fromOffset(16, 130)
hudFrame.Size = UDim2.fromOffset(180, 20)
hudFrame.BackgroundTransparency = 1
hudFrame.Parent = hud

local function renderHud()
	clear(hudFrame)
	if not inParty() then hud.Enabled = false return end
	hud.Enabled = true
	label(hudFrame, "SQUAD", 0, 0, 100, 14, 10, Theme.Font.UIExtra, AMBER)
	local y = 16
	for _, m in ipairs(state.members) do
		local dot = Instance.new("Frame")
		dot.Position = UDim2.fromOffset(0, y + 5)
		dot.Size = UDim2.fromOffset(6, 6)
		dot.BackgroundColor3 = m.here and GOOD or LINE
		dot.BorderSizePixel = 0
		dot.Parent = hudFrame
		label(hudFrame, tostring(m.name) .. ((m.id == state.leaderId) and " *" or ""), 12, y, 160, 16, 11,
			Theme.Font.UIBold, (m.id == player.UserId) and AMBER or TEXT)
		y += 16
	end
	hudFrame.Size = UDim2.fromOffset(180, y)
end

-- ---------- markorer ----------
local markers = {}   -- userId -> BillboardGui

local function removeMarker(uid)
	local g = markers[uid]
	if g then g:Destroy() end
	markers[uid] = nil
end

local function placeMarker(pl)
	removeMarker(pl.UserId)
	local char = pl.Character
	local head = char and (char:FindFirstChild("Head") or char:FindFirstChild("HumanoidRootPart"))
	if not head then return end
	local g = Instance.new("BillboardGui")
	g.Name = "SquadMarker"
	g.Adornee = head
	g.AlwaysOnTop = true
	g.Size = UDim2.fromOffset(140, 30)
	g.StudsOffset = Vector3.new(0, 2.4, 0)
	g.MaxDistance = 500
	g.LightInfluence = 0
	local l = Instance.new("TextLabel")
	l.Size = UDim2.fromScale(1, 0.6)
	l.BackgroundTransparency = 1
	l.Font = Theme.Font.UIExtra
	l.TextSize = 12
	l.TextColor3 = AMBER
	l.TextStrokeTransparency = 0.4
	l.Text = pl.DisplayName
	l.Parent = g
	local c = Instance.new("TextLabel")
	c.Position = UDim2.fromScale(0, 0.6)
	c.Size = UDim2.fromScale(1, 0.4)
	c.BackgroundTransparency = 1
	c.Font = Theme.Font.UIExtra
	c.TextSize = 12
	c.TextColor3 = AMBER
	c.TextStrokeTransparency = 0.4
	c.Text = "v"
	c.Parent = g
	g.Parent = pg
	markers[pl.UserId] = g
end

local hooked = {}
local function refreshMarkers()
	local ids = memberIds()
	for uid in pairs(markers) do
		if not ids[uid] or uid == player.UserId then removeMarker(uid) end
	end
	for _, m in ipairs(state.members) do
		if m.id ~= player.UserId then
			local pl = Players:GetPlayerByUserId(m.id)
			if pl then
				if not markers[m.id] then placeMarker(pl) end
				if not hooked[pl] then
					hooked[pl] = true
					pl.CharacterAdded:Connect(function()
						task.wait(0.5)
						if memberIds()[pl.UserId] then placeMarker(pl) end
					end)
				end
			end
		end
	end
end

-- ---------- state ----------
-- Flikens etikett (QuestJournalClient laser attributen pa PartyView): antal i squaden, vantande inbjudningar.
local function publish()
	gui:SetAttribute("SquadCount", inParty() and #state.members or 0)
	gui:SetAttribute("SquadMax", state.max or 4)
	gui:SetAttribute("Invites", #(state.invites or {}))
end
publish()

Remotes.onClient("party_state", function(s)
	if type(s) ~= "table" then return end
	state = s
	state.members = state.members or {}
	state.invites = state.invites or {}
	state.max = state.max or 4
	publish()
	renderInvite()
	renderHud()
	refreshMarkers()
	if open then render() end
end)
Players.PlayerAdded:Connect(function() if open then render() end end)
Players.PlayerRemoving:Connect(function(pl)
	removeMarker(pl.UserId)
	if open then task.defer(render) end
end)

task.delay(1, function() Remotes.fireServer("party_hello") end)

-- Stationsdorren (bara lobbyn skickar room_state; i raiden finns remoten inte -> vantar 10 s i egen trad, sen tyst).
task.spawn(function()
	Remotes.onClient("room_state", function(s)
		if type(s) ~= "table" then return end
		roomState = s
		if open then render() end
	end)
	pcall(function() Remotes.fireServer("room_hello") end)
end)

print("[PartyClient] v3 redo -- P, SQUAD-chipet eller SQUAD-fliken i Tab-menyn")
