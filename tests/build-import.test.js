import { test } from 'bun:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { inflateSync } from 'node:zlib';
import { importPlayerBuild } from '../src/build-import.js';
import { encodeBuild } from '../src/build-engine.js';

const exported = await readFile(new URL('../examples/leap-slam-starter.xml', import.meta.url), 'utf8');

test('import preserves a foreign character and evaluates its active Leap Slam encounter', async () => {
  // Move Leap Slam to the second group to exercise the saved selectors. Give the
  // player different equipment, notes and a boss, and leave a stale cached DPS.
  const player = exported
    .replace(/(<SkillSet id="1">\s*)(<Skill\b[\s\S]*?<\/Skill>)(\s*)(<Skill\b[\s\S]*?<\/Skill>)/, '$1$4$3$2')
    .replace('mainSocketGroup="1"', 'mainSocketGroup="2"')
    .replace('name="skill_number" number="1"', 'name="skill_number" number="2"')
    .replace('name="enemyIsBoss" string="None"', 'name="enemyIsBoss" string="Boss"')
    .replaceAll('Stone Knuckle', 'Player Maul')
    .replace('level="16" nameSpec="Leap Slam" quality="0"', 'level="15" nameSpec="Leap Slam" quality="12"')
    .replace('Playing the build', 'Player notes &amp; gear')
    .replace(/stat="TotalDPS" value="[^"]+"/, 'stat="TotalDPS" value="99999999"');
  const baseline = await importPlayerBuild({ xml: player });
  const pasted = await importPlayerBuild({ importCode: encodeBuild(player) });
  assert.deepEqual(baseline.choices, { level: 70, priority: 'balanced', weapon: 'shield' });
  assert.equal(baseline.summary.source, 'imported');
  assert.equal(baseline.summary.encounter.enemyIsBoss, 'Boss');
  assert.equal(baseline.summary.selection.mainSocketGroup, 2);
  assert.match(baseline.summary.selection.mainHand, /Player Maul/);
  assert.ok(baseline.summary.metrics.dps > 0 && baseline.summary.metrics.dps < 99999999);
  assert.ok(baseline.summary.metrics.radiusMetres > 0);
  assert.ok(baseline.summary.passives.allocatedNodeIds.length > 30);
  assert.match(baseline.xml, /Player notes &amp; gear/);
  assert.match(baseline.xml, /level="15" nameSpec="Leap Slam" quality="12"/);
  assert.equal(baseline.xml, pasted.xml);
  assert.equal(inflateSync(Buffer.from(baseline.importCode, 'base64url')).toString(), baseline.xml);
  assert.equal(baseline.summary.provenance.sourceXmlSha256, pasted.summary.provenance.sourceXmlSha256);
  assert.equal(pasted.summary.provenance.format, 'shareCode');
  assert.deepEqual(pasted.summary.metrics, baseline.summary.metrics);
}, 60_000);

test('rejects malformed, ambiguous, oversized, and external input before calculation', async () => {
  for (const [args, reason] of [
    [{}, /exactly one/],
    [{ xml: exported, importCode: 'abc' }, /exactly one/],
    [{ xml: '/tmp/my-build.xml' }, /paths and URLs/],
    [{ importCode: 'https://pobb.in/example' }, /paths and URLs/],
    [{ importCode: 'this-is-no-build' }, /Invalid PoB2 share code/],
    [{ xml: '<' + ' '.repeat(512 * 1024) }, /512 KiB/],
    [{ importCode: encodeBuild(' '.repeat(513 * 1024)) }, /512 KiB/],
    [{ xml: '<PathOfBuilding/>' }, /PathOfBuilding2/],
    [{ xml: '<PathOfBuilding2><Build></PathOfBuilding2>' }, /targetVersion|close tag/],
    [{ xml: exported.replace('treeVersion="0_5"', 'treeVersion="0_2"') }, /0.5 tree/],
    [{ xml: '<!DOCTYPE PathOfBuilding2><PathOfBuilding2/>' }, /DTDs/],
    [{ xml: exported.replace('<Calcs>', '<Calcs/><Calcs>') }, /duplicate Calcs/],
    [{ xml: exported.replace('<Import ', '<Import importLink="https://example.org/" ') }, /External references/],
    [{ xml: exported.replace('itemPbURL=""', 'itemPbURL="external-reference"') }, /External references/],
    [{ xml: exported.replace('<Party ', '<Party><ImportedBuffs/></Party><Party ') }, /party buffs/i],
    [{ xml: exported.replace('<CustomModifierBlock enabled', '<CustomModifierBlock>example</CustomModifierBlock><CustomModifierBlock enabled') }, /custom modifier/],
  ]) await assert.rejects(importPlayerBuild(args), reason);
});

test('rejects ambiguous selectors, illegal gem levels, and invalid passive allocations', async () => {
  const inconsistent = exported.replace('name="skill_number" number="1"', 'name="skill_number" number="2"');
  await assert.rejects(importPlayerBuild({ xml: inconsistent }), /same Leap Slam group/);
  const unknown = exported.replace('variantId="LeapSlam"', 'variantId="UnknownSavedVariant"');
  await assert.rejects(importPlayerBuild({ xml: unknown }), /inconsistent gem\/variant/);
  const level = exported.replace('SupportGemBrutalityTwo" level="1"', 'SupportGemBrutalityTwo" level="3"');
  await assert.rejects(importPlayerBuild({ xml: level }), /gem level/);
  const disabled = exported.replace('enabled="true" includeInFullDPS="true"', 'enabled="false" includeInFullDPS="true"');
  await assert.rejects(importPlayerBuild({ xml: disabled }), /enabled, socketed Leap Slam/);
  const dropped = exported.replace('strNodes="1200,', 'strNodes="999999,1200,');
  await assert.rejects(importPlayerBuild({ xml: dropped }), /restore the Strength override/);
  const nodes = exported.match(/ nodes="([\d,]+)"/)[1];
  for (const set of [1, 2]) {
    const overspent = exported.replace('<Sockets/>', `<WeaponSet${set} nodes="${nodes}"/><Sockets/>`);
    await assert.rejects(importPlayerBuild({ xml: overspent }), /point budget/);
  }
}, 60_000);
