--!strict
-- CELEBRATION (08-31, PROGRESSIONSDJUP): fyrverkerier vid extrakt / nivå / prestige.
-- Servern BESTÄLLER bara (vem, vad) till alla klienter — partiklarna byggs lokalt i
-- CelebrationClient (samma verktyg som mynningsflamman). Ingen fysik, inget att fuska med.

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")

local Remotes = require(RS.Shared.Net.Remotes)

local CelebrationService = {}

local KINDS = { extract = true, level = true, prestige = true }
local started = false

function CelebrationService.start()
	if started then
		return
	end
	started = true
	Remotes.declare("celebrate")
end

-- who: spelaren det firas FÖR (fyrverkerierna går upp från hens karaktär hos ALLA klienter)
function CelebrationService.fire(who: Player, kind: string)
	if not KINDS[kind] then
		return
	end
	CelebrationService.start()
	for _, p in Players:GetPlayers() do
		Remotes.fireClient("celebrate", p, who, kind)
	end
end

return CelebrationService
