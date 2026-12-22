import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { gunzipSync } from 'node:zlib';
import * as anki from '../shared/anki';
import * as obsidian from '../shared/obsidian';
import { Dictionary, normalizeTerm, stemGuesses } from '../shared/dict';
import { pageDisplay, vocabularyKey, bookTitleFromPath } from '../shared/format';
import type { Annotation, VocabularyEntry } from '../shared/types';

const note = (over: Partial<Annotation> = {}): Annotation => ({
  id: '1A2B3C4D-0000-4000-8000-000000000000', fingerprint: 'abc', pageIndex: 4, pageLabel: '', rects: [[10, 700, 200, 712]],
  kind: 'highlight', color: 'yellow', quote: 'A hypothesis is tested.', thought: '想法', createdAt: '', updatedAt: '', ...over,
});

describe('anki', () => {
  it('uses the same FNV-1a card id as the Mac app', () => {
    expect(anki.guid('hypothesis')).toBe('ddr-780eabfb13b58402');
  });
  it('bolds the word in its sentence and escapes html', () => {
    expect(anki.highlighted('We ran <fast>.', 'ran', 'run')).toBe('We <b>ran</b> &lt;fast&gt;.');
  });
  it('writes headers and one tab-separated row per word', () => {
    const e: VocabularyEntry = {
      key: 'run', term: 'run', definition: 'v. 跑\nn. 奔跑', definitionSource: 'ECDICT', etymologies: [],
      contexts: [{ sentence: 'They ran home.', surface: 'ran', bookTitle: 'My Book', pageDisplay: 'PDF 第 1 页', fingerprint: 'f', at: '' }],
      lookups: 1, firstLookedUpAt: '', lastLookedUpAt: '',
    };
    const text = anki.file([e], 'Deck');
    const lines = text.trimEnd().split('\n');
    expect(lines.slice(0, 6)).toEqual(['#separator:tab', '#html:true', '#deck:Deck', '#columns:GUID\t正面\t背面\t标签', '#guid column:1', '#tags column:4']);
    const cols = lines[6]!.split('\t');
    expect(cols).toHaveLength(4);
    expect(cols[1]).toContain('They <b>ran</b> home.');
    expect(cols[2]).toContain('v. 跑<br>n. 奔跑');
    expect(cols[3]).toBe('DD-Reader DD-Reader::My_Book');
  });
});

describe('obsidian', () => {
  it('derives the block id from the note id like the Mac app', () => {
    expect(obsidian.blockID(note())).toBe('ddr-1a2b3c4d');
  });
  it('replaces only its own block on re-export', () => {
    const book = { fingerprint: 'abc', title: 'Book', pageCount: 9, notes: [note()] };
    const first = obsidian.document(null, book, true);
    expect(first.startsWith('---\ntitle: "Book"')).toBe(true);
    expect(first).toContain('### PDF 第 5 页\n\n> A hypothesis is tested.\n\n想法\n\n^ddr-1a2b3c4d');
    const edited = 'my intro\n' + first + '\nmy outro';
    const second = obsidian.document(edited, { ...book, notes: [note({ thought: '新想法' })] }, true);
    expect(second.startsWith('my intro\n')).toBe(true);
    expect(second.endsWith('\nmy outro')).toBe(true);
    expect(second).toContain('新想法');
    expect(obsidian.ownerFingerprint(second)).toBe('abc');
  });
  it('makes Windows-safe file names', () => {
    expect(obsidian.safeName('a/b:c?.')).toBe('a b c');
    expect(obsidian.safeName('CON')).toBe('_CON');
    expect(obsidian.fileName('Paper', 2)).toBe('Paper (2).md');
  });
  it('sorts notes top to bottom within a page', () => {
    const low = note({ id: 'b', rects: [[0, 100, 1, 110]] });
    const high = note({ id: 'a', rects: [[0, 600, 1, 610]] });
    expect(obsidian.sortForReading([low, high]).map((n) => n.id)).toEqual(['a', 'b']);
  });
});

describe('format', () => {
  it('formats pages like the Mac app', () => {
    expect(pageDisplay(0, '')).toBe('PDF 第 1 页');
    expect(pageDisplay(10, 'iv')).toBe('印刷页 iv');
    expect(pageDisplay(10, '11')).toBe('PDF 第 11 页');
  });
  it('keys vocabulary', () => {
    expect(vocabularyKey('  Machine   Learning ')).toBe('machine learning');
    expect(vocabularyKey('a b c d e')).toBeNull();
    expect(vocabularyKey('123')).toBeNull();
  });
  it('takes the title from a Windows or Unix path', () => {
    expect(bookTitleFromPath('C:\\Users\\me\\Deep Learning.pdf')).toBe('Deep Learning');
    expect(bookTitleFromPath('/home/me/paper.v2.pdf')).toBe('paper.v2');
  });
});

describe('dictionary', () => {
  const dict = new Dictionary(gunzipSync(readFileSync(new URL('../resources/dict/ecdict.tsv.gz', import.meta.url))).toString('utf8'));
  it('finds common words with Chinese meanings and exam tags', () => {
    const e = dict.lookup('Hypothesis,')!;
    expect(e.word).toBe('hypothesis');
    expect(e.translation[0]).toContain('假设');
    expect(e.tags.length).toBeGreaterThan(0);
  });
  it('goes from a form to its dictionary word', () => {
    expect(dict.lookup('ran')!.word).toBe('run');
    expect(dict.lookup('ran')!.from).toBe('ran');
    expect(dict.lookup('studies')!.word).toBe('study');
    expect(dict.lookup('“Algorithms”')!.word.toLowerCase()).toBe('algorithm');
  });
  it('joins words split at a line end', () => {
    expect(normalizeTerm('infor-\nmation')).toBe('information');
    expect(dict.lookup('infor-\nmation')!.word).toBe('information');
  });
  it('guesses stems', () => {
    expect(stemGuesses('stopped')).toContain('stop');
    expect(stemGuesses('making')).toContain('make');
  });
  it('returns null for nonsense', () => {
    expect(dict.lookup('qzxqzx')).toBeNull();
  });
});
