// English etymology from Wiktionary's parse API (same approach as the Mac app). Pure parsing
// here; the main process does the fetching, only when the reader turned the online switch on.
export const sourceLabel = '维基词典 · CC BY-SA 4.0';

export function isQueryable(term: string): boolean {
  return term.length > 0 && term.length <= 64 && /^\p{L}[\p{L}\p{M}'’\- ]*$/u.test(term);
}

export function apiURL(params: Record<string, string>): string {
  const all: Record<string, string> = { action: 'parse', format: 'json', formatversion: '2', origin: '*', ...params };
  const q = Object.keys(all).sort().map((k) => `${encodeURIComponent(k)}=${encodeURIComponent(all[k]!)}`).join('&');
  return `https://en.wiktionary.org/w/api.php?${q}`;
}

export function pageURL(title: string): string {
  return `https://en.wiktionary.org/wiki/${encodeURIComponent(title.replace(/ /g, '_'))}#English`;
}

const decode = (s: string) =>
  s.replace(/&nbsp;/g, ' ').replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"')
    .replace(/&#(\d+);/g, (_, d) => String.fromCodePoint(Number(d))).replace(/&#x([0-9a-f]+);/gi, (_, h) => String.fromCodePoint(parseInt(h, 16)));

export function plain(html: string): string {
  return decode(html.replace(/<[^>]+>/g, '')).replace(/\s+/g, ' ').trim();
}

/** Section indexes of the "Etymology" headings under the English heading. */
export function etymologySections(reply: any): { title: string; indexes: string[] } | null {
  if (reply?.error?.code === 'missingtitle') return null;
  const parse = reply?.parse;
  if (!parse || !Array.isArray(parse.sections)) throw new Error('malformed');
  let inside = false;
  const indexes: string[] = [];
  for (const s of parse.sections) {
    const level = Number(s.level);
    const line = plain(String(s.line ?? ''));
    if (level === 2) { if (inside) break; inside = line === 'English'; continue; }
    const index = String(s.index);
    if (inside && line.startsWith('Etymology') && /^\d+$/.test(index)) indexes.push(index);
  }
  return { title: String(parse.title), indexes };
}

/** The etymology paragraph(s) of one section's HTML, as plain text. */
export function sectionText(html: string): string | null {
  let body = html
    .replace(/<!--[\s\S]*?-->/g, '')
    .replace(/<style\b[^>]*>[\s\S]*?<\/style>/gi, '')
    .replace(/<sup\b[^>]*class="[^"]*reference[^"]*"[^>]*>[\s\S]*?<\/sup>/gi, '');
  const heading = body.search(/<\/h[2-6]>/i);
  if (heading >= 0) body = body.slice(body.indexOf('>', heading) + 1);
  const next = body.search(/<h[2-6][\s>]|<div\b[^>]*class="[^"]*mw-heading/i);
  if (next >= 0) body = body.slice(0, next);
  body = body.replace(/<div\b[^>]*class="[^"]*(?:etytree|NavFrame)[^"]*"[\s\S]*?<\/div>\s*<\/div>/gi, '');
  const paragraphs = [...body.matchAll(/<(p|li)\b[^>]*>([\s\S]*?)<\/\1>/gi)].map((m) => plain(m[2]!)).filter(Boolean);
  const text = (paragraphs.length ? paragraphs : [plain(body)]).join('\n').trim();
  return text || null;
}
