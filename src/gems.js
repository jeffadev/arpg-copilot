import { parse } from 'luaparse';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { pobCheckout, pobRevision } from './pob-source.js';

const repository = 'PathOfBuildingCommunity/PathOfBuilding-PoE2';
const file = 'src/Data/Gems.lua';
export const gemSource = `https://github.com/${repository}/blob/${pobRevision}/${file}`;

async function readCatalog() {
  // Reading the pinned blob also works if a developer is inspecting a different checkout.
  const local = await promisify(execFile)('git', ['-C', pobCheckout, 'show', `${pobRevision}:${file}`],
    { maxBuffer: 4 * 1024 * 1024 }).catch(() => null);
  if (local) return local.stdout;

  const url = `https://raw.githubusercontent.com/${repository}/${pobRevision}/${file}`;
  const response = await fetch(url, { signal: AbortSignal.timeout(10_000) });
  if (!response.ok) {
    throw new Error(`Could not download PoB gem data (HTTP ${response.status})`);
  }
  return response.text();
}

export async function loadGems() {
  const { body } = parse(await readCatalog(), { encodingMode: 'pseudo-latin1' });
  const catalog = body[0]?.arguments?.[0];
  if (catalog?.type !== 'TableConstructorExpression' || catalog.fields.length === 0) {
    throw new Error('Expected a non-empty PoB gem table');
  }

  return catalog.fields.map(({ value }) => {
    const fields = new Map(value.fields.map(({ key, value }) => [key.name, value.value]));
    return {
      id: fields.get('gameId'),
      name: fields.get('name'),
      type: fields.get('gemType'),
      tags: fields.get('tagString')?.split(', ').filter(Boolean) ?? [],
      tier: fields.get('Tier'),
      weaponRequirements: fields.get('weaponRequirements')?.split(', ') ?? [],
    };
  });
}

export function searchGems(gems, query, kind, limit) {
  const text = query.toLowerCase();
  const terms = text.split(/\s+/);
  return gems
    .filter((gem) => {
      if (kind && (gem.type === 'Support' ? 'support' : 'skill') !== kind) return false;
      const haystack = [gem.name, gem.type, ...gem.tags, ...gem.weaponRequirements]
        .join(' ').toLowerCase();
      return terms.every((term) => haystack.includes(term));
    })
    .sort((a, b) => {
      const aExact = a.name.toLowerCase() === text;
      const bExact = b.name.toLowerCase() === text;
      return Number(bExact) - Number(aExact) || a.name.localeCompare(b.name);
    })
    .slice(0, limit);
}
