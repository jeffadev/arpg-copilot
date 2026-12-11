import { McpServer } from '@modelcontextprotocol/server';
import { serveStdio } from '@modelcontextprotocol/server/stdio';
import * as z from 'zod/v4';
import { buildInstructions, registerBuildTools } from './build-tools.js';
import { gemSource, loadGems, searchGems } from './gems.js';
import { getGemDetails } from './wiki.js';

const gems = await loadGems();

await serveStdio(() => {
  const server = new McpServer(
    { name: 'arpg-copilot', version: '0.1.0' },
    { instructions: buildInstructions },
  );
  registerBuildTools(server);
  server.registerTool('compare_published_starter', {
    description: 'Replay the historical level 70 Tier 1 Leap Slam benchmark on PoE 2 0.2 and return the verified challenger import code. Use this for an explicit benchmark request. The normal build planner uses 0.5.5.',
    inputSchema: z.strictObject({}),
  }, async () => {
    try {
      const { comparePublishedStarter } = await import('./benchmark.js');
      const result = await comparePublishedStarter();
      return { content: [{ type: 'text', text: JSON.stringify(result) }] };
    } catch (error) {
      return { isError: true, content: [{ type: 'text', text: error.message }] };
    }
  });
  server.registerTool('search_gems', {
    description: 'Find PoE 2 gems by name, gem type, tags, or weapon requirements. Every query word must match. Returns catalog metadata only.',
    inputSchema: z.object({
      query: z.string().trim().min(1).describe('Keywords such as "leap slam", "travel slam", or "projectile".'),
      kind: z.enum(['skill', 'support']).optional(),
      limit: z.number().int().min(1).max(30).default(10),
    }),
  }, ({ query, kind, limit }) => {
    const result = { source: gemSource, gems: searchGems(gems, query, kind, limit) };
    return {
      content: [{ type: 'text', text: JSON.stringify(result) }],
      structuredContent: result,
    };
  });

  server.registerTool('get_gem_details', {
    description: 'Read a skill or support gem from the live PoE 2 Wiki. Returns what it does, effect lines, documented interactions, and a source link. Use search_gems first if the exact name or support tier is unclear.',
    inputSchema: z.object({
      name: z.string().trim().min(1).max(120).describe('Gem name including its tier where applicable, such as "Leap Slam" or "Brink II".'),
    }),
  }, async ({ name }) => {
    try {
      const result = await getGemDetails(name);
      return {
        content: [{ type: 'text', text: JSON.stringify(result) }],
        structuredContent: result,
      };
    } catch (error) {
      return { isError: true, content: [{ type: 'text', text: error.message }] };
    }
  });

  return server;
});
