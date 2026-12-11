import { execFile } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { deflateSync } from 'node:zlib';
import { pobCheckout, pobRevision } from './pob-source.js';

const run = promisify(execFile);
const pathFromHere = (path) => fileURLToPath(new URL(path, import.meta.url));
const modules = pathFromHere('./pob');
const nativeModules = `${pathFromHere('../.cache/lua')}/?.so`;

export async function runPoB(script, args, { checkout = pobCheckout, revision = pobRevision, setup = 'setup:pob' } = {}) {
  const head = await run('git', ['-C', checkout, 'rev-parse', 'HEAD']).catch(() => null);
  if (head?.stdout.trim() !== revision) {
    throw new Error(`The pinned Path of Building engine is required. Run bun run ${setup} in the project.`);
  }

  try {
    const result = await run('luajit', [pathFromHere('./pob/' + script), modules, ...args], {
      cwd: `${checkout}/src`,
      env: {
        ...process.env,
        LUA_PATH: `../runtime/lua/?.lua;../runtime/lua/?/init.lua;${process.env.LUA_PATH || ';'}`,
        LUA_CPATH: `${nativeModules};${process.env.LUA_CPATH || ';'}`,
      },
      timeout: 90_000,
      maxBuffer: 4 * 1024 * 1024,
    });
    return JSON.parse(result.stdout);
  } catch (error) {
    const diagnostic = error.stderr?.split('luajit: ').at(-1)?.split('stack traceback:')[0].trim();
    throw new Error(`PoB generation failed: ${diagnostic || error.code || error.message}`, { cause: error });
  }
}

export function encodeBuild(xml) {
  return deflateSync(xml).toString('base64').replaceAll('+', '-').replaceAll('/', '_');
}

export async function generateBuild({ level, weapon, priority }) {
  if (!Number.isInteger(level) || level < 65 || level > 85 ||
      !['shield', 'two-handed'].includes(weapon) || !['balanced', 'damage', 'defense'].includes(priority)) {
    throw new Error('Choose level 65–85, a supported mace setup, and a build priority.');
  }
  const output = await runPoB('build.lua', [String(level), weapon, priority]);
  const importCode = encodeBuild(output.xml);
  return { ...output, importCode, summary: { ...output.summary, gamePatch: '0.5.5', pobRevision } };
}
