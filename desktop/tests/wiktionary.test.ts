import { describe, expect, it } from 'vitest';
import { apiURL, etymologySections, isQueryable, sectionText } from '../shared/wiktionary';

describe('wiktionary', () => {
  it('finds etymology sections under English only', () => {
    const reply = { parse: { title: 'bank', sections: [
      { level: '2', line: 'English', index: '1' }, { level: '3', line: 'Etymology 1', index: '2' }, { level: '4', line: 'Noun', index: '3' },
      { level: '3', line: 'Etymology 2', index: '4' }, { level: '3', line: 'Etymology 3', index: 'T-1' }, { level: '2', line: 'Dutch', index: '9' }, { level: '3', line: 'Etymology', index: '10' },
    ] } };
    expect(etymologySections(reply)).toEqual({ title: 'bank', indexes: ['2', '4'] });
    expect(etymologySections({ error: { code: 'missingtitle' } })).toBeNull();
  });
  it('keeps the paragraph and drops headings, references and the next section', () => {
    const html = '<div class="mw-heading mw-heading3"><h3 id="Etymology">Etymology</h3></div><p>From Middle English <i>banke</i>, from Old Norse.<sup class="reference">[1]</sup></p><div class="mw-heading"><h4>Noun</h4></div><p>a slope</p>';
    expect(sectionText(html)).toBe('From Middle English banke, from Old Norse.');
  });
  it('only sends words', () => {
    expect(isQueryable('well-known')).toBe(true);
    expect(isQueryable('x = 2')).toBe(false);
    expect(apiURL({ page: 'a b' })).toContain('page=a%20b');
  });
});
