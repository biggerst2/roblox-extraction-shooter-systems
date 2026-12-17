# Roblox extraction-shooter systems (Luau)

## What it is

Server and client systems I wrote in Luau in August and September 2026 for an unfinished, unpublished Roblox extraction shooter: players drop into a raid map, loot, and must reach an extraction point to keep what they carry. The scripts lived in Roblox Studio places; this repository is a curated copy organised by system. It is not a complete game: shared modules these scripts require (profile storage, inventory, ledger, remotes, environment config) and all models, sounds and animations are not included.

The repository holds 54 Luau scripts (about 15,900 lines), one Node.js test runner and one Python calibration script. Many code comments and log messages are in Swedish.

## Architecture, by system

**`extraction/` (9 scripts, about 2,900 lines).** One shared countdown cycle per extraction point, owned by the server: Idle, Booting (4 s at a console, cancelled if the operator walks away), Extracting (30 s, doors open, lights flash), Sealing (4 s), departure (everyone inside is moved and the ship lifts), Departed (14 s), back to Idle. The client sends no arguments, so it cannot choose a ship, a player or a time. `ExtractionShared` holds phases, zone maths and model lookups; phases replicate as attributes, so screens and lights need no remotes. `ExtractionSettle` is the single place where a successful extraction becomes permanent (it was written after a bug where the extraction moved the player to the lobby but nobody settled the raid, so loot and XP were lost). `Raid_ExtractionRunner` and `Raid_ExtractionSettle` are the raid-place variants; `ExtractionLobbyAdapter` moves the character with `PivotTo` without respawning; `Boot_SmokeTestP2` runs the whole raid loop (entry, atomic loot take with distance check, server extraction, settle to stash, death, corpse crate).

**`progression/` (22 scripts and `calibrate.py`, about 3,500 lines).** `ProgressionService` banks kill XP in memory during a raid and pays it out in the raid's deterministic settle grant, so there is one DataStore write per raid and no new duplication path. `EconomyService` is the only debitor of soft currency (buy, sell at 60 % of the vendor price, repair). `ValueModel` derives every item's value and rarity tier from its own stats with a power law `value = k * power^e` per item class, fitted by least squares in log space against the earlier hand-set catalogue (R² in log space 0.83 to 0.94 per class; `calibrate.py` does the fit). `LootTables`, `QuestService` and `Quests` (quests activate and pay out automatically), `SkillService` and `Skills` (the point budget is always derived from level, never stored), `WorkshopService` and `Recipes` (all-or-nothing crafting), `CosmeticsService` and `SkinsConfig` (skins paint clones only, never templates), `CelebrationService` and its client. Four smoke tests (`SmokeTestProgression`, `SmokeTestEconomy`, `SmokeTestHub`, `SmokeTestSkins`) run inside Studio behind a `SmokeTests` attribute.

**`party/` (4 scripts, about 1,200 lines).** Squads of up to four in the lobby (invite, respond, leave, kick). When one member drops, all present members go in one `TeleportAsync` to the same raid server; the party is rebuilt from validated teleport data on arrival, friendly fire is blocked inside the squad, drop pods land near each other, and on return a squad converges on its home server through a MemoryStore record. `PartyClient` is the squad UI; `HudKeysClient` is the clickable key-hint bar.

**`loadout/` (3 scripts, about 700 lines).** What a player puts on in the lobby is what they spawn with in the raid, and everything on the body at extraction goes back to the stash. Three layers with one writer each: the stash (owned items), the loadout rig (carried between raids) and the live rig during a raid; rig items are held in escrow during the raid. `LoadoutProbe` is a Studio-only test probe.

**`gear/` (1 script, about 1,050 lines).** `GearService_v2`: equipment slots, container grids from vest and backpack, weapon slots, magazines and ammunition, all owned by the server; the client gets snapshots and sends requests. Nothing ever disappears: what does not fit drops to the ground in its bag.

**`doors_glass/` (7 scripts plus tests, about 6,500 lines).** `DoorService` builds door leaves from opening records and rebuilds the same layout at runtime from attributes; doors start open and toggle with a key. `GlassService` is server-authoritative breakable glass: panes are real parts tagged `BreakableGlass`, there is no client-to-server remote, and only server code breaks glass. `GlassClient` plays local shard effects. `CombatServer.glass_hook.lua` and `CrowbarMeleeService.glass.lua` are copies of the combat server and the melee service with glass handling added (shots continue through a broken pane with reduced range; the melee swing fan breaks glass), and a hard iteration cap replaces two unbounded wait loops in the melee service. `tests/` runs everything outside Studio: `roblox_stub.lua` (about 1,900 lines) emulates the Roblox API in plain Luau, `prelude.lua` adds assertions, and `run_tests.mjs` assembles one harness per test file.

## What I ran and what happened

- Door, glass, combat and melee tests (2026-09-14, Luau CLI against the stub): glass and doors 95 passed, 0 failed; glass client 18 passed, 0 failed; combat hook 22 passed, 0 failed; melee 25 passed, 0 failed. The stub flagged one NaN vector in two of the runs.
- In-Studio smoke suites (Play runs on 2026-08-31, as recorded in my work log): raid loop 24/24, economy 27/27, hub 15/15, progression 24/24, loot 151/151. The skins suite later passed 21/21. These ran inside the private place and cannot be rerun from this repository because the shared modules are missing.
- The extraction settle step was written after a real bug (loot and XP lost on extraction) that the raid smoke test exposed; the fix is recorded in the code header.
- The game was never published. Beyond the tests above, the systems are unvalidated with real players.

## Repository layout

```
extraction/    extraction cycle, settle, lobby adapter, raid smoke test
progression/   XP, economy, value model, loot tables, quests, skills, workshop, cosmetics, smoke tests
party/         squads, cross-server teleport, squad UI, key hints
loadout/       lobby rig <-> stash <-> raid loadout
gear/          equipment, grids, weapon slots, ammunition
doors_glass/   doors, breakable glass, combat and melee hooks; tests/ with Roblox stub and runner
```

File suffixes follow the Studio script type: `.server.lua` Script, `.client.lua` LocalScript, `.module.lua` or none ModuleScript.

## How to run

- Door and glass tests: Node.js 18 or newer and the Luau CLI (https://github.com/luau-lang/luau). `LUAU=/path/to/luau node doors_glass/tests/run_tests.mjs`. Harnesses and logs go to `doors_glass/tests/out/`.
- `progression/calibrate.py`: Python 3 standard library only; writes `calibration_report.txt` next to where it is run.
- The other systems need a Roblox place with the shared modules they `require` (`Shared.Net.Remotes`, `InventoryService`, `GrantService`, `LedgerService`, `EnvConfig`, `TeleportDataSchema` and others), which are not part of this repository.

## Limitations

- Not runnable as a game from this repository; it shows system design and server-side validation, not a playable build.
- Place ids, asset ids and all art, audio and animation assets are removed; `GlassClient` uses a placeholder sound id.
- Comments are largely in Swedish.
- `CombatServer.glass_hook.lua` and `CrowbarMeleeService.glass.lua` are patched copies; the test fixture `tests/fixtures/CrowbarMeleeService.original.lua` is the unpatched melee service kept for comparison.
