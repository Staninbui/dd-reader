// Small text helpers shared by exports and the window.

/** "印刷页 12" when the PDF prints its own page numbers, else "PDF 第 13 页" (same as the Mac app). */
export function pageDisplay(pageIndex: number, pageLabel?: string): string {
  const label = (pageLabel ?? '').trim();
  if (label && label !== String(pageIndex + 1)) return `印刷页 ${label}`;
  return `PDF 第 ${pageIndex + 1} 页`;
}

/** File name without folders and extension. */
export function bookTitleFromPath(path: string): string {
  const base = path.split(/[\\/]/).pop() ?? path;
  const dot = base.lastIndexOf('.');
  const stripped = dot > 0 ? base.slice(0, dot) : base;
  return stripped || '未命名文档';
}

export function oneLine(text: string): string {
  return text
    .split(/\r?\n/)
    .map((l) => l.trim())
    .filter(Boolean)
    .join(' ');
}

/** Lowercased, single-spaced key for a word or a phrase of up to four words, or null. */
export function vocabularyKey(term: string): string | null {
  const t = term.trim().replace(/\s+/g, ' ').toLowerCase();
  if (!t || t.length > 60) return null;
  if (t.split(' ').length > 4) return null;
  if (!/\p{L}/u.test(t)) return null;
  return t;
}
