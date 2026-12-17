#!/usr/bin/env node
// run_tests.mjs -- runs the door/glass/combat/crowbar Luau tests without Roblox Studio.
// Trimmed from the original project runner: it keeps only the harness assembly for the four
// tests in this folder (the original also tested a map installer that lives in another repository).
// Each harness = roblox_stub.lua + prelude.lua + the scripts under test + one test file,
// executed by the open-source Luau CLI (https://github.com/luau-lang/luau).
// usage: LUAU=/path/to/luau node tests/run_tests.mjs [--only glass_door,client,combat,crowbar]
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const SYS = path.resolve(HERE, '..');
const LUAU = process.env.LUAU || 'luau';
const OUT = path.join(HERE, 'out');
const FIX = path.join(HERE, 'fixtures');
const onlyArg = process.argv.indexOf('--only');
const ONLY = onlyArg > 0 ? new Set(process.argv[onlyArg + 1].split(',')) : null;
const read = (p) => fs.readFileSync(p, 'utf8');

function fnDef(target, name, src) {
  return `${target}[${JSON.stringify(name)}] = function(script, ...)\n${src}\nend\n`;
}
function harnessFor(testFile) {
  const parts = [read(path.join(HERE, 'roblox_stub.lua')), read(path.join(HERE, 'prelude.lua'))];
  const reg = [];
  reg.push(fnDef('__MODULE_FUNCS', 'GlassService', read(path.join(SYS, 'GlassService.lua'))));
  reg.push(fnDef('__MODULE_FUNCS', 'DoorService', read(path.join(SYS, 'DoorService.lua'))));
  reg.push(fnDef('__SCRIPTS', 'GlassBoot', read(path.join(SYS, 'GlassServiceBoot.server.lua'))));
  reg.push(fnDef('__SCRIPTS', 'DoorBoot', read(path.join(SYS, 'DoorServiceBoot.server.lua'))));
  const client = read(path.join(SYS, 'GlassClient.client.lua'));
  reg.push(fnDef('__SCRIPTS', 'GlassClient', client));
  const soundAnchor = 'local SHATTER_SOUND_ID = PLACEHOLDER_SOUND_ID';
  if (client.split(soundAnchor).length !== 2) throw new Error('GlassClient: sound anchor not found exactly once');
  reg.push(fnDef('__SCRIPTS', 'GlassClientSound', client.replace(soundAnchor, 'local SHATTER_SOUND_ID = "rbxassetid://1234567"')));
  reg.push(fnDef('__SCRIPTS', 'CombatPatched', read(path.join(SYS, 'CombatServer.glass_hook.lua'))));
  reg.push(fnDef('__SCRIPTS', 'CrowbarPatched', read(path.join(SYS, 'CrowbarMeleeService.glass.lua'))));
  reg.push(fnDef('__SCRIPTS', 'CrowbarOriginal', read(path.join(FIX, 'CrowbarMeleeService.original.lua'))));
  reg.push(fnDef('__MODULE_FUNCS', 'CrowbarSwing', read(path.join(FIX, 'CrowbarSwing.lua'))));
  parts.push(reg.join('\n'));
  parts.push(read(path.join(HERE, testFile)));
  return parts.join('\n');
}

fs.mkdirSync(OUT, { recursive: true });
const TESTS = [['glass_door', 'test_glass_door.lua'], ['client', 'test_client.lua'], ['combat', 'test_combat.lua'], ['crowbar', 'test_crowbar.lua']];
let failed = 0;
for (const [key, file] of TESTS) {
  if (ONLY && !ONLY.has(key)) continue;
  const h = path.join(OUT, `harness_${key}.lua`);
  fs.writeFileSync(h, harnessFor(file));
  const r = spawnSync(LUAU, [h], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  const log = (r.stdout || '') + (r.stderr ? '\n--- stderr ---\n' + r.stderr : '');
  fs.writeFileSync(path.join(OUT, `harness_${key}.log`), log);
  const mm = /TESTS (\S+): (\d+) passed, (\d+) failed/.exec(r.stdout || '');
  const ok = r.status === 0 && mm && Number(mm[3]) === 0;
  if (!ok) failed++;
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${file}: ${mm ? `${mm[2]} passed, ${mm[3]} failed` : 'no result line'}`);
}
console.log(failed === 0 ? 'ALL TESTS PASSED' : `${failed} TEST FILE(S) FAILED`);
process.exit(failed === 0 ? 0 : 1);
