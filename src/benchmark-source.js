import { createHash } from 'node:crypto';
import { createReadStream } from 'node:fs';
import { mkdir, mkdtemp, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { inflateSync } from 'node:zlib';

const maxBytes = 512 * 1024;
export const publishedPath = fileURLToPath(new URL('../.cache/benchmarks/early-maps/published.xml', import.meta.url));

export async function readReference() {
  return JSON.parse(await readFile(new URL('../benchmarks/early-maps/reference.json', import.meta.url), 'utf8'));
}

export async function hasVerifiedSource(path, expectedSha256) {
  const hash = createHash('sha256');
  let length = 0;
  try {
    for await (const chunk of createReadStream(path)) {
      length += chunk.length;
      if (length > maxBytes) return false;
      hash.update(chunk);
    }
  } catch (error) {
    if (error.code === 'ENOENT') return false;
    throw error;
  }
  return hash.digest('hex') === expectedSha256;
}

async function decodeSource(response) {
  if (!response.ok || !response.body) throw new Error(`Benchmark source request failed (HTTP ${response.status}).`);
  const chunks = [];
  let length = 0;
  for await (const chunk of response.body) {
    length += chunk.length;
    if (length > maxBytes) throw new Error('Published share code exceeds 512 KiB.');
    chunks.push(chunk);
  }
  const code = Buffer.concat(chunks, length).toString('latin1');
  const compressed = Buffer.from(code, 'base64url');
  const canonical = compressed.toString('base64').replaceAll('+', '-').replaceAll('/', '_');
  if (!canonical || (code !== canonical && code !== canonical.replace(/=+$/, ''))) {
    throw new Error('Published share code is not valid base64url.');
  }
  const { buffer, engine } = inflateSync(compressed, { maxOutputLength: maxBytes, info: true });
  if (engine.bytesWritten !== compressed.length) throw new Error('Trailing data in published share code.');
  return buffer;
}

export async function ensurePublishedSource(reference, path = publishedPath, fetchSource = fetch) {
  if (await hasVerifiedSource(path, reference.sourceSha256)) return;
  const response = await fetchSource(reference.sourceCodeUrl, { signal: AbortSignal.timeout(30_000) });
  const xml = await decodeSource(response);
  if (createHash('sha256').update(xml).digest('hex') !== reference.sourceSha256) {
    throw new Error('Published XML SHA-256 differs from the pinned snapshot.');
  }

  const directory = dirname(path);
  await mkdir(directory, { recursive: true });
  const staging = await mkdtemp(join(directory, '.download-'));
  try {
    const staged = join(staging, 'published.xml');
    await writeFile(staged, xml);
    await rename(staged, path);
  } finally {
    await rm(staging, { recursive: true, force: true });
  }
}

if (import.meta.main) await ensurePublishedSource(await readReference());
