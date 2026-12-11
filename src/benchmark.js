import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { encodeBuild, runPoB } from './build-engine.js';
import { hasVerifiedSource, publishedPath, readReference } from './benchmark-source.js';

const pathFromHere = (path) => fileURLToPath(new URL(path, import.meta.url));
const cache = pathFromHere('../.cache/benchmarks');

export async function comparePublishedStarter() {
  const reference = await readReference();
  if (!await hasVerifiedSource(publishedPath, reference.sourceSha256)) {
    throw new Error('The pinned published XML is missing or has changed. Run bun run setup:benchmark in the project.');
  }
  const result = await runPoB('benchmark.lua', [publishedPath, JSON.stringify(reference)], {
    checkout: pathFromHere('../.cache/pob-0.6.0'), revision: reference.pobRevision, setup: 'setup:benchmark',
  });
  const { baselineXML, candidateXML, ...measurements } = result;
  await mkdir(cache, { recursive: true });
  const output = await mkdtemp(join(cache, 'early-maps-'));
  const paths = {
    published: publishedPath, baseline: join(output, 'baseline.xml'),
    challenger: join(output, 'challenger.xml'), report: join(output, 'comparison.json'),
  };
  const report = { reference, ...measurements };
  try {
    await writeFile(paths.baseline, baselineXML);
    await writeFile(paths.challenger, candidateXML);
    await writeFile(paths.report, JSON.stringify(report, null, 2) + '\n');
  } catch (error) {
    await rm(output, { recursive: true, force: true });
    throw error;
  }
  return { ...report, paths, importCode: encodeBuild(candidateXML) };
}
