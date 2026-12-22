// The 笔记 tab and the little menu that opens when you click a mark on the page.
import type { Annotation, MarkColor, MarkKind } from '../shared/types';
import { sortForReading } from '../shared/obsidian';
import { clear, h, modKey, toast } from './dom';
import { api } from './api';
import { state } from './state';

const colors: MarkColor[] = ['yellow', 'green', 'blue', 'pink', 'purple'];
const colorNames: Record<MarkColor, string> = { yellow: '黄', green: '绿', blue: '蓝', pink: '粉', purple: '紫' };
const kindNames: Record<MarkKind, string> = { highlight: '高亮', underline: '下划线', strike: '删除线' };

export interface NotesActions {
  jump(a: Annotation): void;
  /** Opens another book at a note. */
  openAt(a: Annotation, path: string): void;
  exportObsidian(): void;
  exportMarkdown(): void;
  exportPdf(): void;
}

/** Deletes with an undo button in the toast. */
export async function deleteWithUndo(a: Annotation): Promise<void> {
  const old = await state.deleteNote(a.id);
  if (!old) return;
  toast(old.thought.trim() ? '已删除笔记' : '已删除标记', { action: '撤销', onAction: () => void state.saveNote(old) });
}

export class NotesTab {
  readonly el: HTMLElement;
  private list: HTMLElement;
  private search: HTMLInputElement;
  private count: HTMLElement;
  private filter: 'all' | 'thoughts' = 'all';
  private scope: 'book' | 'all' = 'book';
  private allNotes: Annotation[] = [];
  private books = new Map<string, { title: string; path: string; exists: boolean }>();

  constructor(private actions: NotesActions) {
    this.search = h('input', { type: 'search', placeholder: '搜索笔记', 'aria-label': '搜索笔记', oninput: () => this.render() });
    this.count = h('span', { class: 'muted' });
    const filterSel = h('select', { 'aria-label': '筛选', onchange: () => { this.filter = filterSel.value as 'all' | 'thoughts'; this.render(); } },
      h('option', { value: 'all' }, '全部'), h('option', { value: 'thoughts' }, '只看写了想法的'));
    const scopeSel = h('select', { 'aria-label': '范围', onchange: () => { this.scope = scopeSel.value as 'book' | 'all'; void this.refreshAll(); } },
      h('option', { value: 'book' }, '这本书'), h('option', { value: 'all' }, '全部书'));
    this.list = h('div', { class: 'note-list' });
    const exportBar = h('div', { class: 'export-bar' },
      h('button', { title: `${modKey}+Shift+E`, onclick: () => actions.exportObsidian() }, '导出到 Obsidian'),
      h('button', { onclick: () => actions.exportMarkdown() }, '存为 Markdown'),
      h('button', { onclick: () => actions.exportPdf() }, '带批注的 PDF'));
    this.el = h('section', { class: 'notes', 'aria-label': '笔记' }, h('div', { class: 'notes-head' }, this.search, scopeSel, filterSel), this.count, this.list, exportBar);
    state.on('notes', () => void this.refreshAll());
    this.render();
  }

  focusSearch(): void { this.search.focus(); }

  /** Loads every book's notes, for searching across a whole reading list. */
  async refreshAll(): Promise<void> {
    if (this.scope === 'all') {
      const [notes, books] = await Promise.all([api.listNotes(), api.listBooks()]);
      this.allNotes = notes;
      this.books = new Map(books.map((b) => [b.fingerprint, { title: b.title, path: b.path, exists: b.exists }]));
    }
    this.render();
  }

  render(): void {
    clear(this.list);
    const q = this.search.value.trim().toLowerCase();
    const all = this.scope === 'all';
    const source = all ? this.allNotes : state.notes;
    let notes = all
      ? [...source].sort((a, b) => (this.books.get(a.fingerprint)?.title ?? '').localeCompare(this.books.get(b.fingerprint)?.title ?? '') || a.pageIndex - b.pageIndex)
      : sortForReading(source);
    if (this.filter === 'thoughts') notes = notes.filter((n) => n.thought.trim());
    if (q) notes = notes.filter((n) => (n.quote + '\n' + n.thought + '\n' + (n.translation ?? '')).toLowerCase().includes(q));
    this.count.textContent = source.length ? `${notes.length} / ${source.length} 条` : '';
    if (!source.length) {
      this.list.append(h('div', { class: 'empty' }, h('div', { class: 'empty-title' }, '还没有笔记'),
        h('p', {}, '在页面上选中一段文字，点「高亮」或「记一笔」。'), h('p', { class: 'muted' }, '笔记只存在这台电脑上，原 PDF 不会被改动。')));
      return;
    }
    if (!notes.length) { this.list.append(h('p', { class: 'muted pad' }, '没有符合的笔记。')); return; }
    for (const n of notes) this.list.append(this.item(n));
  }

  private jump(n: Annotation): void {
    if (n.fingerprint === state.book?.fingerprint) { this.actions.jump(n); return; }
    const book = this.books.get(n.fingerprint);
    if (!book?.exists) { toast('这本书的文件找不到了，重新打开它就能接上笔记'); return; }
    this.actions.openAt(n, book.path);
  }

  private item(n: Annotation): HTMLElement {
    const thought = h('div', { class: 'thought' }, n.thought.trim() || '');
    if (!n.thought.trim()) thought.classList.add('hidden');
    const edit = () => {
      const area = h('textarea', { rows: '4', 'aria-label': '想法' });
      area.value = n.thought;
      const save = async () => { await state.saveNote({ ...n, thought: area.value }); };
      area.addEventListener('keydown', (e) => { if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) { e.preventDefault(); void save(); } if (e.key === 'Escape') this.render(); });
      area.addEventListener('blur', () => void save());
      thought.replaceWith(area);
      area.focus();
    };
    return h('article', { class: `note ${n.color}`, tabIndex: 0, onkeydown: (e: KeyboardEvent) => { if (e.key === 'Enter' && e.target === e.currentTarget) this.jump(n); } },
      this.scope === 'all' ? h('div', { class: 'note-book' }, this.books.get(n.fingerprint)?.title ?? '未命名文档') : null,
      h('div', { class: 'note-meta' },
        h('span', { class: `swatch ${n.color} ${n.kind}` }),
        h('button', { class: 'link', title: '回到原文', onclick: () => this.jump(n) }, state.pageDisplay(n.pageIndex, n.pageLabel)),
        n.chapter ? h('span', { class: 'muted chapter' }, n.chapter) : null),
      h('blockquote', { class: 'note-quote', onclick: () => this.jump(n), title: '回到原文' }, n.quote),
      thought,
      n.translation ? h('div', { class: 'note-tr muted' }, `译文：${n.translation}`) : null,
      h('div', { class: 'note-actions' },
        h('button', { class: 'link', onclick: edit }, n.thought.trim() ? '改想法' : '写想法'),
        h('button', { class: 'link', onclick: () => void navigator.clipboard.writeText(`“${n.quote}”（${state.book?.title ?? ''}，${state.pageDisplay(n.pageIndex, n.pageLabel)}）${n.thought.trim() ? '\n' + n.thought.trim() : ''}`).then(() => toast('已复制')) }, '复制'),
        h('button', { class: 'link danger', onclick: () => void deleteWithUndo(n) }, '删除')),
    );
  }
}

/** The menu that opens when you click a mark on the page. */
export function markMenu(a: Annotation, x: number, y: number, onNote: (a: Annotation) => void): void {
  document.querySelector('.mark-menu')?.remove();
  const close = () => { menu.remove(); document.removeEventListener('mousedown', outside, true); document.removeEventListener('keydown', esc, true); };
  const outside = (e: MouseEvent) => { if (!menu.contains(e.target as Node)) close(); };
  const esc = (e: KeyboardEvent) => { if (e.key === 'Escape') close(); };
  const update = async (patch: Partial<Annotation>) => { await state.saveNote({ ...a, ...patch }); close(); };
  const swatches = h('div', { class: 'styles' },
    ...colors.map((c) => h('button', { class: `swatch-btn${a.color === c ? ' on' : ''}`, title: `${colorNames[c]}色`, 'aria-label': `${colorNames[c]}色`, onclick: () => void update({ color: c }) }, h('span', { class: `swatch ${c}` }))),
    ...(['highlight', 'underline', 'strike'] as MarkKind[]).map((k) => h('button', { class: `swatch-btn${a.kind === k ? ' on' : ''}`, title: kindNames[k], 'aria-label': kindNames[k], onclick: () => void update({ kind: k }) }, h('span', { class: `glyph ${k}` }, 'A'))));
  const menu = h('div', { class: 'mark-menu', role: 'menu' },
    a.thought.trim() ? h('div', { class: 'thought' }, a.thought) : null,
    swatches,
    h('div', { class: 'row' },
      h('button', { onclick: () => { close(); onNote(a); } }, a.thought.trim() ? '改想法' : '写想法'),
      h('button', { onclick: () => { void navigator.clipboard.writeText(a.quote).then(() => toast('已复制原文')); close(); } }, '复制原文'),
      h('button', { class: 'danger', onclick: () => { close(); void deleteWithUndo(a); } }, '删除')));
  document.body.append(menu);
  const r = menu.getBoundingClientRect();
  menu.style.left = `${Math.min(x, window.innerWidth - r.width - 8)}px`;
  menu.style.top = `${Math.min(y + 12, window.innerHeight - r.height - 8)}px`;
  setTimeout(() => { document.addEventListener('mousedown', outside, true); document.addEventListener('keydown', esc, true); });
}
