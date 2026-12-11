import { load } from 'cheerio/slim';

const wiki = 'https://www.poe2wiki.net';

export async function getGemDetails(name) {
  const url = new URL('/w/api.php', wiki);
  url.search = new URLSearchParams({
    action: 'parse',
    page: name,
    redirects: '1',
    prop: 'text|revid',
    format: 'json',
    formatversion: '2',
    disableeditsection: '1',
  });

  const response = await fetch(url, {
    headers: { 'User-Agent': 'arpg-copilot/0.1 (PoE 2 gem lookup)' },
    signal: AbortSignal.timeout(10_000),
  });
  if (!response.ok) {
    throw new Error(`PoE 2 Wiki lookup failed (HTTP ${response.status})`);
  }

  const { parse: page, error } = await response.json();
  if (error?.code === 'missingtitle') {
    throw new Error(`The PoE 2 Wiki has no page named "${name}". Use search_gems to check the exact gem name and tier.`);
  }
  if (typeof page?.text !== 'string') {
    throw new Error('The PoE 2 Wiki did not return page content');
  }

  const $ = load(page.text);
  const card = $('.infobox-page-container .item-box.-gem > .item-stats').first();
  const summary = card.children('.-gemdesc');
  summary.find('br').replaceWith(' ');
  const description = summary.text().replace(/\s+/g, ' ').trim();
  const modifiers = card.children('.-mod');
  modifiers.find('br').replaceWith('\n');
  const effects = modifiers.text().split('\n').map((line) => line.trim()).filter(Boolean);
  if (!description && effects.length === 0) {
    throw new Error(`The wiki page "${page.title}" has no gem effect text. Use search_gems to check the exact gem name and tier.`);
  }

  $('.c-item-hoverbox__display, .hoverbox__display').remove();
  const interactions = $('#Skill_functions_and_interactions').closest('h2, h3')
    .nextUntil('h2, h3', 'p, ul, ol')
    .map((_, element) => $(element).text().replace(/\s+/g, ' ').trim())
    .get()
    .filter(Boolean)
    .join('\n');

  return {
    name: page.title,
    description,
    effects,
    interactions,
    source: `${wiki}/wiki/${encodeURIComponent(page.title.replaceAll(' ', '_'))}`,
    wikiRevision: page.revid,
  };
}
