// The home screen: open a PDF, try the sample, or pick up a recent book where you left off.
import { api } from './api';
import { clear, h, modKey, toast } from './dom';

export interface WelcomeActions {
  open(): void;
  openSample(): void;
  openPath(path: string): void;
  guide(): void;
}

export async function renderWelcome(host: HTMLElement, actions: WelcomeActions): Promise<void> {
  clear(host);
  const recent = h('div', { class: 'recent' });
  host.append(h('div', { class: 'welcome' },
    h('div', { class: 'hero' },
      h('img', { src: './icon.png', alt: '', class: 'logo' }),
      h('h1', {}, 'DD Reader'),
      h('p', { class: 'tagline' }, '读英文 PDF：双击查词，拖选看翻译，随手记笔记。'),
      h('div', { class: 'row center' },
        h('button', { class: 'primary big', onclick: actions.open }, '打开 PDF'),
        h('button', { class: 'big', onclick: actions.openSample }, '先用示例试试')),
      h('p', { class: 'muted' }, `也可以把 PDF 文件拖到这个窗口里 · ${modKey}+O 打开 · F1 快速上手`)),
    recent));
  const books = await api.listBooks().catch(() => []);
  if (!books.length) return;
  recent.append(h('h2', {}, '最近读过'));
  const grid = h('div', { class: 'book-grid' });
  for (const b of books.slice(0, 12)) {
    const pct = b.pageCount ? Math.round(((b.lastPage - 1 + b.lastOffset) / b.pageCount) * 100) : 0;
    grid.append(h('div', { class: `book${b.exists ? '' : ' missing'}` },
      h('button', {
        class: 'book-open', title: b.exists ? b.path : `找不到文件：${b.path}`,
        onclick: () => (b.exists ? actions.openPath(b.path) : toast('找不到这个文件，可能被移动或删除了。重新打开它，笔记会自动接上。')),
      },
        h('div', { class: 'book-title' }, b.title),
        h('div', { class: 'progress', 'aria-label': `读到 ${pct}%` }, h('div', { style: { width: `${Math.min(100, Math.max(2, pct))}%` } })),
        h('div', { class: 'muted small' }, b.exists ? `读到第 ${b.lastPage} 页 / 共 ${b.pageCount} 页` : '文件不在原来的位置')),
      h('button', { class: 'link small forget', title: '从列表里去掉（笔记会保留）', onclick: async () => { await api.forgetBook(b.fingerprint); void renderWelcome(host, actions); } }, '去掉')));
  }
  recent.append(grid);
}
