import { createHash } from 'node:crypto';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { inflateSync } from 'node:zlib';
import { SaxesParser } from 'saxes';
import { encodeBuild, runPoB } from './build-engine.js';
import { pobRevision } from './pob-source.js';

export const maxBuildXmlBytes = 512 * 1024;
export const maxBuildCodeChars = 512 * 1024;

function readPaste({ importCode, xml }) {
  if ((xml === undefined) === (importCode === undefined)) {
    throw new Error('Paste exactly one PoB2 export: XML or a Build Sharing code.');
  }
  if (xml !== undefined) {
    if (typeof xml !== 'string' || !xml.trimStart().startsWith('<')) {
      throw new Error('Paste exported PoB2 XML. File paths and URLs are unsupported.');
    }
    if (Buffer.byteLength(xml) > maxBuildXmlBytes) throw new Error('PoB XML exceeds the 512 KiB limit.');
    return xml;
  }
  if (typeof importCode !== 'string' || importCode.length > maxBuildCodeChars) {
    throw new Error('Paste a PoB2 Build Sharing code of at most 512 KiB.');
  }
  const code = importCode.trim().replace(/[\t\n\r ]+/g, '');
  if (!/^[A-Za-z\d_+-][A-Za-z\d_+/-]*={0,2}$/.test(code)) {
    throw new Error('Paste a PoB2 Build Sharing code. File paths and URLs are unsupported.');
  }
  const normalized = code.replaceAll('-', '+').replaceAll('_', '/');
  const bytes = Buffer.from(normalized, 'base64');
  const encoded = bytes.toString('base64');
  if (normalized !== encoded && normalized !== encoded.replace(/=+$/, '')) {
    throw new Error('Invalid base64 in the PoB Build Sharing code.');
  }
  try {
    const { buffer, engine } = inflateSync(bytes, { maxOutputLength: maxBuildXmlBytes, info: true });
    if (engine.bytesWritten !== bytes.length) throw new Error('Trailing data');
    return new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(buffer);
  } catch (error) {
    if (error.code === 'ERR_BUFFER_TOO_LARGE') throw new Error('Expanded PoB XML exceeds the 512 KiB limit.');
    throw new Error('Invalid PoB2 share code. Expected zlib-compressed UTF-8 XML.');
  }
}

// Accept the pinned build format, never a desktop Settings/BuildList/import-link document.
// Canonical encoding also ensures the strict parser and PoB's Lua pattern parser see
// exactly the same tags/attributes (including quotes, literal ">" and numeric entities).
const children = {
  PathOfBuilding2: 'Build Calcs Config Import Items Notes Party Skills Tree TreeView',
  Build: 'PlayerStat MinionStat FullDPSSkill Buffs TimelessData Spectre BeastCompanion',
  Calcs: 'Input Section', Config: 'ConfigSet', ConfigSet: 'Input Placeholder CustomModifierBlock',
  Items: 'Item ItemSet TradeSearchWeights', Item: 'ModRange', ItemSet: 'Slot RuneSlot SocketIdURL',
  TradeSearchWeights: 'Stat', Skills: 'SkillSet', SkillSet: 'Skill', Skill: 'Gem',
  Gem: 'StatSetIndex StatSetCalcsIndex MinionSkillIndexLookup MinionSkillIndexLookupCalcs',
  MinionSkillIndexLookup: 'MinionSkillIndexMap', MinionSkillIndexLookupCalcs: 'MinionSkillIndexMap',
  Tree: 'Spec', Spec: 'URL Sockets Overrides WeaponSet1 WeaponSet2 Notes',
  Sockets: 'Socket', Overrides: 'AttributeOverride', Notes: 'Note',
};
const textTags = new Set(['Item', 'Notes', 'Note', 'CustomModifierBlock', 'URL']);
const limits = { Spec: 8, SkillSet: 16, ItemSet: 16, ConfigSet: 16, Item: 256, Gem: 768 };
const escapeXml = (s) => s.replace(/[&<>"']/g, c => ({
  '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&apos;',
})[c]);

function requireRange(raw, min, max, what) {
  if (!/^\d+$/.test(raw ?? '') || Number(raw) < min || Number(raw) > max) {
    throw new Error(`Expected ${what} from ${min} through ${max}.`);
  }
  return Number(raw);
}

function checkTag({ name, attributes: a }, parent) {
  if (parent === null) {
    if (name !== 'PathOfBuilding2') throw new Error('Expected a PathOfBuilding2 build export.');
  } else if (!(Object.hasOwn(children, parent) && children[parent].split(' ').includes(name))) {
    throw new Error(parent === 'Party' ? 'Imported party buffs are unsupported. Export a solo build.' :
      `Unsupported PoB element ${name} in ${parent}.`);
  }
  for (const [key, value] of Object.entries(a)) {
    if (!/^[A-Za-z][A-Za-z0-9]*$/.test(key) || key === 'xmlns') throw new Error('PoB XML namespaces and extended attribute names are unsupported.');
    if (value && /(?:url|link|file|path|script)$/i.test(key)) throw new Error(`External references are unsupported (${key}).`);
    if (['gamePatch', 'gameVersion'].includes(key) && !/^0\.5(?:\.\d+[a-z]?)?$/.test(value)) throw new Error('Only PoE2 0.5.x builds are supported.');
  }
  if (name === 'Build') {
    if (a.targetVersion !== '0_1') throw new Error('Unsupported PoB2 targetVersion. Export a 0.5.x PoB2 build.');
    requireRange(a.level, 65, 85, 'a character level');
    if ((a.className && a.className !== 'Warrior') || (a.ascendClassName && a.ascendClassName !== 'Titan')) {
      throw new Error('Import currently supports Warrior with the Titan ascendancy.');
    }
  }
  if (name === 'Spec') {
    if (a.treeVersion !== '0_5') throw new Error('Every passive spec must use the PoE2 0.5 tree (treeVersion="0_5").');
    if (!/^\d{1,6}(,\d{1,6}){0,299}$/.test(a.nodes ?? '')) throw new Error('Each passive spec needs an explicit 0.5 node allocation.');
  }
  if (name === 'WeaponSet1' || name === 'WeaponSet2' || name === 'AttributeOverride') {
    const lists = name === 'AttributeOverride' ? [a.strNodes, a.dexNodes, a.intNodes] : [a.nodes];
    if (!lists.every(list => list === '' || /^\d{1,6}(,\d{1,6}){0,299}$/.test(list ?? ''))) {
      throw new Error(`Invalid saved passive-node list in ${name}.`);
    }
  }
  if (name === 'Skill') requireRange(a.groupCount ?? '1', 1, 100, 'a saved group count');
  if (name === 'Gem') {
    requireRange(a.level, 1, 100, 'a saved gem level');
    requireRange(a.quality ?? '0', 0, a.corrupted === 'true' ? 23 : 20, 'a saved gem quality');
    requireRange(a.count ?? '1', 1, 100, 'a saved gem count');
  }
  if (name === 'Input' || name === 'Placeholder') {
    if (!/^[A-Za-z][\w:]*$/.test(a.name ?? '')) throw new Error('Invalid PoB configuration input name.');
    if (['number', 'boolean', 'string'].filter(key => Object.hasOwn(a, key)).length !== 1 ||
        (a.boolean !== undefined && !['true', 'false'].includes(a.boolean))) {
      throw new Error(`Expected one typed configuration value for ${a.name}.`);
    }
    if (a.name === 'customMods' && a.string?.trim()) throw new Error('Nonempty custom modifier blocks are unsupported.');
    if (a.number !== undefined && (!/^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:e[+-]?\d+)?$/i.test(a.number) ||
        !Number.isFinite(Number(a.number)) || Math.abs(Number(a.number)) > 1e8)) {
      throw new Error(`Invalid numeric configuration value for ${a.name}.`);
    }
  }
}

function validatedXml(input) {
  const parser = new SaxesParser();
  const stack = [], output = [], sections = new Set();
  let elements = 0;
  const counts = new Map();
  parser.on('doctype', () => { throw new Error('DTDs and external entities are unsupported in PoB XML.'); });
  parser.on('processinginstruction', () => { throw new Error('XML processing instructions are unsupported.'); });
  parser.on('xmldecl', decl => {
    if (decl.version !== '1.0' || (decl.encoding && !/^utf-?8$/i.test(decl.encoding))) {
      throw new Error('PoB import requires UTF-8 XML 1.0.');
    }
    output.push('<?xml version="1.0" encoding="UTF-8"?>');
  });
  parser.on('opentag', tag => {
    if (++elements > 8000 || stack.length > 12) throw new Error('PoB XML contains too many elements or nesting levels.');
    checkTag(tag, stack.at(-1) ?? null);
    if (Object.hasOwn(limits, tag.name)) {
      const count = 1 + (counts.get(tag.name) ?? 0);
      if (count > limits[tag.name]) throw new Error(`PoB import supports at most ${limits[tag.name]} ${tag.name} entries.`);
      counts.set(tag.name, count);
    }
    if (stack.length === 1) {
      if (sections.has(tag.name)) throw new Error(`Ambiguous duplicate ${tag.name} section.`);
      sections.add(tag.name);
    }
    stack.push(tag.name);
    output.push('<', tag.name);
    for (const [key, value] of Object.entries(tag.attributes)) output.push(' ', key, '="', escapeXml(value), '"');
    output.push(tag.isSelfClosing ? '/>' : '>');
  });
  function appendText(value) {
    const parent = stack.at(-1);
    if (value.trim()) {
      if (!textTags.has(parent)) throw new Error(`Unexpected text in ${parent || 'PoB XML'}.`);
      if (parent === 'CustomModifierBlock') throw new Error('Nonempty custom modifier blocks are unsupported.');
      if (parent === 'URL' && !/^https?:\/\/(?:www\.)?pathofexile\.com\/passive-skill-tree\/[A-Za-z0-9_+=/-]+$/.test(value.trim())) {
        throw new Error('External tree references are unsupported. Export an embedded PoB passive tree.');
      }
      if (parent === 'Item' && (value.length > 24 * 1024 || value.split('\n').some(line => line.length > 1024))) {
        throw new Error('An imported item exceeds the supported text size.');
      }
    }
    output.push(escapeXml(value));
  }
  parser.on('text', appendText);
  parser.on('cdata', appendText);
  parser.on('closetag', tag => {
    stack.pop();
    if (!tag.isSelfClosing) output.push('</', tag.name, '>');
  });
  parser.write(input).close();
  for (const name of ['Build', 'Tree', 'Items', 'Skills']) {
    if (!sections.has(name)) throw new Error(`PoB build is missing its ${name} section.`);
  }
  const xml = output.join('');
  if (Buffer.byteLength(xml) > maxBuildXmlBytes) throw new Error('Normalized PoB XML exceeds the 512 KiB limit.');
  return xml;
}

export async function importPlayerBuild(args = {}) {
  const pasted = readPaste(args);
  const xml = validatedXml(pasted);
  // Keep player data out of argv and the process list. Only this private path is
  // accepted by the worker, and runPoB verifies the checkout before launching it.
  const directory = await mkdtemp(join(tmpdir(), 'pob2-import-'));
  const path = join(directory, 'player.xml');
  try {
    await writeFile(path, xml, { mode: 0o600 });
    const { summary, choices } = await runPoB('import.lua', [path]);
    return {
      xml, importCode: encodeBuild(xml), choices,
      summary: { ...summary, source: 'imported', gamePatch: '0.5.5', pobRevision,
        provenance: { format: args.xml === undefined ? 'shareCode' : 'xml',
          sourceXmlSha256: createHash('sha256').update(pasted).digest('hex'), compatibility: 'PoE2 0.5.x tree' } },
    };
  } catch (error) {
    const prefix = 'PoB generation failed: ';
    if (!error.message.startsWith(prefix)) throw error;
    const reason = error.message.slice(prefix.length).replace(/^.*?\.lua:\d+: /, '');
    throw new Error(`PoB could not import this build: ${reason}`, { cause: error });
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
}
