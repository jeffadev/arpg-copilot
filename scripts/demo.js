import assert from 'node:assert/strict';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { resolve, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { inflateSync } from 'node:zlib';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';

const server = fileURLToPath(new URL('../src/server.js', import.meta.url));
const directory = resolve(process.argv[2] || '.cache/demo');
const client = new Client({ name: 'leap-slam-demo', version: '1.0.0' });

async function call(name, args) {
  const result = await client.callTool({ name, arguments: args });
  const message = result.content[0]?.text;
  if (result.isError) throw new Error(message);
  return JSON.parse(message);
}

function verifyExport(build) {
  const xml = inflateSync(Buffer.from(build.importCode, 'base64url')).toString('utf8');
  assert.match(xml, /<PathOfBuilding2>/);
  assert.match(xml, /variantId="LeapSlam"/);
  assert.match(xml, /treeVersion="0_5"/);
  const { checks, verification, comparison, passives } = build.summary;
  assert.ok(checks.ok && verification.reimported && verification.passives && verification.gems);
  assert.equal(comparison.options.length, 2);
  assert.notEqual(comparison.options[0].metrics.dps, comparison.options[1].metrics.dps);
  assert.equal(passives.points.used, passives.points.budget);
  assert.equal(passives.points.ascendancyUsed, passives.points.ascendancyBudget);
  return xml;
}

try {
  await client.connect(new StdioClientTransport({ command: process.execPath, args: [server] }));
  console.log('Player: I want a tanky Leap Slam starter.');
  const first = await call('draft_build', {});
  assert.equal(first.status, 'needs_weapon');
  console.log('Copilot:', first.question);
  console.log('Player: Mace and shield.');
  const brief = await call('draft_build', { buildId: first.buildId, version: first.version, weapon: 'shield' });
  const original = { buildId: brief.buildId, version: brief.version };
  assert.equal(brief.status, 'awaiting_approval');
  await assert.rejects(call('generate_build', original), /approval/i);
  console.log('Copilot:', brief.brief);
  console.log('Player: Build it.');
  await call('approve_build', original);
  const starter = await call('generate_build', original);
  const starterXML = verifyExport(starter);
  assert.equal(await readFile(starter.xmlPath, 'utf8'), starterXML);
  const { passives, loadout, comparison } = starter.summary;
  console.log(`Copilot: Allocated ${passives.points.used} shared points and ${passives.points.ascendancyUsed} Titan points.`);
  for (const node of passives.notables.filter(node => ['Lay Siege', 'Mysterious Lineage', 'Behemoth'].includes(node.name))) {
    console.log(`  ${node.name} — ${node.reason}`);
  }
  for (const group of loadout.skills) {
    console.log(`  ${group.name} (level ${group.level})${group.supports.length ? ' + ' + group.supports.join(', ') : ''}`);
  }
  console.log(comparison.scenario);
  for (const { support, metrics } of comparison.options) {
    console.log(`  ${support}: ${Math.round(metrics.dps)} hit DPS at ${metrics.attacksPerSecond.toFixed(2)} attacks/s.`);
  }
  console.log(`Selected ${comparison.selected}. Additional mana needed at full attack speed: ${starter.summary.metrics.manaShortfallPerSecond.toFixed(1)}/s.`);

  console.log('Player: Give me more defense.');
  const revised = await call('revise_build', { ...original, priority: 'defense' });
  const revision = { buildId: revised.buildId, version: revised.version };
  assert.equal(revised.basedOnVersion, original.version);
  await assert.rejects(call('generate_build', revision), /approval/i);
  console.log('Copilot:', revised.brief);
  console.log('Player: Go ahead.');
  await call('approve_build', revision);
  const defensive = await call('generate_build', revision);
  const defensiveXML = verifyExport(defensive);
  assert.equal(await readFile(defensive.xmlPath, 'utf8'), defensiveXML);
  assert.equal(await readFile(starter.xmlPath, 'utf8'), starterXML);
  assert.deepEqual(starter.summary.loadout.equipment, defensive.summary.loadout.equipment);
  assert.ok(defensive.changes.physicalMaxHit.delta > 0);
  assert.ok(defensive.changes.dps.delta < 0);
  assert.equal((await call('generate_build', original)).importCode, starter.importCode);

  await mkdir(directory, { recursive: true });
  await writeFile(join(directory, 'leap-slam-starter.xml'), starterXML);
  await writeFile(join(directory, 'leap-slam-defense.xml'), defensiveXML);
  console.log('Verified revision:', defensive.changes);
  console.log('Passive refunds to switch:', defensive.refunds);
  console.log('Importable XML builds:', directory);
} finally {
  await client.close();
}
