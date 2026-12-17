--!strict
-- DEV-ONLY: P2-röktest — hela raid-varvet på kartan: entry -> loot-låda (atomisk take,
-- avståndsvalidering) -> server-extraktion -> settle till stash -> död -> lik-låda.
-- Körs EFTER SmokeTest (P1). Skriker vid fel.

local Players = game:GetService("Players")
local CollectionService = game:GetService("CollectionService")
local ServerStorage = game:GetService("ServerStorage")
local SSS = game:GetService("ServerScriptService")
local RS = game:GetService("ReplicatedStorage")

local EnvConfig = require(SSS.Core.EnvConfig)
if not EnvConfig.useMock then
	return
end
-- LOOT v2 (08-22): röktesterna teleporterar+dödar spelaren. Körs BARA när workspace-attributet SmokeTests == true.
if workspace:GetAttribute("SmokeTests") ~= true then
	return
end

local PlayerDataService = require(SSS.Data.PlayerDataService)
local RaidEntryService = require(SSS.Raid.RaidEntryService)
local RaidInventoryService = require(SSS.Raid.RaidInventoryService)
local LootContainerService = require(SSS.Raid.LootContainerService)
local DownService = require(SSS.Raid.DownService)

local function runFor(player: Player)
	-- Vänta ut P1-testet
	local profile
	for _ = 1, 100 do
		profile = PlayerDataService.get(player)
		if profile then
			break
		end
		task.wait(0.2)
	end
	if not profile then
		warn("[SmokeTestP2] FAIL: ingen profil")
		return
	end
	task.wait(5)
	local data = profile.Data

	local pass, fail = 0, 0
	local function check(name: string, cond: boolean, detail: string?)
		if cond then
			pass += 1
		else
			fail += 1
			warn(("[SmokeTestP2] FAIL %s %s"):format(name, detail or ""))
		end
	end

	local char = player.Character :: Model
	local root = char:FindFirstChild("HumanoidRootPart") :: BasePart

	-- 1) Dev-raid entry
	local ok, err = RaidEntryService.commit(profile, player.UserId, "p2_raid_1", "sorting_yards", {}, {})
	check("entry", ok == true, tostring(err))
	player:SetAttribute("InRaid", true)
	player:SetAttribute("MoveGrace", os.clock() + 5)
	char:PivotTo(CFrame.new(4200, 6, 1750))
	task.wait(0.3)

	-- 2) Loot-låda: droppa vid fötterna, ta den
	LootContainerService.drop(root.Position + Vector3.new(3, 0, 0), { { def = "scrap_metal", qty = 2, fir = true } }, "test")
	task.wait(0.2)
	local box: BasePart? = nil
	for _, inst in workspace:GetChildren() do
		if inst.Name == "LootDrop" and inst:IsA("BasePart") and (inst.Position - root.Position).Magnitude < 20 then
			box = inst
			break
		end
	end
	check("loot_box_spawned", box ~= nil)
	if box then
		local took = LootContainerService.take(player, box)
		check("loot_taken", took == true)
		check("loot_count_attr", player:GetAttribute("RaidLootCount") == 2, tostring(player:GetAttribute("RaidLootCount")))
	end

	-- 3) Avståndsvalidering: låda 200 studs bort => reject
	LootContainerService.drop(root.Position + Vector3.new(200, 0, 0), { { def = "bandage", qty = 1, fir = true } }, "test_far")
	task.wait(0.2)
	local farBox: BasePart? = nil
	for _, inst in workspace:GetChildren() do
		if inst.Name == "LootDrop" and inst:IsA("BasePart") and (inst.Position - root.Position).Magnitude > 100 then
			farBox = inst
			break
		end
	end
	if farBox then
		check("distance_reject", LootContainerService.take(player, farBox) == false)
		farBox:Destroy()
	end

	-- 4) Server-extraktion via KARTANS RIKTIGA extraction point.
	-- Testet pekade tidigare pa (4080, 4, 1760) -- Extract_SouthPass i SortingYards, en karta
	-- som numera ligger PARKERAD i ServerStorage. Ingen del i Workspace bar taggen "ExtractZone",
	-- sa halls-i-zonen-vagen loste aldrig ut, raiden settlades aldrig, och steg 5 nedan settlade
	-- den som "died". Det var det "extract_outcome died" som spokat i konsollen.
	-- Nu kors raketbunkerns riktiga cykel, med nedkortade tider.
	local scrapBefore = data.stash.stacks.scrap_metal or 0
	local point: Instance? = nil
	for _, m in CollectionService:GetTagged("ExtractionPoint") do
		if m:IsDescendantOf(workspace) then
			point = m
			break
		end
	end
	check("extract_point_in_workspace", point ~= nil)

	if point then
		-- Korta ner cykeln. Originalvardena laggs tillbaka efterat.
		local saved: { [string]: any } = {}
		for attr, fast in { BootTime = 0.5, ExtractionTime = 2, SealTime = 0.5 } :: { [string]: number } do
			saved[attr] = point:GetAttribute(attr)
			point:SetAttribute(attr, fast)
		end

		local computer = point:FindFirstChild("Computer", true)
		local stand = computer and (computer :: BasePart).Position + Vector3.new(0, 3, 5)
			or (point :: Model):GetPivot().Position + Vector3.new(0, 3, 0)

		player:SetAttribute("MoveGrace", os.clock() + 8)
		char:PivotTo(CFrame.new(stand))
		task.wait(0.5)

		local signals = ServerStorage:WaitForChild("ExtractionSignals", 10)
		local startSignal: Instance? = signals and signals:FindFirstChild("StartRequestServer") or nil
		check("extract_start_signal", startSignal ~= nil)
		if startSignal then
			(startSignal :: BindableEvent):Fire(player)
		end

		local settled = false
		for _ = 1, 120 do
			task.wait(0.25)
			if not data.raid.active then
				settled = true
				break
			end
		end
		check("extract_settled", settled)
		check("extract_outcome", data.raid.outcome == "extracted", data.raid.outcome)
		check("extract_loot_in_stash", (data.stash.stacks.scrap_metal or 0) == scrapBefore + 2, tostring(data.stash.stacks.scrap_metal))
		check("extract_attr_cleared", player:GetAttribute("InRaid") == nil)

		for attr, original in saved do
			point:SetAttribute(attr, original)
		end
	end

	-- ExtractionLobbyAdapter kontrollerar i 6 s att lobbyflytten holl och drar tillbaka
	-- spelaren om han glider. Steg 5 flyttar karaktaren igen -- vanta ut fonstret forst,
	-- annars slass de tva om positionen mitt i dodstestet.
	task.wait(7)

	-- 5) Död: ny raid, loot i fickan, dö => lik-låda + settle died
	char = player.Character :: Model
	root = char:FindFirstChild("HumanoidRootPart") :: BasePart
	local ok2 = RaidEntryService.commit(profile, player.UserId, "p2_raid_2", "sorting_yards", {}, {})
	check("entry2", ok2 == true)
	player:SetAttribute("InRaid", true)
	player:SetAttribute("MoveGrace", os.clock() + 5)
	char:PivotTo(CFrame.new(4300, 6, 1500))
	task.wait(0.2)
	RaidInventoryService.add(player, { { def = "scrap_metal", qty = 3, fir = true } })
	local deathPos = (char:FindFirstChild("HumanoidRootPart") :: BasePart).Position
	local hum = char:FindFirstChildOfClass("Humanoid") :: Humanoid

	local function corpseNear(): boolean
		for _, inst in workspace:GetChildren() do
			if inst:IsA("Model") and inst.Name:sub(1, 7) == "Corpse_" then
				local pp = inst.PrimaryPart
				if pp and (pp.Position - deathPos).Magnitude < 25 then
					return true
				end
			end
		end
		return false
	end

	-- 5a) DÖDSSYSTEMET (08-27): en dödlig träff DÖDAR INTE en spelare - den lägger ned honom.
	-- hum.Health = 0 gör inte längre något: Död-tillståndet är avstängt på varje karaktär.
	local o1 = DownService.damage(hum, 9999, false)
	task.wait(0.3)
	check("lethal_hit_downs", o1 == "downed", tostring(o1))
	check("downed_attr", char:GetAttribute("Downed") == true)
	check("downed_still_alive", hum.Health > 0, tostring(hum.Health))
	local downRoot = char:FindFirstChild("HumanoidRootPart") :: BasePart
	check("downed_anchored", downRoot.Anchored == true)
	-- Liket är DÖDEN, inte nedslaget: ingen kropp får byggas medan han ligger och andas.
	check("no_corpse_while_downed", not corpseNear())

	-- 5b) VEM SOM HELST får resa: prompten sitter på kroppen, utan lagkontroll någonstans.
	local torso = char:FindFirstChild("UpperTorso")
	local prompt = torso and (torso :: any):FindFirstChildOfClass("ProximityPrompt") or nil
	check("revive_prompt_attached", prompt ~= nil)

	-- 5c) Resningen: ReviveService sätter Downed=false när klippet gått i mål.
	char:SetAttribute("Downed", false)
	task.wait(0.4)
	check("stands_up", (char:FindFirstChild("HumanoidRootPart") :: BasePart).Anchored == false)
	check("walkspeed_restored", hum.WalkSpeed > 0, tostring(hum.WalkSpeed))

	-- 5d) Andra dödliga träffen inom spärren = RIKTIG död (annars kan två spelare hålla
	-- varandra vid liv i oändlighet mitt i en eldstrid). Härifrån går det gamla
	-- dödsflödet vidare precis som förut: Humanoid.Died -> CorpseService.
	local o2 = DownService.damage(hum, 9999, false)
	check("second_hit_kills", o2 == "killed", tostring(o2))
	task.wait(1)
	check("death_settled", data.raid.active == false and data.raid.outcome == "died", data.raid.outcome)
	-- LOOT v2 (08-22): P2-marklådan vid död är borttagen — KROPPEN är looten (CorpseService bygger
	-- Corpse_<namn> ~1.2 s efter döden och registrerar den som LootWorld kind="corpse").
	task.wait(1.6)
	local corpseBox = false
	for _, inst in workspace:GetChildren() do
		if inst:IsA("Model") and inst.Name:sub(1, 7) == "Corpse_" then
			local pp = inst.PrimaryPart
			if pp and (pp.Position - deathPos).Magnitude < 25 then
				corpseBox = true
				break
			end
		end
	end
	check("corpse_body_spawned", corpseBox)
	check("raid_loot_cleared", player:GetAttribute("RaidLootCount") == 0 or player:GetAttribute("RaidLootCount") == nil)

	print(("[SmokeTestP2] KLART: %d PASS, %d FAIL"):format(pass, fail))
	workspace:SetAttribute("SmokeP2Done", true) -- sekvensering: SmokeTestLoot väntar på denna
end

Players.PlayerAdded:Connect(function(p)
	task.spawn(runFor, p)
end)
for _, p in Players:GetPlayers() do
	task.spawn(runFor, p)
end