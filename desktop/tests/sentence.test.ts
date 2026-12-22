import { describe, expect, it } from 'vitest';
import { candidateWords, cleanPdfText, sentenceAround, wordCount } from '../shared/sentence';

describe('sentence', () => {
  const text = 'Bees dance to talk. The dance, e.g. the waggle run, shows direction (see Fig. 2). Dr. J. Smith found 3.5 km is typical! Next one';
  const pick = (word: string) => { const i = text.indexOf(word); const [s, e] = sentenceAround(text, i, i + word.length); return text.slice(s, e); };
  it('stops at sentence ends but not at abbreviations or initials', () => {
    expect(pick('waggle')).toBe('The dance, e.g. the waggle run, shows direction (see Fig. 2).');
    expect(pick('Smith')).toBe('Dr. J. Smith found 3.5 km is typical!');
    expect(pick('talk')).toBe('Bees dance to talk.');
    expect(pick('Next')).toBe('Next one');
  });
  it('treats a blank line as a paragraph break', () => {
    const t = 'How Bees Talk\n\nWhen a honeybee finds a field';
    const i = t.indexOf('honeybee');
    const [s, e] = sentenceAround(t, i, i + 8);
    expect(t.slice(s, e)).toBe('When a honeybee finds a field');
  });
  it('cleans pdf text', () => {
    expect(cleanPdfText('infor-\nmation is\n  power')).toBe('information is power');
  });
  it('counts words', () => {
    expect(wordCount('a big hypothesis test')).toBe(4);
  });
  it('lists candidate hard words', () => {
    expect(candidateWords("The hypothesis's results were not significant in the model")).toEqual(['hypothesis', 'results', 'significant', 'model']);
  });
});
