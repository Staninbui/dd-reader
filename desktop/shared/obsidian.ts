// Obsidian Markdown export. Same file format as the Mac app, so a book exported from either
// one updates the same file: front matter and title once, then a block DD Reader owns
// between two markers that later exports replace.
import type { Annotation } from './types';
import { oneLine, pageDisplay } from './format';

export const endMarker = '<!-- dd-reader:end -->';
const startPrefix = '<!-- dd-reader:start';

export interface ExportBook {
  fingerprint: string;
  title: string;
  pageCount: number;
  notes: Annotation[];
}

export const startMarker = (fp: string) => `${startPrefix} fingerprint=${fp} -->`;

export function ownerFingerprint(text: string): string | null {
  const start = text.indexOf(startPrefix);
  if (start < 0) return null;
  const rest = text.slice(start + startPrefix.length);
  const close = rest.indexOf('-->');
  if (close < 0) return null;
  const inside = rest.slice(0, close).trim();
  if (!inside.startsWith('fingerprint=')) return null;
  const value = inside.slice('fingerprint='.length).trim();
  return value || null;
}

/** Safe on Windows, macOS, Linux and in Obsidian links. */
export function safeName(raw: string, fallback = '未命名文档'): string {
  const banned = new Set(['/', '\\', ':', '*', '?', '"', '<', '>', '|', '#', '^', '[', ']']);
  let name = Array.from(raw)
    .map((c) => (banned.has(c) || c === '\n' || c === '\r' || c === '\t' ? ' ' : c))
    .join('');
  name = name.replace(/ {2,}/g, ' ');
  name = name.replace(/^[. ]+/, '').trim();
  // Windows refuses names ending in a dot or a space, and a few reserved device names.
  name = name.replace(/[. ]+$/, '');
  if (/^(con|prn|aux|nul|com\d|lpt\d)$/i.test(name)) name = `_${name}`;
  const chars = Array.from(name);
  if (chars.length > 120) name = chars.slice(0, 120).join('').trim();
  return name || fallback;
}

export function fileName(title: string, attempt = 1): string {
  const base = safeName(title);
  return attempt <= 1 ? `${base}.md` : `${base} (${attempt}).md`;
}

export function blockID(note: Pick<Annotation, 'id'>): string {
  return 'ddr-' + note.id.replace(/-/g, '').slice(0, 8).toLowerCase();
}

function yamlQuoted(text: string): string {
  return `"${oneLine(text).replace(/\\/g, '\\\\').replace(/"/g, '\\"')}"`;
}

export function frontMatter(book: ExportBook): string {
  return ['---', `title: ${yamlQuoted(book.title)}`, 'source: DD Reader', `pages: ${book.pageCount}`, 'tags:', '  - dd-reader', '---'].join('\n');
}

export function noteLines(note: Annotation, includeTranslation: boolean): string[] {
  const lines: string[] = [];
  const page = pageDisplay(note.pageIndex, note.pageLabel);
  const chapter = oneLine(note.chapter ?? '');
  lines.push(chapter ? `### ${page} · ${chapter}` : `### ${page}`, '');
  const quote = note.quote.trim();
  if (quote) {
    for (const line of quote.split(/\r?\n/)) lines.push(line ? `> ${line}` : '>');
    lines.push('');
  }
  const thought = note.thought.trim();
  if (thought) lines.push(...thought.split(/\r?\n/), '');
  const translation = note.translation?.trim();
  if (includeTranslation && translation) {
    const src = note.translationSource ? oneLine(note.translationSource) : '';
    lines.push(`**译文**${src ? `（${src}）` : ''}：${oneLine(translation)}`, '');
  }
  lines.push(`^${blockID(note)}`);
  return lines;
}

export function notesBlock(book: ExportBook, includeTranslation: boolean): string {
  const lines = [startMarker(book.fingerprint), '%% 这一段由 DD Reader 导出，再次导出时会整段替换。写在结束标记之外的内容会保留。 %%', ''];
  for (const note of book.notes) lines.push(...noteLines(note, includeTranslation), '');
  lines.push(endMarker);
  return lines.join('\n');
}

export function ownedRange(text: string): [number, number] | null {
  const start = text.indexOf(startPrefix);
  if (start < 0) return null;
  const end = text.indexOf(endMarker, start + startPrefix.length);
  if (end < 0) return null;
  return [start, end + endMarker.length];
}

export function document(existing: string | null, book: ExportBook, includeTranslation: boolean): string {
  const block = notesBlock(book, includeTranslation);
  const range = existing !== null ? ownedRange(existing) : null;
  if (existing !== null && range) return existing.slice(0, range[0]) + block + existing.slice(range[1]);
  return `${frontMatter(book)}\n\n# ${oneLine(book.title)}\n\n${block}\n`;
}

/** Notes in reading order: page, then top to bottom, then left to right. */
export function sortForReading(notes: Annotation[]): Annotation[] {
  const top = (a: Annotation) => (a.rects.length ? Math.max(...a.rects.map((r) => Math.max(r[1], r[3]))) : 0);
  const left = (a: Annotation) => (a.rects.length ? Math.min(...a.rects.map((r) => Math.min(r[0], r[2]))) : 0);
  return [...notes].sort((a, b) => a.pageIndex - b.pageIndex || top(b) - top(a) || left(a) - left(b));
}
