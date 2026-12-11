import { comparePublishedStarter } from '../src/benchmark.js';

const result = await comparePublishedStarter();
const amount = (x) => x.toFixed(1);
console.log(result.reference.title);
for (const [name, pair] of [['Opening Leap Slam', result], ['Follow-up Leap Slam', result.followUp],
  ['Opening Leap Slam against 75% fire resistance', result.fireResistantOpener]]) {
  console.log(`${name} hit DPS: ${amount(pair.baseline.dps)} → ${amount(pair.candidate.dps)}`);
}
console.log('Original saved encounter hit DPS:', amount(result.originalEncounter.baselineDps), '→', amount(result.originalEncounter.candidateDps));
console.log('Full comparison:', result.paths.report);
console.log('Importable build:', result.paths.challenger);
if (!result.improved) throw new Error('The challenger must beat the reference in every measured scenario.');
