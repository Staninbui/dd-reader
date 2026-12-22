// Finding the sentence around a selection, and picking the hard words in it.

const abbreviations = new Set(['e.g', 'i.e', 'etc', 'et al', 'al', 'fig', 'figs', 'eq', 'eqs', 'sec', 'ch', 'vs', 'cf', 'mr', 'mrs', 'ms', 'dr', 'prof', 'no', 'vol', 'pp', 'approx', 'resp', 'inc', 'ltd', 'jr', 'sr', 'st', 'ref', 'refs', 'tab']);

function isBoundary(text: string, i: number): boolean {
  const c = text[i];
  if (c === '\n' && text[i + 1] === '\n') return true;
  if (c === '。' || c === '！' || c === '？') return true;
  if (c !== '.' && c !== '!' && c !== '?') return false;
  // Must be followed by space (or end) and then something that can start a sentence.
  let j = i + 1;
  while (j < text.length && /["'’”)\]]/.test(text[j]!)) j++;
  if (j < text.length && !/\s/.test(text[j]!)) return false;
  while (j < text.length && /\s/.test(text[j]!)) j++;
  if (j < text.length && /[a-z,;]/.test(text[j]!)) return false;
  if (c === '.') {
    const before = text.slice(Math.max(0, i - 8), i);
    const word = (/([A-Za-z.]+)$/.exec(before)?.[1] ?? '').toLowerCase();
    if (abbreviations.has(word) || abbreviations.has(word.replace(/\.$/, ''))) return false;
    if (/(^|[\s(])[A-Z]$/.test(before)) return false; // an initial: "J. Smith"
    if (/\d$/.test(before) && j < text.length && /\d/.test(text[j]!)) return false; // 3. 14
  }
  return true;
}

/** [start, end) of the sentence that contains text[from, to). */
export function sentenceAround(text: string, from: number, to: number): [number, number] {
  let start = 0;
  for (let i = Math.min(from, text.length) - 1; i >= 0; i--) {
    if (isBoundary(text, i)) { start = i + 1; break; }
  }
  let end = text.length;
  for (let i = Math.max(to - 1, from); i < text.length; i++) {
    if (isBoundary(text, i)) { end = i + 1; break; }
  }
  while (start < end && /\s/.test(text[start]!)) start++;
  while (end > start && /\s/.test(text[end - 1]!)) end--;
  // A runaway "sentence" (a table, references) is cut to a window around the selection.
  if (end - start > 900) { start = Math.max(start, from - 300); end = Math.min(end, to + 300); }
  return [start, end];
}

/** Cleans text taken from a PDF: joins words hyphenated at line ends, one space between words. */
export function cleanPdfText(text: string): string {
  return text
    .replace(/\u00ad/g, '')
    .replace(/([A-Za-z])-\s*\n\s*([a-z])/g, '$1$2')
    .replace(/\s*\n\s*/g, ' ')
    .replace(/[ \t\u00a0]+/g, ' ')
    .trim();
}

export function wordCount(text: string): number {
  const latin = text.match(/[A-Za-z][A-Za-z'’-]*/g)?.length ?? 0;
  const cjk = text.match(/[\u3040-\u30ff\u4e00-\u9fff]/g)?.length ?? 0;
  return latin + Math.ceil(cjk / 2);
}

const stop = new Set('a an the and or but if of to in on at by for with from as is are was were be been being it its this that these those there here we you he she they i me my our your their his her them us not no do does did done can could will would shall should may might must have has had than then so such very also into over under about after before between through during without within upon via per which who whom whose what when where why how all any each both few more most other some only own same too just'.split(' '));

/** Distinct words in a sentence worth explaining: not stop words, not numbers, in reading order. */
export function candidateWords(sentence: string): string[] {
  const seen = new Set<string>();
  const out: string[] = [];
  for (const m of sentence.matchAll(/[A-Za-z][A-Za-z'’-]*[A-Za-z]/g)) {
    const w = m[0].replace(/['’]s$/, '');
    const k = w.toLowerCase();
    if (k.length < 3 || stop.has(k) || seen.has(k)) continue;
    seen.add(k);
    out.push(w);
  }
  return out;
}
