import { randomUUID } from 'node:crypto';
import { mkdir, rename, rm, writeFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import * as z from 'zod/v4';
import { encodeBuild } from './build-engine.js';
import { describeOptimization, findOptimization, optimizationConstraints, optimizedSummary, verifyOptimization } from './build-optimization.js';

export const buildInstructions = [
  'For build planning, draft the player’s idea first. This milestone supports a Warrior/Titan Leap Slam starter on patch 0.5.5 at levels 65–85 with attainable rare gear. Ask before adapting an idea outside that scope.',
  'Use choices the player already gave. Default to level 70 and a balanced, tanky starter. Ask one question at a time and only about a choice that changes the build. If the player delegates the weapon choice for a tanky starter, choose shield.',
  'Once the weapon is settled, show the short brief with skill, class, level, weapon, gear, priority and patch. Ask whether to generate it and end the turn. Only call approve_build after the player explicitly agrees to that displayed version in a later message, then call generate_build.',
  'Use the PoB summary to explain the tree, compare the supports, report any mana shortfall alongside hit DPS, and report what survived re-import. Link the exported XML for local players. The import code works in Build Sharing under Import/Export Build in Path of Building 2.',
  'For a request like “more defense” on a generated starter, draft a revision with priority defense, confirm its brief, then report the measured gains and trade-offs against its source version.',
  'For a player with an existing PoB build, use import_build with their pasted XML or Build Sharing code. For a generated or imported build, use optimize_build when the player asks to find more damage on their existing equipment. Apply their constraints to the search. For “without making me squishier” use preserveDefense true.',
  'For “keep my radius” set minRadiusMetres to the measured source radius. For “no more mana pressure” set maxManaShortfallPerSecond to its current shortfall. Present the exact refunds, allocations, support swaps, hit DPS, average hit, radius, defenses and resource tradeoffs. For no_upgrade explain what the bounded search tried. For a proposal, ask whether the player wants those edits and end the turn. Only after their explicit go-ahead use apply_optimization with the displayed source version and proposalId. A new proposal requires a new go-ahead.',
].join(' ');

const reference = {
  buildId: z.uuid().describe('Build ID returned by draft_build or import_build in this session.'),
  version: z.number().int().positive().describe('Exact brief version returned by the server.'),
};
const choices = {
  level: z.number().int().min(65).max(85).optional().describe('Target level. Defaults to 70 for a new build.'),
  weapon: z.enum(['shield', 'two-handed']).optional().describe('One-handed mace and shield, or a two-handed mace. Omit if undecided.'),
  priority: z.enum(['balanced', 'damage', 'defense']).optional().describe('Balanced is the default tanky starter. Use defense for a more defensive revision.'),
};
const weaponQuestion = 'Would you prefer a one-handed mace and shield for block, or a two-handed mace for heavier hits?';
const metrics = ['dps', 'life', 'armour', 'physicalMaxHit', 'blockChance'];

function describeDraft(draft) {
  const imported = draft.origin === 'imported';
  return {
    buildId: draft.buildId,
    version: draft.version,
    status: draft.status,
    basedOnVersion: draft.base?.version,
    brief: {
      mainSkill: 'Leap Slam', class: 'Warrior', ascendancy: 'Titan', patch: '0.5.5',
      gear: imported ? 'Player’s imported equipment' : 'Attainable rares', ...draft.choices,
      ...(imported ? { source: 'imported', priority: undefined } : {}),
    },
    question: draft.status === 'needs_weapon' ? weaponQuestion : undefined,
  };
}

function appendDraft(history, buildId, selections, base) {
  const draft = {
    buildId, version: history.length + 1, choices: selections, base,
    status: selections.weapon ? 'awaiting_approval' : 'needs_weapon',
  };
  history.push(draft);
  return describeDraft(draft);
}

function hasChanges(draft, edits) {
  return Object.entries(edits).some(([key, value]) => draft.choices[key] !== value);
}

async function saveXML(draft, xml) {
  const directory = fileURLToPath(new URL(`../.cache/builds/${draft.buildId}/`, import.meta.url));
  const path = join(directory, `leap-slam-v${draft.version}.xml`);
  const temp = path + '.tmp';
  try {
    await mkdir(directory, { recursive: true });
    await writeFile(temp, xml, { mode: 0o600 });
    await rename(temp, path);
    return { xmlPath: path };
  } catch (error) {
    await rm(temp, { force: true }).catch(() => {});
    return { exportNote: `Local XML could not be saved (${error.code}). The PoB import code is available.` };
  }
}

async function calculate(draft) {
  const { generateBuild } = await import('./build-engine.js');
  const { importCode, xml, summary } = await generateBuild(draft.choices);
  if (typeof importCode !== 'string' || !importCode.trim()) throw new Error('PoB returned an empty import code.');
  const changes = {};
  for (const name of metrics) {
    const after = summary?.metrics?.[name];
    if (!Number.isFinite(after)) throw new Error(`PoB returned no numeric ${name} metric.`);
    if (draft.base) {
      const before = draft.base.result.summary.metrics[name];
      changes[name] = { before, after, delta: Number((after - before).toPrecision(12)) };
    }
  }
  let refunds;
  if (draft.base) {
    const prior = draft.base.result.summary.passives;
    const retained = new Set(summary.passives.allocatedNodeIds);
    const removed = prior.allocatedNodeIds.filter(id => !retained.has(id));
    const ascendancy = new Set(prior.ascendancyNodeIds);
    const titan = removed.filter(id => ascendancy.has(id)).length;
    refunds = { regular: removed.length - titan, ascendancy: titan };
  }
  return {
    summary, importCode, ...await saveXML(draft, xml), refunds, changes: draft.base ? changes : undefined,
    comparedScenarios: draft.base ? {
      before: draft.base.result.summary.comparison.scenario,
      after: summary.comparison.scenario,
    } : undefined,
  };
}

export function registerBuildTools(server) {
  const builds = new Map();

  function historyFor(buildId) {
    const history = builds.get(buildId);
    if (!history) throw new Error('Unknown build ID in this session. Start with draft_build.');
    return history;
  }

  function requireLatest(history, version) {
    const latest = history.at(-1);
    if (version !== latest.version) {
      throw new Error(`The current brief is version ${latest.version}. Read draft_build with just the buildId to see it.`);
    }
    return latest;
  }

  function tool(name, description, fields, action) {
    server.registerTool(name, { description, inputSchema: z.strictObject(fields) }, async (args) => {
      try {
        const result = await action(args);
        return { content: [{ type: 'text', text: JSON.stringify(result) }] };
      } catch (error) {
        return { isError: true, content: [{ type: 'text', text: error.message }] };
      }
    });
  }

  tool('draft_build',
    'Start a Warrior/Titan Leap Slam brief with the player’s known choices. Ask the returned weapon question if needed. Read the current brief with buildId alone. To edit it, include buildId, version and changed choices. Show the completed brief and wait for the player’s explicit go-ahead.',
    { buildId: reference.buildId.optional(), version: reference.version.optional(), ...choices },
    ({ buildId, version, ...edits }) => {
      if (!buildId) {
        if (version !== undefined) throw new Error('A version must be accompanied by its buildId.');
        const id = randomUUID();
        const history = [];
        builds.set(id, history);
        return appendDraft(history, id, { level: 70, weapon: null, priority: 'balanced', ...edits });
      }
      const history = historyFor(buildId);
      if (!Object.keys(edits).length && version === undefined) return describeDraft(history.at(-1));
      if (version === undefined) throw new Error('Include the displayed version to edit this brief.');
      const draft = requireLatest(history, version);
      if (!hasChanges(draft, edits)) return describeDraft(draft);
      if (draft.status === 'generated' || draft.status === 'generating') {
        throw new Error('A build in generation or already generated is locked. Use revise_build after generation.');
      }
      return appendDraft(history, buildId, { ...draft.choices, ...edits }, draft.base);
    });

  tool('approve_build',
    'Record the player’s explicit go-ahead for the exact brief version shown in the previous conversation turn. An edit requires a new go-ahead. Once approved, call generate_build with the same buildId and version.',
    reference, ({ buildId, version }) => {
      const draft = requireLatest(historyFor(buildId), version);
      if (draft.status === 'needs_weapon') throw new Error(weaponQuestion);
      if (draft.status === 'awaiting_approval') draft.status = 'approved';
      return describeDraft(draft);
    });

  tool('generate_build',
    'Generate an explicitly approved brief version or retrieve its existing build. Returns PoB importCode, calculated summary and, for a revision, before/after/delta metrics against basedOnVersion.',
    reference, async ({ buildId, version }) => {
      const history = historyFor(buildId);
      const draft = history[version - 1];
      if (draft?.status === 'generated') return draft.result;
      requireLatest(history, version);
      if (draft.pending) return draft.pending;
      if (draft.status !== 'approved') throw new Error('Present this brief and wait for player approval before generating.');
      draft.status = 'generating';
      // Concurrent requests for this version share one PoB run and one import code.
      draft.pending = calculate(draft).then((result) => {
        draft.status = 'generated';
        draft.result = { ...describeDraft(draft), ...result };
        return draft.result;
      });
      try {
        return await draft.pending;
      } catch (error) {
        draft.status = 'approved';
        throw error;
      } finally {
        delete draft.pending;
      }
    });

  tool('import_build',
    'Load a player’s existing PoB 2 Leap Slam character into this session from exactly one pasted Build Sharing code or XML document. Returns a source version for optimize_build.',
    { importCode: z.string().min(1).optional(), xml: z.string().min(1).optional() },
    async (input) => {
      const { importPlayerBuild } = await import('./build-import.js');
      const { xml, importCode, summary, choices } = await importPlayerBuild(input);
      const draft = { buildId: randomUUID(), version: 1, origin: 'imported', choices, status: 'generated' };
      draft.result = { ...describeDraft(draft), importCode, summary, ...await saveXML(draft, xml) };
      builds.set(draft.buildId, [draft]);
      return draft.result;
    });

  tool('optimize_build',
    'Preview higher Leap Slam hit DPS on the latest generated or imported version. Keeps gear, character level, and passive budget fixed. Tests support swaps, passive reroutes and combinations against the current encounter. Show the exact edits and tradeoffs, then wait for player approval. A changed request supersedes the previous proposal.',
    { ...reference, constraints: optimizationConstraints.prefault({}) },
    async ({ buildId, version, constraints }) => {
      const history = historyFor(buildId);
      const source = requireLatest(history, version);
      if (source.status !== 'generated') throw new Error('Generate or import the source build before optimizing it.');
      const previous = source.optimization;
      if (previous?.applying) throw new Error('This revision is being verified for export.');
      const key = JSON.stringify(constraints);
      if (previous?.key === key) return previous.pending ?? previous.preview;
      const proposal = { key };
      source.optimization = proposal;
      function checkCurrent() {
        if (source.optimization !== proposal || history.at(-1) !== source) {
          throw new Error('This preview was superseded by a newer request or build version.');
        }
      }
      // Supersede stale previews immediately and run one search at a time for this source.
      proposal.pending = (async () => {
        if (previous?.pending) await previous.pending.catch(() => {});
        checkCurrent();
        const result = await findOptimization(source.result.importCode, constraints);
        checkCurrent();
        const report = describeOptimization(result, constraints, source.result.summary.comparison.scenario);
        if (result.status === 'improved') {
          proposal.id = randomUUID();
          proposal.result = result;
        }
        proposal.preview = {
          buildId, version, status: proposal.id ? 'awaiting_approval' : 'no_upgrade',
          proposalId: proposal.id, ...report,
        };
        return proposal.preview;
      })();
      try {
        return await proposal.pending;
      } catch (error) {
        if (source.optimization === proposal) delete source.optimization;
        throw error;
      } finally {
        delete proposal.pending;
      }
    });

  tool('apply_optimization',
    'After the player explicitly accepts the displayed optimization, re-import and verify that exact proposal and export it as a new version. Pass the source version plus its proposalId. Repeating the same approval retrieves the same revision.',
    { ...reference, proposalId: z.uuid() },
    async ({ buildId, version, proposalId }) => {
      const history = historyFor(buildId);
      const existing = history[version];
      if (existing?.appliedProposalId === proposalId) return existing.result;
      const source = requireLatest(history, version);
      const proposal = source.optimization;
      if (!proposal?.result || proposal.id !== proposalId) {
        throw new Error('Approval needs the current displayed proposal ID for this exact source version.');
      }
      if (proposal.applying) return proposal.applying;
      proposal.applying = (async () => {
        const result = proposal.result;
        const readback = await verifyOptimization(result);
        const summary = optimizedSummary(source.result.summary, result, readback);
        const draft = {
          buildId, version: version + 1, base: source, origin: source.origin, choices: source.choices,
          status: 'generated', appliedProposalId: proposalId,
        };
        const changes = {};
        for (const [name, delta] of Object.entries(proposal.preview.delta)) {
          changes[name] = { before: result.baseline[name], after: result.candidate[name], delta };
        }
        draft.result = {
          ...describeDraft(draft), summary, importCode: encodeBuild(result.xml), changes,
          optimization: { proposalId, constraints: proposal.preview.constraints, changes: result.changes,
            search: result.search, tradeoffs: result.tradeoffs },
          refunds: { regular: result.changes.removedNodes.length, ascendancy: 0 },
          ...await saveXML(draft, result.xml),
        };
        history.push(draft);
        delete source.optimization;
        return draft.result;
      })();
      try {
        return await proposal.applying;
      } finally {
        delete proposal.applying;
      }
    });

  tool('revise_build',
    'Draft a revision of the latest generated build. Pass only changes, e.g. priority "defense" for “more defense”. The original import stays available. Show the revised brief and get explicit approval before generating the comparison.',
    { ...reference, ...choices }, ({ buildId, version, ...edits }) => {
      const history = historyFor(buildId);
      const draft = requireLatest(history, version);
      if (draft.status !== 'generated') throw new Error('A revision needs a generated build. Use draft_build to edit an open brief.');
      if (draft.optimization?.applying) throw new Error('This revision is being verified for export.');
      if (draft.origin === 'imported') throw new Error('Use optimize_build to edit the imported character on its existing gear and tree.');
      if (!hasChanges(draft, edits)) {
        throw new Error('The revision needs a different level, weapon or priority.');
      }
      delete draft.optimization;
      return appendDraft(history, buildId, { ...draft.choices, ...edits }, draft);
    });
}
