import { test } from 'bun:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { deflateSync } from 'node:zlib';
import { ensurePublishedSource } from '../src/benchmark-source.js';

const xml = Buffer.from('<?xml version="1.0"?>\r\n<PathOfBuilding2/>\r\n');
const compressed = deflateSync(xml);
const code = compressed.toString('base64url');
const reference = {
  sourceCodeUrl: 'https://example.invalid/benchmark',
  sourceSha256: createHash('sha256').update(xml).digest('hex'),
};

test('fetches the pinned XML on a miss and reuses verified bytes offline', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'benchmark-source-'));
  const path = join(directory, 'cache', 'published.xml');
  try {
    await ensurePublishedSource(reference, path, async (url) => {
      assert.equal(url, reference.sourceCodeUrl);
      return new Response(code);
    });
    assert.deepEqual(await readFile(path), xml);
    await ensurePublishedSource(reference, path, () => assert.fail('Verified cache triggered a fetch'));

    await writeFile(path, 'stale cache');
    await ensurePublishedSource(reference, path, () => new Response(code));
    assert.deepEqual(await readFile(path), xml);
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
});

test('rejects invalid responses and leaves the cache untouched', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'benchmark-source-'));
  const path = join(directory, 'published.xml');
  try {
    await writeFile(path, 'existing cache');
    for (const [response, reason] of [
      [new Response(code, { status: 404 }), /HTTP 404/],
      [new Response(code + '!'), /base64url/],
      [new Response(compressed.subarray(0, -1).toString('base64url')), /end|inflate/i],
      [new Response(Buffer.concat([compressed, compressed]).toString('base64url')), /Trailing data/],
      [new Response('A'.repeat(512 * 1024 + 1)), /exceeds 512 KiB/],
      [new Response(deflateSync(Buffer.alloc(512 * 1024 + 1)).toString('base64url')), { code: 'ERR_BUFFER_TOO_LARGE' }],
      [new Response(deflateSync('other snapshot').toString('base64url')), /SHA-256/],
    ]) {
      await assert.rejects(ensurePublishedSource(reference, path, () => response), reason);
      assert.equal(await readFile(path, 'utf8'), 'existing cache');
      assert.deepEqual(await readdir(directory), ['published.xml']);
    }
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
});
