// The 生词 tab: words looked up while reading, for this book or all books.
import type { VocabularyEntry } from '../shared/types';
import { api } from './api';
import { clear, h, toast } from './dom';
import { state } from './state';

export class WordsTab {
  readonly el: HTMLElement;
  private list: HTMLElement;
  private scope: 'book' | 'all' = 'book';
  private words: VocabularyEntry[] = [];
  private search: HTMLInputElement;

  constructor(private exportAnki: (scope: 'book' | 'all') => void, private lookUp: (term: string, sentence: string) => void) {
    this.search = h('input', { type: 'search', placeholder: '搜索生词', 'aria-label': '搜索生词', oninput: () => this.render() });
    const scopeSel = h('select', { 'aria-label': '范围', onchange: () => { this.scope = scopeSel.value as 'book' | 'all'; this.render(); } },
      h('option', { value: 'book' }, '这本书'), h('option', { value: 'all' }, '全部书'));
    this.list = h('div', { class: 'word-list' });
    this.el = h('section', { class: 'words', 'aria-label': '生词本' },
      h('div', { class: 'notes-head' }, this.search, scopeSel),
      h('p', { class: 'muted small' }, '双击查过的词会自动记在这里，同一个词只记一次，保留最近 3 个例句。'),
      this.list,
      h('div', { class: 'export-bar' }, h('button', { onclick: () => this.exportAnki(this.scope) }, '导出到 Anki')));
  }

  async refresh(): Promise<void> {
    this.words = await api.listWords();
    this.render();
  }

  render(): void {
    clear(this.list);
    const fp = state.book?.fingerprint;
    const q = this.search.value.trim().toLowerCase();
    let words = this.scope === 'book' && fp ? this.words.filter((w) => w.contexts.some((c) => c.fingerprint === fp)) : this.words;
    if (q) words = words.filter((w) => w.key.includes(q) || w.definition.toLowerCase().includes(q));
    if (!words.length) {
      this.list.append(h('div', { class: 'empty' }, h('div', { class: 'empty-title' }, '还没有生词'), h('p', {}, '在页面上双击一个英文单词，查过的词会出现在这里。')));
      return;
    }
    for (const w of words) {
      const ctx = w.contexts[0];
      this.list.append(h('article', { class: 'word-item' },
        h('div', { class: 'row' }, h('button', { class: 'link word-term', onclick: () => this.lookUp(w.term, ctx?.sentence ?? '') }, w.term),
          w.lookups > 1 ? h('span', { class: 'chip', title: '查过的次数' }, `查过 ${w.lookups} 次`) : null,
          h('button', { class: 'link danger right', title: '从生词本去掉', onclick: async () => { await api.forgetWord(w.key); toast(`已去掉「${w.term}」`); await this.refresh(); } }, '去掉')),
        h('div', { class: 'word-def' }, w.definition.split('\n').slice(0, 2).join('；')),
        ctx ? h('div', { class: 'word-ctx muted' }, ctx.sentence, h('span', { class: 'small' }, `（${ctx.bookTitle} · ${ctx.pageDisplay}）`)) : null));
    }
  }
}
