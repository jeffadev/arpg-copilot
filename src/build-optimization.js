import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { isDeepStrictEqual } from 'node:util';
import { inflateSync } from 'node:zlib';
import * as z from 'zod/v4';
import { runPoB } from './build-engine.js';

const floor = z.number().nonnegative().optional();
export const optimizationConstraints = z.strictObject({
  preserveDefense: z.boolean().default(true).describe('Keep the source defensive floors. Set false only when the player accepts defensive losses.'),
  maxPassiveRefunds: z.number().int().min(0).max(4).default(4).describe('Maximum regular passives to refund. Set zero to lock the tree.'),
  allowSupportSwap: z.boolean().default(true).describe('Permit one ordinary replacement in an occupied Leap Slam support socket.'),
  minPhysicalMaxHit: floor.describe('Minimum physical hit the character can take.'),
  minBlockChance: z.number().min(0).max(100).optional().describe('Minimum block chance in percentage points.'),
  minLife: floor.describe('Minimum maximum life.'),
  minArmour: floor.describe('Minimum armour.'),
  minRadiusMetres: floor.describe('Minimum Leap Slam radius in metres.'),
  minAverageHit: floor.describe('Minimum average damage per Leap Slam hit.'),
  maxManaShortfallPerSecond: floor.describe('Maximum additional mana needed per second while continuously attacking.'),
  minDpsGainPercent: floor.describe('Minimum improvement in hit DPS, as a percentage of the source.'),
});

// Use the version held by the session even if the player edits the local XML copy.
async function runWithXml(xml, args) {
  const directory = await mkdtemp(join(tmpdir(), 'arpg-optimize-'));
  try {
    const path = join(directory, 'build.xml');
    await writeFile(path, xml, { mode: 0o600 });
    return await runPoB('optimize.lua', [path, ...args]);
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
}

export async function findOptimization(importCode, constraints) {
  const source = inflateSync(Buffer.from(importCode, 'base64url'));
  const result = await runWithXml(source, [JSON.stringify(constraints)]);
  if (result.status === 'no_upgrade') return result;
  const verified = result.verification;
  if (result.status !== 'improved' || !result.xml || !verified?.reimported ||
      !verified.sameEquipment || !verified.sameEncounter || !verified.samePointBudget ||
      !(result.candidate?.dps > result.baseline?.dps) || !result.nextBuild) {
    throw new Error('PoB returned an incomplete optimization proposal.');
  }
  return result;
}

export function describeOptimization(result, constraints, scenario) {
  const { baseline, candidate, changes, search } = result;
  const delta = candidate && Object.fromEntries(Object.keys(candidate)
    .filter(key => Number.isFinite(candidate[key]) && Number.isFinite(baseline[key]))
    .map(key => [key, Number((candidate[key] - baseline[key]).toPrecision(12))]));
  return {
    constraints, scenario, baseline, candidate, delta, changes, search, tradeoffs: result.tradeoffs,
    gainPercent: candidate && 100 * (candidate.dps / baseline.dps - 1),
    reason: result.reason,
  };
}

export async function verifyOptimization(result) {
  const readback = await runWithXml(result.xml, ['{}', 'verify']);
  for (const [key, value] of Object.entries(result.candidate)) {
    const actual = readback.metrics?.[key];
    if (!Number.isFinite(actual) || Math.abs(actual - value) > Math.max(0.00001, Math.abs(value) * 1e-8)) {
      throw new Error(`Re-import changed the proposed ${key}. The revision could not be applied.`);
    }
  }
  const countsMatch = ['regularPoints', 'ascendancyPoints', 'skillGroups']
    .every(key => readback.verification?.[key] === result.verification[key]);
  if (!countsMatch || !isDeepStrictEqual(result.nextBuild, readback.nextBuild) || !readback.checks?.ok) {
    throw new Error('Re-import could not confirm the proposed passives, gem setup and requirements.');
  }
  return readback;
}

export function optimizedSummary(source, result, readback) {
  const { allocatedNodeIds, ascendancyNodeIds, notables, skills } = readback.nextBuild;
  const currentMetrics = { ...readback.metrics, averageDamage: readback.metrics.averageHit };
  const beforeMetrics = { ...result.baseline, averageDamage: result.baseline.averageHit };
  const loadout = {
    equipment: source.loadout?.equipment, assumptions: source.loadout?.assumptions,
    rationale: source.loadout?.rationale,
    skills: skills.map(skill => ({ ...skill, supports: skill.supports.map(gem => gem.name) })),
  };
  return {
    ...source, metrics: currentMetrics, loadout,
    passives: { ...source.passives, allocatedNodeIds, ascendancyNodeIds, notables },
    comparison: {
      scenario: source.comparison.scenario, criterion: 'dps', selected: 'Optimized build',
      options: [{ label: 'Source build', metrics: beforeMetrics }, { label: 'Optimized build', metrics: currentMetrics }],
    },
    checks: readback.checks,
    verification: { ...result.verification, reimported: true, passives: true, gems: true, equipment: true, metrics: true },
  };
}
