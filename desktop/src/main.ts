// The window: toolbar, outline, PDF view, side panel (查询 / 笔记 / 生词), home screen.
import './styles.css';
import type { Annotation, MarkColor, MarkKind } from '../shared/types';
import { sentenceAround, cleanPdfText, wordCount } from '../shared/sentence';
import { api, errorText, type OpenedFile } from './api';
import { clear, confirmBox, h, modKey, prompt, toast } from './dom';
import { state } from './state';
import { Reader, type SelectionInfo } from './viewer';
import { LookupPanel, type LookupTarget } from './panel';
import { NotesTab, markMenu } from './notes';
import { WordsTab } from './words';
import { openSettings } from './settings';
import { renderWelcome } from './welcome';
import { showAbout, showGuide, showShortcuts } from './guide';
import { annotatedCopy } from './pdfexport';
import { icons } from './icons';

const ico = (name: keyof typeof icons) => h('span', { class: 'ico', html: icons[name] });

// ---------- layout ----------
const app = document.getElementById('app')!;
const pageInput = h('input', { class: 'page-input', type: 'text', 'aria-label': '页码', title: `前往页（${modKey}+G）` });
const pageTotal = h('span', { class: 'muted' });
const zoomLabel = h('button', { class: 'zoom-label', title: '适合宽度', onclick: () => reader.setScale('page-width') }, '100%');
const findInput = h('input', { type: 'search', placeholder: '查找', 'aria-label': '在文档中查找' });
const findCount = h('span', { class: 'muted small find-count' });
const titleEl = h('div', { class: 'doc-title' });

const toolbar = h('header', { class: 'toolbar' },
  h('button', { class: 'tb', title: `目录（${modKey}+T）`, 'aria-label': '目录', onclick: () => toggleOutline() }, ico('outline'), h('span', { class: 'lbl' }, '目录')),
  h('button', { class: 'tb', title: `打开 PDF（${modKey}+O）`, onclick: () => void openDialog() }, ico('open'), h('span', { class: 'lbl' }, '打开')),
  h('button', { class: 'tb', title: '回到首页', onclick: () => void goHome() }, ico('home'), h('span', { class: 'lbl' }, '首页')),
  h('div', { class: 'sep' }),
  h('div', { class: 'pager doc-only' }, pageInput, pageTotal),
  h('div', { class: 'zoom doc-only' },
    h('button', { class: 'tb small', title: `缩小（${modKey}+-）`, 'aria-label': '缩小', onclick: () => reader.zoomBy(1 / 1.15), html: icons.minus }),
    zoomLabel,
    h('button', { class: 'tb small', title: `放大（${modKey}+=）`, 'aria-label': '放大', onclick: () => reader.zoomBy(1.15), html: icons.plus })),
  titleEl,
  h('div', { class: 'find doc-only' }, findInput, findCount),
  h('button', { class: 'tb', title: `设置（${modKey}+,）`, onclick: () => openSettings() }, ico('settings'), h('span', { class: 'lbl' }, '设置')),
  h('button', { class: 'tb', title: '帮助（F1）', onclick: () => showGuide() }, ico('help'), h('span', { class: 'lbl' }, '帮助')),
);

const outlineEl = h('aside', { class: 'outline hidden', 'aria-label': '目录' });
const readerHost = h('main', { class: 'reader-host' });
const welcomeHost = h('div', { class: 'welcome-host' });
const dropHint = h('div', { class: 'drop-hint hidden' }, '松开鼠标打开这个 PDF');

const panel = new LookupPanel({
  mark: (kind, color, thought, translation) => markSelection(kind, color, thought, translation),
  growToSentence: () => growToSentence(),
  openSettings: (s) => openSettings(s),
});
const notesTab = new NotesTab({
  jump: (a) => { reader.scrollToRect(a.pageIndex, a.rects[0]); },
  openAt: (a, path) => void openPath(path).then(() => { if (state.book?.fingerprint === a.fingerprint) reader.scrollToRect(a.pageIndex, a.rects[0]); }),
  exportObsidian: () => void exportObsidian(false),
  exportMarkdown: () => void exportMarkdown(),
  exportPdf: () => void exportPdf(),
});
const wordsTab = new WordsTab((scope) => void exportAnki(scope === 'all'), (term, sentence) => {
  showTab('lookup');
  void panel.show({ text: term, sentence, pageIndex: reader.currentPage - 1, pageLabel: '', context: sentence });
});

const tabButtons = {
  lookup: h('button', { role: 'tab', onclick: () => showTab('lookup') }, '查询'),
  notes: h('button', { role: 'tab', onclick: () => showTab('notes') }, '笔记'),
  words: h('button', { role: 'tab', onclick: () => showTab('words') }, '生词本'),
};
const sidebar = h('aside', { class: 'dd-sidebar', 'aria-label': '侧栏' },
  h('div', { class: 'tabs', role: 'tablist' }, tabButtons.lookup, tabButtons.notes, tabButtons.words),
  h('div', { class: 'tab-body' }, panel.el, notesTab.el, wordsTab.el));

app.append(toolbar, h('div', { class: 'body' }, outlineEl, readerHost, sidebar), welcomeHost, dropHint);
const reader = new Reader(readerHost);
reader.askPassword = (again) => prompt(again ? '密码不对，再试一次' : '这个 PDF 有密码', '输入打开密码（只用来打开这个文件，不会保存）', '', true);
let currentFile: OpenedFile | null = null;

function showTab(tab: keyof typeof tabButtons): void {
  for (const [k, b] of Object.entries(tabButtons)) b.setAttribute('aria-selected', String(k === tab));
  panel.el.classList.toggle('hidden', tab !== 'lookup');
  notesTab.el.classList.toggle('hidden', tab !== 'notes');
  wordsTab.el.classList.toggle('hidden', tab !== 'words');
  if (tab === 'words') void wordsTab.refresh();
}
showTab('lookup');

// ---------- appearance ----------
function applyAppearance(): void {
  const s = state.settings;
  const dark = s.theme === 'dark' || (s.theme === 'system' && matchMedia('(prefers-color-scheme: dark)').matches);
  document.documentElement.dataset.theme = dark ? 'dark' : 'light';
  document.documentElement.classList.toggle('night-pages', s.nightPages);
  document.documentElement.style.setProperty('--ui-scale', String(s.uiScale || 1));
}
matchMedia('(prefers-color-scheme: dark)').addEventListener('change', applyAppearance);
state.on('settings', applyAppearance);

// ---------- home / open ----------
function setDocMode(on: boolean): void {
  document.body.classList.toggle('has-doc', on);
  welcomeHost.classList.toggle('hidden', on);
}

async function goHome(): Promise<void> {
  saveProgress();
  reader.close();
  currentFile = null;
  state.book = null;
  state.notes = [];
  state.emit('notes');
  titleEl.textContent = '';
  document.title = 'DD Reader';
  panel.showEmpty();
  setDocMode(false);
  await renderWelcome(welcomeHost, { open: () => void openDialog(), openSample: () => void openSample(), openPath: (p) => void openPath(p), guide: () => showGuide() });
}

async function openDialog(): Promise<void> {
  const p = await api.openDialog();
  if (p) await openPath(p);
}

async function openSample(): Promise<void> {
  const info = await api.info();
  await openPath(info.samplePath, true);
}

let opening = false;
async function openPath(path: string, isSample = false): Promise<void> {
  if (opening) return;
  opening = true;
  saveProgress();
  try {
    const file = await api.readFile(path);
    setDocMode(true);
    titleEl.textContent = '正在打开…';
    await reader.open(file.data);
    currentFile = file;
    state.book = { fingerprint: file.fingerprint, title: isSample || file.meta?.title.endsWith('（示例）') ? '欢迎使用 DD Reader（示例）' : file.title, path: file.path, pageCount: reader.pageCount };
    titleEl.textContent = state.book.title;
    titleEl.title = file.path;
    document.title = `${state.book.title} — DD Reader`;
    pageTotal.textContent = `/ ${reader.pageCount}`;
    pageInput.value = reader.label(0) || '1';
    renderOutline();
    await state.loadNotes();
    reader.setMarks(state.notes);
    panel.showEmpty();
    if (file.meta) {
      if (file.meta.scale && file.meta.scale !== 'page-width') reader.setScale(file.meta.scale);
      reader.restore({ page: file.meta.lastPage, top: file.meta.lastOffset });
      if (file.meta.lastPage > 1) toast(`接着上次读到的第 ${file.meta.lastPage} 页`, { action: '从头读', onAction: () => reader.goToPage(1) });
    }
    saveProgress();
    reader.container.focus();
    if (!state.settings.seenGuide) { void state.updateSettings({ seenGuide: true }); showGuide(); }
    void checkTextLayer();
  } catch (e) {
    const msg = errorText(e);
    toast(/destroy|PasswordException|password/i.test(msg) ? '没有输入密码，文件没有打开' : `打不开这个文件：${msg}`, { kind: 'error' });
    if (!currentFile) void goHome();
  } finally {
    opening = false;
  }
}

/** Scanned PDFs have no text layer; tell the reader once why lookup does nothing. */
async function checkTextLayer(): Promise<void> {
  if (!reader.doc) return;
  try {
    let chars = 0;
    for (let i = 1; i <= Math.min(3, reader.pageCount); i++) {
      const tc = await (await reader.doc.getPage(i)).getTextContent();
      chars += tc.items.reduce((n, it: any) => n + (it.str?.length ?? 0), 0);
    }
    if (chars < 20) toast('这个 PDF 像是扫描件，页面上没有文字，不能查词和高亮。', { ms: 9000 });
  } catch { /* ignore */ }
}

let progressTimer = 0;
function saveProgress(): void {
  if (!state.book || !reader.doc) return;
  const loc = reader.location();
  const meta = state.bookMeta({ lastPage: loc.page, lastOffset: loc.top, scale: reader.scaleValue });
  if (meta) void api.updateBook(meta);
}
reader.onScroll = () => { clearTimeout(progressTimer); progressTimer = window.setTimeout(saveProgress, 800); };
window.addEventListener('beforeunload', saveProgress);

reader.onPageChange = (page) => { if (document.activeElement !== pageInput) pageInput.value = reader.label(page - 1) || String(page); };
reader.onScaleChange = (scale) => { zoomLabel.textContent = `${Math.round(scale * 100)}%`; };
reader.onMarkClick = (a, x, y) => markMenu(a, x, y, (n) => editThought(n));
pageInput.addEventListener('keydown', (e) => {
  if (e.key !== 'Enter' || !reader.doc || opening) return;
  const p = reader.resolvePage(pageInput.value);
  if (p) { reader.goToPage(p); reader.container.focus(); } else toast(`没有「${pageInput.value}」这一页`);
});
pageInput.addEventListener('focus', () => pageInput.select());

// ---------- outline ----------
function renderOutline(): void {
  clear(outlineEl);
  outlineEl.append(h('div', { class: 'outline-head' }, '目录'));
  if (!reader.outline?.length) { outlineEl.append(h('p', { class: 'muted pad' }, '这个 PDF 没有目录。')); return; }
  const build = (items: any[], depth: number): HTMLElement => h('ul', {}, ...items.map((it) => {
    const li = h('li', {}, h('button', { class: 'outline-item', style: { paddingLeft: `${8 + depth * 14}px` }, title: it.title, onclick: () => void reader.goToOutline(it.dest) }, it.title || '（无标题）'));
    if (it.items?.length) li.append(build(it.items, depth + 1));
    return li;
  }));
  outlineEl.append(build(reader.outline, 0));
}
function toggleOutline(): void { if (state.book) outlineEl.classList.toggle('hidden'); }

// ---------- find ----------
let findTimer = 0;
findInput.addEventListener('input', () => { clearTimeout(findTimer); findTimer = window.setTimeout(() => { if (findInput.value.trim()) reader.find(findInput.value); else { reader.clearFind(); findCount.textContent = ''; } }, 250); });
findInput.addEventListener('keydown', (e) => {
  if (e.key === 'Enter') reader.find(findInput.value, true, e.shiftKey);
  if (e.key === 'Escape') { findInput.value = ''; reader.clearFind(); findCount.textContent = ''; reader.container.focus(); }
});
reader.onFindResult = (cur, total, st) => {
  if (st === 1) findCount.textContent = '没找到';
  else if (total) findCount.textContent = `${cur} / ${total}`;
};

// ---------- selection → lookup ----------
let lastSelection: SelectionInfo | null = null;

async function targetFrom(sel: SelectionInfo): Promise<LookupTarget> {
  const pageText = reader.pageText(sel.pageIndex);
  let sentence = '';
  let context = '';
  if (pageText) {
    const [s, e] = sentenceAround(pageText, sel.start, Math.max(sel.end, sel.start + 1));
    sentence = pageText.slice(s, e);
    context = pageText.slice(Math.max(0, sel.start - 400), Math.min(pageText.length, sel.end + 400));
  }
  return { text: sel.text, sentence, pageIndex: sel.pageIndex, pageLabel: reader.label(sel.pageIndex), context };
}

async function lookUpSelection(): Promise<void> {
  const sel = reader.selection();
  if (!sel) return;
  lastSelection = sel;
  showTab('lookup');
  await panel.show(await targetFrom(sel));
}

function growToSentence(): void {
  const sel = reader.selection() ?? lastSelection;
  if (!sel) return;
  const text = reader.pageText(sel.pageIndex);
  const [s, e] = sentenceAround(text, sel.start, Math.max(sel.end, sel.start + 1));
  if (reader.selectOffsets(sel.pageIndex, s, e)) void lookUpSelection();
}

reader.container.addEventListener('dblclick', () => {
  if (!state.settings.lookupOnDoubleClick) return;
  setTimeout(() => void lookUpSelection(), 0);
});
// Hold Ctrl and point at a word to look it up without clicking (like ⌥ on the Mac app).
let hoverWord = '';
let hoverTimer = 0;
let lastWheel = 0;
reader.container.addEventListener('wheel', () => { lastWheel = Date.now(); }, { passive: true });
reader.container.addEventListener('mousemove', (e) => {
  if (!e.ctrlKey || !state.settings.lookupOnHover || e.buttons || Date.now() - lastWheel < 600) { hoverWord = ''; return; }
  clearTimeout(hoverTimer);
  hoverTimer = window.setTimeout(() => {
    const pos = (document as any).caretRangeFromPoint?.(e.clientX, e.clientY) as Range | null;
    const node = pos?.startContainer;
    if (!pos || !node || node.nodeType !== Node.TEXT_NODE || !(node.parentElement?.closest('.textLayer'))) return;
    const text = (node as Text).data;
    let a = pos.startOffset, b = pos.startOffset;
    while (a > 0 && /[\p{L}'’-]/u.test(text[a - 1]!)) a--;
    while (b < text.length && /[\p{L}'’-]/u.test(text[b]!)) b++;
    const word = text.slice(a, b).replace(/^['’-]+|['’-]+$/g, '');
    if (!word || word === hoverWord) return;
    hoverWord = word;
    const range = document.createRange();
    range.setStart(node, a);
    range.setEnd(node, b);
    const sel = window.getSelection()!;
    sel.removeAllRanges();
    sel.addRange(range);
    void lookUpSelection();
  }, 60);
});
document.addEventListener('keyup', (e) => { if (e.key === 'Control') hoverWord = ''; });

let downAt = { x: 0, y: 0, t: 0 };
reader.container.addEventListener('mousedown', (e) => { downAt = { x: e.clientX, y: e.clientY, t: Date.now() }; });
reader.container.addEventListener('mouseup', (e) => {
  if (!state.settings.lookupOnSelect || e.detail >= 2) return;
  const moved = Math.hypot(e.clientX - downAt.x, e.clientY - downAt.y);
  if (moved < 4) return;
  setTimeout(() => { const s = window.getSelection(); if (s && !s.isCollapsed) void lookUpSelection(); }, 0);
});

// ---------- marks & notes ----------
async function markSelection(kind: MarkKind, color: MarkColor, thought?: string, translation?: string): Promise<void> {
  const sel = reader.selection() ?? lastSelection;
  if (!sel || !state.book) { toast('先在页面上选中一段文字'); return; }
  if (!sel.rects.length) { toast('这段文字的位置拿不到，换一段试试'); return; }
  const now = new Date().toISOString();
  const quote = cleanPdfText(sel.text);
  // The same passage marked again changes the old mark instead of stacking a second one.
  const same = state.notes.find((n) => n.pageIndex === sel.pageIndex && n.quote === quote);
  const a: Annotation = same ? { ...same, kind, color, thought: thought ?? same.thought, translation: translation ?? same.translation } : {
    id: crypto.randomUUID(), fingerprint: state.book.fingerprint, pageIndex: sel.pageIndex, pageLabel: reader.label(sel.pageIndex),
    rects: sel.rects, kind, color, quote, thought: thought ?? '', translation: translation && wordCount(quote) > 3 ? translation : undefined,
    translationSource: translation ? state.settings.ai.model : undefined, chapter: await reader.chapterFor(sel.pageIndex), createdAt: now, updatedAt: now,
  };
  await state.saveNote(a);
  window.getSelection()?.removeAllRanges();
  lastSelection = null;
  toast(thought?.trim() ? '已保存笔记' : same ? '已更改标记' : '已高亮', { action: '撤销', onAction: () => void (same ? state.saveNote(same) : state.deleteNote(a.id)) });
}

async function editThought(a: Annotation): Promise<void> {
  const text = await prompt(a.thought.trim() ? '改想法' : '写想法', `「${a.quote.slice(0, 60)}${a.quote.length > 60 ? '…' : ''}」`, a.thought);
  if (text === null) return;
  await state.saveNote({ ...a, thought: text });
}

state.on('notes', () => { if (reader.doc) reader.setMarks(state.notes); });

// ---------- exports ----------
async function ensureFolder(purpose: 'obsidian' | 'anki'): Promise<boolean> {
  const s = state.settings;
  if (purpose === 'obsidian' ? s.obsidianVault : s.ankiFolder) return true;
  toast(purpose === 'obsidian' ? '先选一下 Obsidian 库文件夹' : '先选一下生词卡放在哪个文件夹');
  const r = await api.chooseFolder(purpose);
  await state.loadSettings();
  return !!r;
}

async function exportObsidian(all: boolean): Promise<void> {
  if (!all && !state.book) return;
  if (!(await ensureFolder('obsidian'))) return;
  try {
    const results = await api.exportObsidian(all ? 'all' : state.book!.fingerprint);
    const first = results[0]!;
    const n = results.reduce((s, r) => s + r.notes, 0);
    toast(all ? `已导出 ${results.length} 本书、${n} 条笔记到 Obsidian` : `已${first.created ? '导出' : '更新'} ${n} 条笔记到「${first.file.split(/[\\/]/).pop()}」`,
      { kind: 'ok', action: '在文件夹中显示', onAction: () => void api.showItem(first.file) });
  } catch (e) { toast(errorText(e), { kind: 'error' }); }
}

async function exportMarkdown(): Promise<void> {
  if (!state.book) return;
  try {
    const r = await api.exportMarkdown(state.book.fingerprint);
    if (r) toast(`已存 ${r.notes} 条笔记`, { kind: 'ok', action: '在文件夹中显示', onAction: () => void api.showItem(r.file) });
  } catch (e) { toast(errorText(e), { kind: 'error' }); }
}

async function exportAnki(all: boolean): Promise<void> {
  if (!all && !state.book) { all = true; }
  if (!(await ensureFolder('anki'))) return;
  try {
    const r = await api.exportAnki(all ? 'all' : state.book!.fingerprint);
    toast(`已导出 ${r.cards} 张生词卡。在 Anki 里选「文件 › 导入」打开这个文件。`, { kind: 'ok', ms: 9000, action: '在文件夹中显示', onAction: () => void api.showItem(r.file) });
  } catch (e) { toast(errorText(e), { kind: 'error' }); }
}

async function exportPdf(): Promise<void> {
  if (!currentFile || !state.book) return;
  if (!state.notes.length) { toast('这本书还没有标记'); return; }
  try {
    let result: Awaited<ReturnType<typeof annotatedCopy>>;
    try { result = await annotatedCopy(currentFile.data.slice(), state.notes); } catch (e) {
      if (/encrypt/i.test(errorText(e))) { toast('这个 PDF 有密码保护，不能另存带批注的副本。可以导出到 Obsidian 或 Markdown。', { kind: 'error' }); return; }
      throw e;
    }
    const { bytes, written } = result;
    const r = await api.savePdf(`${state.book.title}（批注）.pdf`, bytes, currentFile.path);
    if (r) toast(`已导出带 ${written} 处标记的 PDF，原文件没有改动`, { kind: 'ok', action: '在文件夹中显示', onAction: () => void api.showItem(r.file) });
  } catch (e) { toast(`导出失败：${errorText(e)}`, { kind: 'error' }); }
}

// ---------- menu commands & keys ----------
const commands: Record<string, () => void> = {
  open: () => void openDialog(),
  'open-sample': () => void openSample(),
  home: () => void goHome(),
  'export-obsidian': () => void exportObsidian(false),
  'export-obsidian-all': () => void exportObsidian(true),
  'export-markdown': () => void exportMarkdown(),
  'export-pdf': () => void exportPdf(),
  'export-anki': () => void exportAnki(false),
  'export-anki-all': () => void exportAnki(true),
  settings: () => openSettings(),
  find: () => { if (state.book) { findInput.focus(); findInput.select(); } },
  'toggle-outline': () => toggleOutline(),
  'show-notes': () => { showTab('notes'); notesTab.focusSearch(); },
  'show-words': () => showTab('words'),
  'zoom-in': () => reader.zoomBy(1.15),
  'zoom-out': () => reader.zoomBy(1 / 1.15),
  'zoom-fit': () => reader.setScale('page-width'),
  goto: () => { if (state.book) { pageInput.focus(); pageInput.select(); } },
  back: () => { reader.goBack(); },
  forward: () => { reader.goForward(); },
  'toggle-night': () => void state.updateSettings({ nightPages: !state.settings.nightPages }),
  lookup: () => void lookUpSelection(),
  sentence: () => growToSentence(),
  highlight: () => void markSelection(state.settings.markKind, state.settings.markColor),
  note: () => { void lookUpSelection().then(() => panel.openComposer()); },
  'copy-citation': () => panel.copyCitation(reader.selection()?.text),
  'toggle-dblclick': () => void state.updateSettings({ lookupOnDoubleClick: !state.settings.lookupOnDoubleClick }),
  'toggle-select': () => void state.updateSettings({ lookupOnSelect: !state.settings.lookupOnSelect }),
  guide: () => showGuide(),
  shortcuts: () => showShortcuts(),
  about: () => void showAbout(),
};
api.on('menu', (id: string) => commands[id]?.());
api.on('open-path', (p: string) => void openPath(p));

document.addEventListener('keydown', (e) => {
  const typing = (e.target as HTMLElement).closest('input, textarea, select, [contenteditable]');
  if (e.key === 'Escape' && !typing) {
    window.getSelection()?.removeAllRanges();
    document.querySelector('.mark-menu')?.remove();
    panel.showEmpty();
  }
  if (e.key === 'F1') { e.preventDefault(); showGuide(); }
});

// ---------- drag & drop ----------
let dragDepth = 0;
window.addEventListener('dragenter', (e) => { if (e.dataTransfer?.types.includes('Files')) { dragDepth++; dropHint.classList.remove('hidden'); } });
window.addEventListener('dragleave', () => { if (--dragDepth <= 0) { dragDepth = 0; dropHint.classList.add('hidden'); } });
window.addEventListener('dragover', (e) => e.preventDefault());
window.addEventListener('drop', (e) => {
  e.preventDefault();
  dragDepth = 0;
  dropHint.classList.add('hidden');
  const file = e.dataTransfer?.files[0];
  if (!file) return;
  if (!file.name.toLowerCase().endsWith('.pdf')) { toast('只能打开 PDF 文件'); return; }
  void openPath(api.pathForFile(file));
});

// ---------- start ----------
void (async () => {
  await state.loadSettings();
  applyAppearance();
  await goHome();
  void api.dictReady().catch((e) => toast(`词典加载失败：${errorText(e)}`, { kind: 'error' }));
})();

void confirmBox;
