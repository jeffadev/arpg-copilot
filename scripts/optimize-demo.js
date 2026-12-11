import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { deflateSync, inflateSync } from 'node:zlib';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';
import { load } from 'cheerio';

const server = fileURLToPath(new URL('../src/server.js', import.meta.url));
const client = new Client({ name: 'leap-slam-optimization-demo', version: '1.0.0' });

async function call(name, args) {
  const response = await client.callTool({ name, arguments: args }, { timeout: 120_000 });
  if (response.isError) throw new Error(`${name}: ${response.content[0]?.text}`);
  return JSON.parse(response.content[0].text);
}

function ref({ buildId, version }) {
  return { buildId, version };
}

function near(actual, expected, label) {
  assert.ok(Number.isFinite(actual) && Number.isFinite(expected)
    && Math.abs(actual - expected) <= 1e-6 * Math.max(1, Math.abs(expected)),
  `${label}: expected ${expected}, got ${actual}`);
}

async function readExport(result) {
  const xml = inflateSync(Buffer.from(result.importCode, 'base64url')).toString('utf8');
  assert.equal(await readFile(result.xmlPath, 'utf8'), xml);
  return xml;
}

function readBuild(xml) {
  const $ = load(xml, { xml: true });
  const build = $('PathOfBuilding2 > Build');
  assert.equal(build.length, 1);
  const spec = $('Tree > Spec').eq(Number($('Tree').attr('activeSpec')) - 1);
  const skills = $('Skills > SkillSet').filter((_, e) => $(e).attr('id') === $('Skills').attr('activeSkillSet'));
  const config = $('Config').clone();
  // PoB writes derived defaults as placeholders alongside the player's encounter inputs.
  config.find('Placeholder').remove();
  const section = (element) => $.xml(element).replace(/>\s+</g, '><');
  return {
    fixed: {
      level: Number(build.attr('level')), className: build.attr('className'),
      ascendancy: build.attr('ascendClassName'), mainGroup: Number(build.attr('mainSocketGroup')),
      treeVersion: spec.attr('treeVersion'), travelAttributes: spec.find('AttributeOverride').attr(),
      items: section($('Items')), encounter: section(config),
    },
    nodes: new Set(spec.attr('nodes').split(',').map(Number)),
    groups: skills.children('Skill').toArray().map(group => ({
      attributes: group.attribs,
      gems: $(group).children('Gem').toArray().map(gem => ({ ...gem.attribs })),
    })),
    stats: Object.fromEntries(build.children('PlayerStat').toArray().map(s => [s.attribs.stat, Number(s.attribs.value)])),
  };
}

function compareExport(before, after, changes) {
  assert.deepEqual(after.fixed, before.fixed, 'Level, class, main group, gear or encounter changed');
  const difference = (left, right) => [...left].filter(id => !right.has(id)).sort((a, b) => a - b);
  const ids = (nodes) => nodes.map(n => n.id).sort((a, b) => a - b);
  assert.deepEqual(difference(before.nodes, after.nodes), ids(changes.removedNodes), 'Refunded nodes');
  assert.deepEqual(difference(after.nodes, before.nodes), ids(changes.addedNodes), 'Allocated nodes');
  assert.equal(before.nodes.size, after.nodes.size, 'Spent passive points changed');
  assert.equal(after.groups.length, before.groups.length);
  const swaps = [];
  for (const [g, oldGroup] of before.groups.entries()) {
    const newGroup = after.groups[g];
    assert.deepEqual(newGroup.attributes, oldGroup.attributes);
    assert.equal(newGroup.gems.length, oldGroup.gems.length);
    for (const [i, gem] of oldGroup.gems.entries()) {
      const next = newGroup.gems[i];
      if (gem.variantId === next.variantId) {
        assert.deepEqual(next, gem);
      } else {
        assert.equal(g + 1, before.fixed.mainGroup);
        assert.ok(i > 0, 'Expected a support gem change');
        swaps.push({ group: g + 1, socket: i + 1, from: gem.nameSpec, to: next.nameSpec });
        for (const key of ['level', 'quality', 'enabled', 'count']) assert.equal(next[key], gem[key], key);
      }
    }
  }
  assert.deepEqual(swaps, changes.gems.map(({ group, socket, from, to }) => ({ group, socket, from, to })));
}

function checkPreview(result, source) {
  assert.deepEqual(ref(result), ref(source));
  assert.doesNotMatch(JSON.stringify(result), /"(?:xml|xmlPath|importCode|paths|filePath)"\s*:|<PathOfBuilding2[\s>]/i);
  near(result.baseline.dps, source.summary.metrics.dps, 'DPS of the actual source');
  const { search, constraints } = result;
  assert.equal(search.bounded, true);
  assert.ok(constraints);
  if (constraints.allowSupportSwap && constraints.maxPassiveRefunds > 0) {
    for (const key of ['supportCandidates', 'passiveCandidates', 'combinationCandidates']) assert.ok(search[key] > 0, key);
  }
  console.log(`Copilot: ${result.scenario}`);
  console.log(`  Tested ${search.supportCandidates} support swaps, ${search.passiveCandidates} passive reroutes and ${search.combinationCandidates} combinations.`);
  if (result.status === 'no_upgrade') {
    assert.equal(result.proposalId, undefined);
    assert.deepEqual(result.changes, { removedNodes: [], addedNodes: [], gems: [] });
    console.log(`Copilot: No qualifying upgrade from ${result.baseline.dps.toFixed(1)} hit DPS in this search.`);
    return;
  }
  assert.equal(result.status, 'awaiting_approval');
  assert.ok(result.proposalId);
  assert.ok(result.candidate.dps > result.baseline.dps, 'Upgrade must beat the measured source');
  const gain = (result.candidate.dps / result.baseline.dps - 1) * 100;
  assert.ok(gain + 1e-8 >= (constraints.minDpsGainPercent ?? 0));
  assert.ok(result.changes.removedNodes.length <= constraints.maxPassiveRefunds);
  for (const [key, value] of Object.entries(result.candidate)) {
    if (typeof value === 'number') near(result.delta[key], value - result.baseline[key], key);
  }
  assert.ok(Array.isArray(result.tradeoffs));
  for (const { metric, before, after, delta } of result.tradeoffs) {
    near(before, result.baseline[metric], metric);
    near(after, result.candidate[metric], metric);
    near(delta, result.delta[metric], metric);
  }
  if (result.delta.radiusMetres < 0) assert.ok(result.tradeoffs.some(t => t.metric === 'radiusMetres'));
  if (constraints.preserveDefense) {
    for (const key of ['life', 'armour', 'physicalMaxHit', 'blockChance',
      'fireResistance', 'coldResistance', 'lightningResistance', 'chaosResistance', 'evasion', 'energyShield', 'lifeRegen']) {
      assert.ok(result.candidate[key] >= result.baseline[key] - 1e-6, key);
    }
  }
  console.log(`Copilot: ${result.baseline.dps.toFixed(1)} → ${result.candidate.dps.toFixed(1)} hit DPS (+${gain.toFixed(2)}%).`);
  const measures = [
    ['Average hit', 'averageHit'], ['Slam radius (m)', 'radiusMetres'], ['Attacks/s', 'attacksPerSecond'],
    ['Physical max hit', 'physicalMaxHit'], ['Block (%)', 'blockChance'],
    ['Mana per use', 'manaCost'], ['Additional mana/s needed', 'manaShortfallPerSecond'],
    ['Life per use', 'lifeCost'],
  ];
  for (const [label, key] of measures) {
    console.log(`  ${label}: ${Number(result.baseline[key].toFixed(2))} → ${Number(result.candidate[key].toFixed(2))}`);
  }
  for (const [label, nodes] of [['Refund', result.changes.removedNodes], ['Allocate', result.changes.addedNodes]]) {
    for (const node of nodes) console.log(`  ${label} ${node.name} (#${node.id}). ${node.stats.join('. ')}.`);
  }
  for (const gem of result.changes.gems) console.log(`  Socket ${gem.socket}: ${gem.from} → ${gem.to}.`);
}

async function generate(weapon) {
  console.log(`\nPlayer: Make me a level 70 Leap Slam starter with ${weapon === 'shield' ? 'a mace and shield' : 'a two-handed mace'}.`);
  const draft = await call('draft_build', { weapon });
  assert.equal(draft.status, 'awaiting_approval');
  console.log('Copilot:', draft.brief);
  await assert.rejects(call('generate_build', ref(draft)), /approval/i);
  console.log('Player: Generate that build.');
  await call('approve_build', ref(draft));
  return call('generate_build', ref(draft));
}

async function optimize(source, testExpiredProposal = false) {
  const original = ref(source);
  const sourceXML = await readExport(source);
  console.log('Player: Can you improve my Leap Slam damage while keeping my defenses? Show me what would change.');
  let proposal = await call('optimize_build', original);
  checkPreview(proposal, source);
  if (testExpiredProposal) {
    console.log('Player: Can I gain at least 10% with just a support swap and keep my current radius?');
    const constraints = { maxPassiveRefunds: 0, minDpsGainPercent: 10, minRadiusMetres: proposal.baseline.radiusMetres };
    const supportOnly = await call('optimize_build', { ...original, constraints });
    checkPreview(supportOnly, source);
    assert.equal(supportOnly.status, 'no_upgrade');
    assert.ok(supportOnly.search.supportCandidates > 0);
    assert.equal(supportOnly.search.passiveCandidates, 0);
    assert.equal(supportOnly.search.combinationCandidates, 0);
    if (proposal.proposalId) {
      await assert.rejects(call('apply_optimization', { ...original, proposalId: proposal.proposalId }), /proposal|stale|expired/i);
      console.log('Player: I can move one passive. Keep my radius and my gems. Even a small gain is fine.');
      const limited = { ...original, constraints: {
        minRadiusMetres: source.summary.metrics.radiusMetres, maxPassiveRefunds: 1, allowSupportSwap: false,
      } };
      const [first, repeated] = await Promise.all([call('optimize_build', limited), call('optimize_build', limited)]);
      assert.deepEqual(first, repeated, 'Concurrent previews must identify the same proposal');
      proposal = first;
      checkPreview(proposal, source);
      assert.equal(proposal.status, 'awaiting_approval');
      assert.ok(proposal.candidate.radiusMetres >= source.summary.metrics.radiusMetres);
      assert.equal(proposal.changes.gems.length, 0);
    }
  }
  if (proposal.status === 'no_upgrade') return false;
  await assert.rejects(call('generate_build', { ...original, version: source.version + 1 }), /version|approval/i);
  const wrongApproval = { ...original, proposalId: randomUUID() };
  await assert.rejects(call('apply_optimization', wrongApproval), /proposal|approval/i);
  console.log('Copilot: Apply these changes?');
  console.log('Player: Yes, apply this proposal.');
  const approval = { ...original, proposalId: proposal.proposalId };
  const [revision, retried] = await Promise.all([call('apply_optimization', approval), call('apply_optimization', approval)]);
  assert.deepEqual(revision, retried, 'Concurrent approval retries must export just one version');
  assert.equal(revision.basedOnVersion, source.version);
  assert.equal(revision.buildId, source.buildId);
  assert.ok(revision.version > source.version);
  assert.notEqual(revision.xmlPath, source.xmlPath);
  const after = readBuild(await readExport(revision));
  compareExport(readBuild(sourceXML), after, proposal.changes);
  const { metrics, verification } = revision.summary;
  for (const key of ['reimported', 'passives', 'gems', 'equipment', 'metrics',
    'sameEquipment', 'sameEncounter', 'samePointBudget']) assert.equal(verification[key], true, key);
  assert.equal(revision.summary.checks.ok, true);
  for (const [key, value] of Object.entries(proposal.candidate)) {
    if (typeof value === 'number') near(metrics[key], value, key);
  }
  for (const [xmlStat, metric] of Object.entries({
    TotalDPS: 'dps', AverageDamage: 'averageHit', AreaOfEffectRadiusMetres: 'radiusMetres', Speed: 'attacksPerSecond',
    Armour: 'armour', Life: 'life', PhysicalMaximumHitTaken: 'physicalMaxHit', ManaCost: 'manaCost', LifeCost: 'lifeCost',
  })) near(after.stats[xmlStat], metrics[metric], `PoB export ${xmlStat}`);
  assert.deepEqual(await call('generate_build', ref(revision)), revision);
  assert.deepEqual(await call('apply_optimization', approval), revision);
  await assert.rejects(call('apply_optimization', wrongApproval), /proposal|version|stale/i);
  assert.deepEqual(await call('generate_build', original), source);
  assert.equal(await readFile(source.xmlPath, 'utf8'), sourceXML);
  console.log(`Copilot: Verified version ${revision.version} in PoB. Importable XML: ${revision.xmlPath}`);
  return true;
}

function customizedSource(xml) {
  const $ = load(xml, { xml: true });
  const weaponId = $('ItemSet Slot[name="Weapon 1"]').attr('itemId');
  const weapon = $(`Items > Item[id="${weaponId}"]`);
  const raw = weapon.contents().toArray().find(node => node.type === 'text' && node.data.includes('Rarity: RARE'));
  assert.match(raw.data, /^Quality: 10$/m);
  raw.data = raw.data.replace(/^Quality: 10$/m, 'Quality: 20');
  const config = $('Config > ConfigSet');
  config.children('Input[name="enemyLevel"]').remove();
  config.children('Input[name="enemyIsBoss"]').after('<Input name="enemyLevel" number="78"/>');
  return $.xml();
}

try {
  await client.connect(new StdioClientTransport({ command: process.execPath, args: [server] }));
  const { tools } = await client.listTools();
  for (const name of ['optimize_build', 'apply_optimization', 'import_build']) {
    assert.ok(tools.some(tool => tool.name === name), `Missing MCP tool at startup: ${name}`);
  }
  const shield = await generate('shield');
  const shieldImproved = await optimize(shield, true);
  const twoHanded = await generate('two-handed');
  const twoHandedImproved = await optimize(twoHanded);
  assert.ok(shieldImproved || twoHandedImproved, 'Expected the search to find a real upgrade for a stock starter');

  console.log('\nPlayer: Import my own build. My mace has 20% quality and I am fighting a level 78 enemy.');
  const xml = customizedSource(await readExport(shield));
  const importCode = deflateSync(xml).toString('base64url');
  const imported = await call('import_build', { importCode });
  assert.equal(imported.status, 'generated');
  assert.notEqual(imported.buildId, shield.buildId);
  assert.equal(imported.brief.level, shield.brief.level);
  assert.equal(imported.brief.weapon, shield.brief.weapon);
  assert.deepEqual(readBuild(await readExport(imported)).fixed, readBuild(xml).fixed);
  assert.notEqual(imported.summary.metrics.dps, shield.summary.metrics.dps, 'Customized source must be recalculated');
  await optimize(imported);
} finally {
  await client.close();
}
