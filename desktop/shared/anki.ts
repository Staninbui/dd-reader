// Anki text-import file for looked-up words. Same format and card ids as the Mac app, so a
// word exported from either app updates the same Anki note.
import type { VocabularyEntry } from './types';

export const maxDefinitionLength = 1200;
export const maxEtymologyLength = 900;
export const defaultFileName = 'DD Reader 生词卡.txt';

/** "ddr-" + 16 hex digits of 64-bit FNV-1a over "dd-reader-vocabulary:" + key (UTF-8). */
export function guid(key: string): string {
  let hash = 0xcbf29ce484222325n;
  const prime = 0x100000001b3n;
  for (const byte of new TextEncoder().encode(`dd-reader-vocabulary:${key}`)) {
    hash ^= BigInt(byte);
    hash = (hash * prime) & 0xffffffffffffffffn;
  }
  return 'ddr-' + hash.toString(16).padStart(16, '0');
}

export function escape(text: string): string {
  return text.replace(/[&<>"'\t]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;', '\t': ' ' })[c]!);
}

export function escapeLines(text: string): string {
  const lines: string[] = [];
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim();
    if (!line && (lines.length === 0 || lines[lines.length - 1] === '')) continue;
    lines.push(line);
  }
  return lines.map(escape).join('<br>').replace(/(<br>)+$/, '');
}

export function truncated(text: string, limit: number): string {
  const t = text.trim();
  const chars = Array.from(t);
  if (chars.length <= limit) return t;
  return chars.slice(0, limit).join('').trim() + '…';
}

const reEscape = (s: string) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

export function highlighted(sentence: string, surface: string, term: string): string {
  for (const needle of [surface, term]) {
    const t = needle.trim();
    if (!t) continue;
    const pattern = '(?<![\\p{L}\\p{N}])' + t.split(/\s+/).map(reEscape).join('\\s+') + '(?![\\p{L}\\p{N}])';
    const m = new RegExp(pattern, 'iu').exec(sentence);
    if (!m) continue;
    return escape(sentence.slice(0, m.index)) + '<b>' + escape(m[0]) + '</b>' + escape(sentence.slice(m.index + m[0].length));
  }
  return escape(sentence);
}

export function front(e: VocabularyEntry): string {
  let html = `<div style='font-size:1.6em'><b>${escape(e.term)}</b></div>`;
  const c = e.contexts[0];
  if (c && c.sentence) html += `<div style='margin-top:0.8em;color:#666'>${highlighted(c.sentence, c.surface, e.term)}</div>`;
  return html;
}

export function back(e: VocabularyEntry): string {
  const parts: string[] = [];
  const def = truncated(e.definition, maxDefinitionLength);
  if (def) {
    const src = e.definitionSource ? `<div style='color:#999;font-size:0.8em'>${escape(e.definitionSource)}</div>` : '';
    parts.push(`<div>${escapeLines(def)}</div>` + src);
  }
  for (const ety of e.etymologies) {
    const text = truncated(ety.text, maxEtymologyLength);
    if (!text) continue;
    let credit = escape(ety.source);
    if (ety.link && ety.link.startsWith('https://')) credit += ` · <a href='${escape(ety.link)}'>原页面</a>`;
    parts.push(`<div><b>词源</b><br>${escapeLines(text)}</div><div style='color:#999;font-size:0.8em'>${credit}</div>`);
  }
  const others = e.contexts.slice(1).filter((c) => c.sentence);
  if (others.length) {
    const lines = others.map(
      (c) => `${highlighted(c.sentence, c.surface, e.term)} <span style='color:#999'>（${escape(c.bookTitle)} · ${escape(c.pageDisplay)}）</span>`,
    );
    parts.push(`<div><b>其他例句</b><br>${lines.join('<br>')}</div>`);
  }
  const c = e.contexts[0];
  if (c) parts.push(`<div style='color:#999;font-size:0.8em'>出自《${escape(c.bookTitle)}》${escape(c.pageDisplay)}</div>`);
  return parts.join('<hr>');
}

export function tagName(title: string): string {
  const banned = new Set(['"', "'", ':', '*', '_', '\\', '(', ')', '[', ']', '{', '}', '#', ',']);
  let name = '';
  for (const ch of title) {
    if (/\s/u.test(ch) || ch === '_') name += '_';
    else if (!banned.has(ch)) name += ch;
  }
  name = name.replace(/_{2,}/g, '_').replace(/^_+|_+$/g, '');
  return Array.from(name).slice(0, 60).join('');
}

export function tags(e: VocabularyEntry): string {
  const out = ['DD-Reader'];
  const seen = new Set<string>();
  for (const c of e.contexts) {
    const n = tagName(c.bookTitle);
    if (!n || seen.has(n)) continue;
    seen.add(n);
    out.push(`DD-Reader::${n}`);
  }
  return out.join(' ');
}

export function row(e: VocabularyEntry): string {
  return [guid(e.key), front(e), back(e), tags(e)].map((f) => f.replace(/\t/g, ' ').split(/\r?\n/).join(' ')).join('\t');
}

export function cleanDeck(deck: string): string {
  const d = deck.split(/\r?\n/).join(' ').replace(/\t/g, ' ').trim();
  return d || 'DD Reader 生词';
}

export function file(entries: VocabularyEntry[], deck: string): string {
  const lines = ['#separator:tab', '#html:true', `#deck:${cleanDeck(deck)}`, '#columns:GUID\t正面\t背面\t标签', '#guid column:1', '#tags column:4'];
  lines.push(...entries.map(row));
  return lines.join('\n') + '\n';
}
