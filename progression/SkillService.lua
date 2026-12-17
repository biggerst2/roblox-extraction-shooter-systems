--!strict
-- SKILLSERVICE (08-31, PROGRESSIONSDJUP): poängbokföring + effekt-attribut för Config.Skills.
--
-- MODELL:
--   * Poängtaket HÄRLEDS alltid: (nivå-1) * POINTS_PER_LEVEL. Lagras aldrig — då kan det
--     aldrig divergera från nivåstegen (kritikerregeln: EN källa).
--   * allocate muterar skills.spent (profil, autosave täcker); respec kostar scrip (sänka)
--     och debiteras med samma disciplin som EconomyService (ledger, kill switches).
--   * Effekterna skrivs som ATTRIBUT på Player + Character — konsumenterna läser därifrån
--     (GearRuntime/CombatServer/EquipmentVisuals server-side; SprintClient/CombatClient klient).
--     Player-attributet är sanningen (överlever respawn); char-attributet är bekvämlighet.

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local SSS = game:GetService("ServerScriptService")

local Skills = require(RS.Shared.Config.Skills)
local Remotes = require(RS.Shared.Net.Remotes)
local Telemetry = require(SSS.Core.Telemetry)

local function PDS()
	return require(SSS.Data.PlayerDataService)
end
local function Ledger()
	return require(SSS.Data.LedgerService)
end
local function Config()
	return require(SSS.Core.ConfigService)
end

local SkillService = {}

-- ============================ LÄSNING ======================================
function SkillService.pointsTotal(data: any): number
	local lvl = (data.progression and data.progression.level) or 1
	return math.max(0, (lvl - 1) * Skills.POINTS_PER_LEVEL)
end

function SkillService.pointsSpent(data: any): number
	local n = 0
	for _, pts in (data.skills and data.skills.spent) or {} do
		n += pts
	end
	return n
end

function SkillService.effectsOf(data: any): { [string]: number }
	return Skills.effects((data.skills and data.skills.spent) or {})
end

-- ============================ ATTRIBUT =====================================
local function setAttrs(target: Instance, fx: { [string]: number })
	target:SetAttribute("SkillStaminaMult", fx.staminaMult)
	target:SetAttribute("SkillReloadMult", fx.reloadMult)
	target:SetAttribute("SkillRecoilMult", fx.recoilMult)
	target:SetAttribute("SkillSearchMult", fx.searchMult)
	target:SetAttribute("SkillExtraCells", fx.extraCells)
	target:SetAttribute("SkillHpBonus", fx.hpBonus)
	target:SetAttribute("SkillDamageTakenMult", fx.damageTakenMult)
end

function SkillService.applyAttributes(player: Player)
	local data = PDS().getData(player)
	if not data then
		return
	end
	local fx = SkillService.effectsOf(data)
	setAttrs(player, fx)
	local char = player.Character
	if char then
		setAttrs(char, fx)
	end
end

-- ============================ MUTATION =====================================
function SkillService.allocate(player: Player, branchId: string): (boolean, string?)
	if Config().isKilled("all_writes") then
		return false, "disabled"
	end
	local data = PDS().getData(player)
	if not data then
		return false, "not_ready"
	end
	local branch = Skills.byId[branchId]
	if not branch then
		return false, "unknown_branch"
	end
	local spent = data.skills.spent
	local cur = spent[branchId] or 0
	if cur >= branch.max then
		return false, "branch_maxed"
	end
	if SkillService.pointsSpent(data) >= SkillService.pointsTotal(data) then
		return false, "no_points"
	end
	spent[branchId] = cur + 1
	SkillService.applyAttributes(player)
	Telemetry.emit("skill_allocate", { user_id = player.UserId, branch = branchId, pts = cur + 1 })
	return true, nil
end

function SkillService.respec(player: Player): (boolean, string?)
	if Config().isKilled("all_writes") or Config().isKilled("econ") then
		return false, "disabled"
	end
	local data = PDS().getData(player)
	if not data then
		return false, "not_ready"
	end
	if SkillService.pointsSpent(data) == 0 then
		return false, "nothing_to_reset"
	end
	if (data.currency.soft or 0) < Skills.RESPEC_COST then
		return false, "no_funds"
	end
	data.currency.soft -= Skills.RESPEC_COST
	data.skills.spent = {}
	Ledger().record(data, "respec", { soft = -Skills.RESPEC_COST })
	SkillService.applyAttributes(player)
	return true, nil
end

-- Prestige nollar poängen UTAN kostnad (ProgressionService anropar med data direkt —
-- attributen appliceras av anroparen när Player finns).
function SkillService.resetForPrestige(data: any)
	if data.skills then
		data.skills.spent = {}
	end
end

-- ============================ KLIENTSYNK ====================================
function SkillService.snapshot(player: Player): any?
	local data = PDS().getData(player)
	if not data then
		return nil
	end
	local branches = {}
	for _, b in Skills.BRANCHES do
		table.insert(branches, {
			id = b.id, name = b.name, desc = b.desc, max = b.max,
			spent = data.skills.spent[b.id] or 0,
		})
	end
	return {
		branches = branches,
		total = SkillService.pointsTotal(data),
		spent = SkillService.pointsSpent(data),
		effects = SkillService.effectsOf(data),
		respecCost = Skills.RESPEC_COST,
	}
end

function SkillService.push(player: Player)
	if player.Parent == nil then
		return
	end
	local snap = SkillService.snapshot(player)
	if snap then
		Remotes.fireClient("skill_state", player, snap)
	end
end

local started = false
function SkillService.start()
	if started then
		return
	end
	started = true
	Remotes.declare("skill_state")
	Remotes.onServer("skill_request", { ratePerSec = 1, burst = 3 }, function(player)
		SkillService.push(player)
	end)
	Remotes.onServer("skill_spend", {
		ratePerSec = 4, burst = 8,
		validate = function(branchId)
			return type(branchId) == "string" and #branchId <= 32
		end,
	}, function(player, branchId: string)
		local ok, err = SkillService.allocate(player, branchId)
		if not ok then
			Remotes.fireClient("skill_state", player, SkillService.snapshot(player) or false)
		end
		if ok then
			SkillService.push(player)
		end
		local _ = err
	end)
	Remotes.onServer("skill_respec", { ratePerSec = 1, burst = 2 }, function(player)
		local ok = SkillService.respec(player)
		if ok then
			SkillService.push(player)
		end
	end)
	PDS().onLoaded(function(player, _data)
		SkillService.applyAttributes(player)
		SkillService.push(player)
	end)
	local function hook(p: Player)
		p.CharacterAdded:Connect(function()
			task.defer(SkillService.applyAttributes, p)
		end)
	end
	Players.PlayerAdded:Connect(hook)
	for _, p in Players:GetPlayers() do
		hook(p)
		task.defer(SkillService.applyAttributes, p)
	end
end

return SkillService
