// The offline dictionary: parsing ECDICT lines and finding a word through its forms.
import type { DictEntry } from './types';

const tagNames: Record<string, string> = {
  zk: '中考', gk: '高考', cet4: '四级', cet6: '六级', ky: '考研', toefl: '托福', ielts: '雅思', gre: 'GRE',
};
const formNames: Record<string, string> = {
  p: '过去式', d: '过去分词', i: '现在分词', '3': '第三人称单数', r: '比较级', t: '最高级', s: '复数',
};

export interface RawEntry {
  word: string;
  phonetic: string;
  translation: string;
  definition: string;
  exchange: string;
  tag: string;
  collins: string;
  oxford: string;
  frq: string;
  bnc: string;
}

export function parseLine(line: string): RawEntry {
  const f = line.split('\t');
  return {
    word: f[0] ?? '', phonetic: f[1] ?? '', translation: f[2] ?? '', definition: f[3] ?? '', exchange: f[4] ?? '',
    tag: f[5] ?? '', collins: f[6] ?? '', oxford: f[7] ?? '', frq: f[8] ?? '', bnc: f[9] ?? '',
  };
}

export function parseExchange(exchange: string): { type: string; form: string }[] {
  if (!exchange) return [];
  return exchange
    .split('/')
    .map((part) => {
      const i = part.indexOf(':');
      return i > 0 ? { type: part.slice(0, i), form: part.slice(i + 1) } : null;
    })
    .filter((x): x is { type: string; form: string } => !!x && !!x.form);
}

function commonness(frq: string, bnc: string): number {
  const ranks = [Number(frq), Number(bnc)].filter((n) => n > 0);
  if (!ranks.length) return 0;
  const r = Math.min(...ranks);
  return r <= 2000 ? 5 : r <= 5000 ? 4 : r <= 10000 ? 3 : r <= 20000 ? 2 : 1;
}

const lines = (s: string) => s.split('\\n').map((l) => l.trim()).filter(Boolean);

export function toEntry(raw: RawEntry, from?: string): DictEntry {
  const forms = parseExchange(raw.exchange)
    .filter((x) => formNames[x.type])
    .map((x) => ({ label: formNames[x.type]!, form: x.form }));
  return {
    word: raw.word,
    phonetic: raw.phonetic,
    translation: lines(raw.translation),
    definition: lines(raw.definition),
    forms,
    tags: raw.tag.split(/\s+/).filter((t) => tagNames[t]).map((t) => tagNames[t]!),
    collins: Number(raw.collins) || 0,
    oxford: raw.oxford === '1',
    from,
    commonness: commonness(raw.frq, raw.bnc),
  };
}

/** Strips quotes, brackets and trailing punctuation; joins words broken by a line-end hyphen. */
export function normalizeTerm(term: string): string {
  return term
    .replace(/[\u00ad]/g, '')
    .replace(/([A-Za-z])-\s*\n\s*([a-z])/g, '$1$2')
    .replace(/[\u2018\u2019]/g, "'")
    .replace(/[\u201c\u201d]/g, '"')
    .replace(/\s+/g, ' ')
    .trim()
    .replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, '')
    .trim();
}

/** Guesses at the dictionary form of an English word, most likely first. */
export function stemGuesses(word: string): string[] {
  const w = word.toLowerCase();
  const out: string[] = [];
  const add = (s: string) => { if (s.length >= 2 && s !== w && !out.includes(s)) out.push(s); };
  if (w.endsWith("'s")) add(w.slice(0, -2));
  if (w.endsWith('ies')) add(w.slice(0, -3) + 'y');
  if (w.endsWith('es')) add(w.slice(0, -2));
  if (w.endsWith('s') && !w.endsWith('ss')) add(w.slice(0, -1));
  if (w.endsWith('ied')) add(w.slice(0, -3) + 'y');
  if (w.endsWith('ed')) { add(w.slice(0, -2)); add(w.slice(0, -1)); if (/(.)\1ed$/.test(w)) add(w.slice(0, -3)); }
  if (w.endsWith('ing')) { add(w.slice(0, -3)); add(w.slice(0, -3) + 'e'); if (/(.)\1ing$/.test(w)) add(w.slice(0, -4)); }
  if (w.endsWith('ly')) add(w.slice(0, -2));
  if (w.endsWith('er')) { add(w.slice(0, -2)); add(w.slice(0, -1)); }
  if (w.endsWith('est')) { add(w.slice(0, -3)); add(w.slice(0, -2)); }
  return out;
}

/** An in-memory dictionary over sorted ECDICT lines. */
export class Dictionary {
  private index = new Map<string, number>();
  private lemmaOf = new Map<string, string>();
  private rows: string[];

  constructor(text: string) {
    this.rows = text.split('\n').filter(Boolean);
    this.rows.forEach((line, i) => {
      const tab = line.indexOf('\t');
      const key = line.slice(0, tab).toLowerCase();
      if (!this.index.has(key)) this.index.set(key, i);
    });
    for (const line of this.rows) {
      const raw = parseLine(line);
      const base = raw.word.toLowerCase();
      for (const x of parseExchange(raw.exchange)) {
        if (formNames[x.type]) {
          const form = x.form.toLowerCase();
          if (form !== base && !this.lemmaOf.has(form)) this.lemmaOf.set(form, base);
        }
      }
    }
  }

  get size(): number { return this.rows.length; }

  private raw(key: string): RawEntry | null {
    const i = this.index.get(key);
    return i === undefined ? null : parseLine(this.rows[i]!);
  }

  lookup(term: string): DictEntry | null {
    const word = normalizeTerm(term);
    if (!word) return null;
    const key = word.toLowerCase();
    const exact = this.raw(key);
    // An inflected form ("ran") usually has a thin entry pointing at its lemma; show the lemma.
    const lemma = this.lemmaOf.get(key) ?? (exact ? parseExchange(exact.exchange).find((x) => x.type === '0')?.form.toLowerCase() : undefined);
    if (lemma && lemma !== key) {
      const base = this.raw(lemma);
      if (base && (!exact || exact.translation.length < 40 || /的(过去|现在分词|复数|第三人称|比较|最高)/.test(exact.translation))) {
        return toEntry(base, word);
      }
    }
    if (exact) return toEntry(exact);
    for (const guess of stemGuesses(key)) {
      const base = this.raw(guess);
      if (base) return toEntry(base, word);
    }
    if (key.includes('-')) {
      const joined = this.raw(key.replace(/-/g, ''));
      if (joined) return toEntry(joined, word);
    }
    return null;
  }

  /** Short Chinese gloss for a word, for the "难词" list under a sentence. */
  gloss(term: string): { word: string; meaning: string; commonness: number } | null {
    const e = this.lookup(term);
    if (!e || !e.translation.length) return null;
    const meaning = e.translation[0]!.replace(/^\[[^\]]+\]\s*/, '');
    return { word: e.word, meaning: meaning.length > 40 ? meaning.slice(0, 40) + '…' : meaning, commonness: e.commonness };
  }
}
