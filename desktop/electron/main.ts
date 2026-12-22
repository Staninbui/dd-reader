// DD Reader for Windows and Linux: the main process. It owns files, the dictionary, local
// data and network requests; the window only draws and asks through the preload bridge.
import { app, BrowserWindow, dialog, ipcMain, Menu, net, session, shell, type MenuItemConstructorOptions } from 'electron';
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, readdirSync, readFileSync, statSync, writeFileSync, renameSync } from 'node:fs';
import { extname, join } from 'node:path';
import { gunzipSync } from 'node:zlib';
import { Dictionary } from '../shared/dict';
import * as obsidian from '../shared/obsidian';
import * as anki from '../shared/anki';
import * as wiki from '../shared/wiktionary';
import { bookTitleFromPath } from '../shared/format';
import type { Annotation, BookMeta, Settings, VocabularyContext } from '../shared/types';
import * as store from './store';
import * as ai from './ai';

const isDev = !app.isPackaged && process.env.DDREADER_DEV === '1';
let win: BrowserWindow | null = null;
let pendingOpen: string | null = null;

// ---------- resources ----------
const resourcesDir = () => (app.isPackaged ? process.resourcesPath : join(__dirname, '..', '..', 'resources'));

let dict: Dictionary | null = null;
let dictLoading: Promise<Dictionary> | null = null;
function dictionary(): Promise<Dictionary> {
  if (dict) return Promise.resolve(dict);
  if (!dictLoading) {
    dictLoading = new Promise((resolve, reject) => {
      setImmediate(() => {
        try {
          const text = gunzipSync(readFileSync(join(resourcesDir(), 'dict', 'ecdict.tsv.gz'))).toString('utf8');
          dict = new Dictionary(text);
          resolve(dict);
        } catch (e) { reject(e); }
      });
    });
  }
  return dictLoading;
}

// ---------- files ----------
function pdfPathFromArgs(argv: string[]): string | null {
  for (const a of argv.slice(1)) {
    if (a.startsWith('-')) continue;
    if (extname(a).toLowerCase() === '.pdf' && existsSync(a)) return a;
  }
  return null;
}

function readPdf(path: string) {
  const data = readFileSync(path);
  if (data.subarray(0, 1024).indexOf('%PDF') < 0) throw new Error('这个文件不是 PDF');
  const fingerprint = createHash('sha256').update(data).digest('hex');
  return { data: new Uint8Array(data.buffer, data.byteOffset, data.byteLength), fingerprint, path, title: bookTitleFromPath(path), meta: store.getBook(fingerprint) ?? null };
}

function sendToWindow(channel: string, ...args: unknown[]) {
  win?.webContents.send(channel, ...args);
}

function openPath(path: string) {
  if (!win) { pendingOpen = path; return; }
  sendToWindow('open-path', path);
}

// ---------- exports ----------
function exportBookFor(fp: string): obsidian.ExportBook | null {
  const notes = store.listAnnotations(fp);
  if (!notes.length) return null;
  const meta = store.getBook(fp);
  return { fingerprint: fp, title: meta?.title ?? '未命名文档', pageCount: meta?.pageCount ?? 1, notes: obsidian.sortForReading(notes) };
}

function writeObsidian(book: obsidian.ExportBook, s: Settings): { file: string; created: boolean } {
  const vault = s.obsidianVault;
  if (!vault) throw new Error('还没选 Obsidian 库文件夹');
  if (!existsSync(vault) || !statSync(vault).isDirectory()) throw new Error(`找不到 Obsidian 库文件夹：${vault}。可能被移动或改名了，请重新选择。`);
  const parts = s.obsidianSubfolder.split(/[\\/]/).map((p) => obsidian.safeName(p, '')).filter(Boolean);
  const folder = join(vault, ...parts);
  mkdirSync(folder, { recursive: true });
  let target: string | null = null;
  let existing: string | null = null;
  for (const name of readdirSync(folder).sort()) {
    if (!name.toLowerCase().endsWith('.md')) continue;
    try {
      const text = readFileSync(join(folder, name), 'utf8');
      if (obsidian.ownerFingerprint(text) === book.fingerprint && obsidian.ownedRange(text)) { target = join(folder, name); existing = text; break; }
    } catch { /* unreadable file: skip */ }
  }
  if (!target) {
    for (let attempt = 1; attempt <= 50 && !target; attempt++) {
      const candidate = join(folder, obsidian.fileName(book.title, attempt));
      if (!existsSync(candidate)) target = candidate;
    }
  }
  if (!target) throw new Error(`库里已经有很多叫「${obsidian.safeName(book.title)}」的文件`);
  const text = obsidian.document(existing, book, s.obsidianIncludeTranslation);
  const tmp = `${target}.tmp`;
  writeFileSync(tmp, text, 'utf8');
  renameSync(tmp, target);
  return { file: target, created: existing === null };
}

async function chooseFolder(title: string, current?: string): Promise<string | null> {
  const r = await dialog.showOpenDialog(win!, { title, defaultPath: current || app.getPath('documents'), properties: ['openDirectory', 'createDirectory'] });
  return r.canceled || !r.filePaths[0] ? null : r.filePaths[0];
}

// ---------- AI requests in flight ----------
const running = new Map<string, AbortController>();

// ---------- IPC ----------
function registerIPC() {
  ipcMain.handle('app:info', () => ({
    version: app.getVersion(), platform: process.platform, dataDir: store.dataDir(), keyEncrypted: store.keyIsEncrypted(),
    samplePath: join(resourcesDir(), 'sample', 'welcome.pdf'),
  }));
  ipcMain.handle('file:open-dialog', async () => {
    const r = await dialog.showOpenDialog(win!, { title: '打开 PDF', filters: [{ name: 'PDF', extensions: ['pdf'] }], properties: ['openFile'] });
    return r.canceled ? null : r.filePaths[0] ?? null;
  });
  ipcMain.handle('file:read', (_e, path: string) => readPdf(path));
  ipcMain.handle('file:exists', (_e, path: string) => existsSync(path));

  ipcMain.handle('dict:ready', async () => (await dictionary()).size);
  ipcMain.handle('dict:lookup', async (_e, term: string) => (await dictionary()).lookup(term));
  ipcMain.handle('dict:gloss', async (_e, words: string[]) => {
    const d = await dictionary();
    return words.slice(0, 200).map((w) => d.gloss(w));
  });

  ipcMain.handle('settings:get', () => store.getSettings());
  ipcMain.handle('settings:set', (_e, patch: Partial<Settings>) => {
    const s = store.setSettings(patch);
    buildMenu();
    return s;
  });
  ipcMain.handle('settings:set-key', (_e, key: string) => { store.setAIKey(key); return store.getSettings(); });

  ipcMain.handle('notes:list', (_e, fp?: string) => store.listAnnotations(fp));
  ipcMain.handle('notes:save', (_e, a: Annotation) => store.saveAnnotation(a));
  ipcMain.handle('notes:delete', (_e, id: string) => store.deleteAnnotation(id));

  ipcMain.handle('books:list', () => store.listBooks().map((b) => ({ ...b, exists: existsSync(b.path) })));
  ipcMain.handle('books:update', (_e, meta: BookMeta) => store.updateBook(meta));
  ipcMain.handle('books:forget', (_e, fp: string) => store.forgetBook(fp));

  ipcMain.handle('vocab:list', () => store.listVocabulary());
  ipcMain.handle('vocab:record', (_e, term: string, definition: string, source: string, ctx: VocabularyContext | null,
    ety?: { text: string; source: string; link?: string }) => store.recordVocabulary(term, definition, source, ctx, ety));
  ipcMain.handle('vocab:forget', (_e, key: string) => store.forgetWord(key));

  ipcMain.handle('export:choose-folder', async (_e, purpose: 'obsidian' | 'anki') => {
    const s = store.getSettings();
    const folder = await chooseFolder(purpose === 'obsidian' ? '选择 Obsidian 库文件夹' : '选择生词卡存放文件夹', purpose === 'obsidian' ? s.obsidianVault : s.ankiFolder);
    if (!folder) return null;
    const looksLikeVault = existsSync(join(folder, '.obsidian'));
    store.setSettings(purpose === 'obsidian' ? { obsidianVault: folder } : { ankiFolder: folder });
    return { folder, looksLikeVault };
  });
  ipcMain.handle('export:obsidian', (_e, fp: string | 'all') => {
    const s = store.getSettings();
    const fps = fp === 'all' ? [...new Set(store.listAnnotations().map((a) => a.fingerprint))] : [fp];
    const results = [];
    for (const f of fps) {
      const book = exportBookFor(f);
      if (book) results.push({ ...writeObsidian(book, s), notes: book.notes.length, title: book.title });
    }
    if (!results.length) throw new Error(fp === 'all' ? '还没有笔记可以导出' : '这本书还没有笔记');
    return results;
  });
  ipcMain.handle('export:anki', (_e, fp: string | 'all') => {
    const s = store.getSettings();
    if (!s.ankiFolder) throw new Error('还没选生词卡存放文件夹');
    if (!existsSync(s.ankiFolder)) throw new Error(`找不到文件夹：${s.ankiFolder}`);
    let words = store.listVocabulary();
    let fileName = anki.defaultFileName;
    if (fp !== 'all') {
      words = words.filter((w) => w.contexts.some((c) => c.fingerprint === fp));
      const title = store.getBook(fp)?.title ?? '本书';
      fileName = `DD Reader 生词卡 · ${obsidian.safeName(title)}.txt`;
    }
    if (!words.length) throw new Error('还没有查过的生词');
    const file = join(s.ankiFolder, fileName);
    const created = !existsSync(file);
    writeFileSync(file, anki.file(words, s.ankiDeck), 'utf8');
    return { file, created, cards: words.length };
  });
  ipcMain.handle('export:markdown', async (_e, fp: string) => {
    const book = exportBookFor(fp);
    if (!book) throw new Error('这本书还没有笔记');
    const r = await dialog.showSaveDialog(win!, { title: '导出笔记为 Markdown', defaultPath: join(app.getPath('documents'), obsidian.fileName(book.title)), filters: [{ name: 'Markdown', extensions: ['md'] }] });
    if (r.canceled || !r.filePath) return null;
    writeFileSync(r.filePath, obsidian.document(null, book, true), 'utf8');
    return { file: r.filePath, notes: book.notes.length };
  });
  ipcMain.handle('export:save-pdf', async (_e, defaultName: string, bytes: Uint8Array, sourcePath: string) => {
    const r = await dialog.showSaveDialog(win!, { title: '导出带批注的 PDF', defaultPath: join(sourcePath ? join(sourcePath, '..') : app.getPath('documents'), defaultName), filters: [{ name: 'PDF', extensions: ['pdf'] }] });
    if (r.canceled || !r.filePath) return null;
    if (sourcePath && r.filePath === sourcePath) throw new Error('不能覆盖原文件，请换个名字');
    writeFileSync(r.filePath, Buffer.from(bytes));
    return { file: r.filePath };
  });

  ipcMain.handle('shell:open-external', (_e, url: string) => {
    if (/^https:\/\//.test(url)) return shell.openExternal(url);
    return false;
  });
  ipcMain.handle('shell:show-item', (_e, path: string) => shell.showItemInFolder(path));

  ipcMain.handle('ai:detect-local', () => ai.detectLocal());
  ipcMain.handle('ai:models', (_e, baseURL: string, useStoredKey: boolean) => {
    const bad = ai.checkBaseURL(baseURL);
    if (bad) throw new Error(bad);
    return ai.listModels(baseURL, useStoredKey ? store.getAIKey() : '');
  });
  ipcMain.handle('ai:start', (e, id: string, kind: 'translate' | 'explain-simple' | 'explain-expert' | 'chat', payload: { text: string; context?: string; messages?: ai.ChatMessage[] }) => {
    const s = store.getSettings();
    const messages = kind === 'translate' ? ai.translatePrompt(payload.text, s.translateTo)
      : kind === 'chat' ? payload.messages ?? []
      : ai.explainPrompt(payload.text, payload.context ?? '', s.translateTo, kind === 'explain-simple' ? 'simple' : 'expert');
    const ctl = new AbortController();
    running.set(id, ctl);
    ai.chat(s.ai, store.getAIKey(), messages, (t) => e.sender.send('ai:chunk', id, t), ctl.signal)
      .then((all) => e.sender.send('ai:done', id, all, null))
      .catch((err: Error) => e.sender.send('ai:done', id, '', ctl.signal.aborted ? '已停止' : friendlyNetError(err)))
      .finally(() => running.delete(id));
    return true;
  });
  ipcMain.handle('ai:stop', (_e, id: string) => { running.get(id)?.abort(); });

  ipcMain.handle('audio:pronounce', async (_e, word: string) => {
    if (!store.getSettings().onlinePronunciation) throw new Error('联网发音没有打开');
    const w = word.trim().toLowerCase();
    if (!/^[a-z][a-z'-]{0,40}$/.test(w)) return null;
    const res = await net.fetch(`https://api.dictionaryapi.dev/api/v2/entries/en/${encodeURIComponent(w)}`);
    if (!res.ok) return null;
    const body = (await res.json()) as { phonetics?: { audio?: string }[] }[];
    const urls = body.flatMap((e) => e.phonetics ?? []).map((p) => p.audio ?? '').filter((u) => /^https:\/\//.test(u));
    const url = urls.find((u) => /-us\.mp3$/.test(u)) ?? urls[0];
    if (!url) return null;
    const host = new URL(url).hostname;
    if (!/(^|\.)(wikimedia\.org|dictionaryapi\.dev)$/.test(host)) return null;
    const audio = await net.fetch(url);
    if (!audio.ok) return null;
    return { data: new Uint8Array(await audio.arrayBuffer()), credit: 'dictionaryapi.dev · Wikimedia Commons' };
  });
  ipcMain.handle('wiktionary:etymology', async (_e, term: string) => {
    if (!store.getSettings().onlineWiktionary) throw new Error('联网查词源没有打开');
    const t = term.trim();
    if (!wiki.isQueryable(t)) return null;
    const get = async (url: string) => {
      const res = await net.fetch(url, { headers: { 'User-Agent': 'DDReader/1.0 (desktop reader)' } });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      return res.json();
    };
    for (const page of t === t.toLowerCase() ? [t] : [t, t.toLowerCase()]) {
      const sections = wiki.etymologySections(await get(wiki.apiURL({ page, prop: 'sections', redirects: '1' })));
      if (!sections || !sections.indexes.length) continue;
      const parts: string[] = [];
      const idx = sections.indexes.slice(0, 3);
      for (const [pos, index] of idx.entries()) {
        const reply = (await get(wiki.apiURL({ page: sections.title, prop: 'text', section: index, disableeditsection: '1', disablelimitreport: '1', disabletoc: '1' }))) as { parse?: { text?: string } };
        const text = reply.parse?.text ? wiki.sectionText(reply.parse.text) : null;
        if (text) parts.push(idx.length > 1 ? `词源 ${pos + 1}：${text}` : text);
      }
      if (parts.length) return { text: parts.join('\n\n'), source: wiki.sourceLabel, link: wiki.pageURL(sections.title) };
    }
    return null;
  });
}

function friendlyNetError(err: Error): string {
  const m = err.message || String(err);
  if (/ECONNREFUSED|ERR_CONNECTION_REFUSED/.test(m)) return '连不上 AI 服务。本机模型请先打开 Ollama 或 LM Studio。';
  if (/ENOTFOUND|ERR_NAME_NOT_RESOLVED|ERR_INTERNET_DISCONNECTED/.test(m)) return '连不上网络，请检查网络或服务地址。';
  return m;
}

// ---------- menu ----------
function buildMenu() {
  const s = store.getSettings();
  const cmd = (id: string) => () => sendToWindow('menu', id);
  const template: MenuItemConstructorOptions[] = [
    {
      label: '文件',
      submenu: [
        { label: '打开 PDF…', accelerator: 'CmdOrCtrl+O', click: cmd('open') },
        { label: '打开示例文档', click: cmd('open-sample') },
        { label: '回到首页', accelerator: 'CmdOrCtrl+Shift+W', click: cmd('home') },
        { type: 'separator' },
        { label: '导出本书笔记到 Obsidian', accelerator: 'CmdOrCtrl+Shift+E', click: cmd('export-obsidian') },
        { label: '导出全部笔记到 Obsidian', click: cmd('export-obsidian-all') },
        { label: '导出本书笔记为 Markdown 文件…', click: cmd('export-markdown') },
        { label: '导出带批注的 PDF…', click: cmd('export-pdf') },
        { type: 'separator' },
        { label: '导出全部生词卡到 Anki', accelerator: 'CmdOrCtrl+Alt+E', click: cmd('export-anki-all') },
        { label: '导出本书生词卡到 Anki', click: cmd('export-anki') },
        { type: 'separator' },
        { label: '设置…', accelerator: 'CmdOrCtrl+,', click: cmd('settings') },
        { type: 'separator' },
        { role: 'quit', label: '退出' },
      ],
    },
    {
      label: '编辑',
      submenu: [
        { role: 'undo', label: '撤销' }, { role: 'redo', label: '重做' }, { type: 'separator' },
        { role: 'cut', label: '剪切' }, { role: 'copy', label: '拷贝' }, { role: 'paste', label: '粘贴' }, { role: 'selectAll', label: '全选' },
        { type: 'separator' },
        { label: '查找…', accelerator: 'CmdOrCtrl+F', click: cmd('find') },
      ],
    },
    {
      label: '查看',
      submenu: [
        { label: '目录', accelerator: 'CmdOrCtrl+T', click: cmd('toggle-outline') },
        { label: '笔记', accelerator: 'CmdOrCtrl+Shift+L', click: cmd('show-notes') },
        { label: '生词本', accelerator: 'CmdOrCtrl+Shift+V', click: cmd('show-words') },
        { type: 'separator' },
        { label: '放大', accelerator: 'CmdOrCtrl+=', click: cmd('zoom-in') },
        { label: '缩小', accelerator: 'CmdOrCtrl+-', click: cmd('zoom-out') },
        { label: '适合宽度', accelerator: 'CmdOrCtrl+0', click: cmd('zoom-fit') },
        { label: '前往页…', accelerator: 'CmdOrCtrl+G', click: cmd('goto') },
        { label: '后退', accelerator: 'Alt+Left', click: cmd('back') },
        { label: '前进', accelerator: 'Alt+Right', click: cmd('forward') },
        { type: 'separator' },
        { label: '夜间阅读（页面变暗）', type: 'checkbox', checked: s.nightPages, click: cmd('toggle-night') },
        { role: 'togglefullscreen', label: '全屏' },
        ...(isDev || process.env.DDREADER_DEVTOOLS === '1' ? [{ role: 'toggleDevTools' as const, label: '开发者工具' }] : []),
      ],
    },
    {
      label: '查询',
      submenu: [
        { label: '查询选中的文字', accelerator: 'CmdOrCtrl+D', click: cmd('lookup') },
        { label: '扩展到整句', accelerator: 'CmdOrCtrl+Shift+D', click: cmd('sentence') },
        { label: '高亮选中的文字', accelerator: 'CmdOrCtrl+Shift+H', click: cmd('highlight') },
        { label: '记一笔', accelerator: 'CmdOrCtrl+Shift+N', click: cmd('note') },
        { label: '复制引用（带书名页码）', accelerator: 'CmdOrCtrl+Shift+C', click: cmd('copy-citation') },
        { type: 'separator' },
        { label: '双击即查词', type: 'checkbox', checked: s.lookupOnDoubleClick, click: cmd('toggle-dblclick') },
        { label: '拖选松手即查询', type: 'checkbox', checked: s.lookupOnSelect, click: cmd('toggle-select') },
      ],
    },
    {
      label: '帮助',
      submenu: [
        { label: '快速上手', accelerator: 'F1', click: cmd('guide') },
        { label: '快捷键一览', click: cmd('shortcuts') },
        { label: '打开数据文件夹', click: () => shell.openPath(store.dataDir()) },
        { label: '项目主页', click: () => shell.openExternal('https://github.com/Staninbui/dd-reader') },
        { type: 'separator' },
        { label: '关于 DD Reader', click: cmd('about') },
      ],
    },
  ];
  Menu.setApplicationMenu(Menu.buildFromTemplate(template));
}

// ---------- window ----------
function createWindow() {
  const statePath = join(store.dataDir(), 'window.json');
  let bounds: { width: number; height: number; x?: number; y?: number; maximized?: boolean } = { width: 1280, height: 860 };
  try { bounds = { ...bounds, ...JSON.parse(readFileSync(statePath, 'utf8')) }; } catch { /* first run */ }
  win = new BrowserWindow({
    width: bounds.width, height: bounds.height, x: bounds.x, y: bounds.y, minWidth: 760, minHeight: 520,
    title: 'DD Reader', backgroundColor: '#f5f4f0', show: false,
    icon: join(resourcesDir(), 'icon.png'),
    webPreferences: { preload: join(__dirname, 'preload.js'), contextIsolation: true, sandbox: true, nodeIntegration: false, spellcheck: false },
  });
  if (bounds.maximized) win.maximize();
  win.once('ready-to-show', () => win?.show());
  const save = () => {
    if (!win) return;
    const b = win.getNormalBounds();
    try { writeFileSync(statePath, JSON.stringify({ ...b, maximized: win.isMaximized() })); } catch { /* ignore */ }
  };
  win.on('close', save);
  win.on('closed', () => { win = null; });
  win.webContents.setWindowOpenHandler(({ url }) => {
    if (/^https:\/\//.test(url)) void shell.openExternal(url);
    return { action: 'deny' };
  });
  win.webContents.on('will-navigate', (e, url) => {
    if (!url.startsWith('file://') && !url.startsWith('http://localhost:5173')) { e.preventDefault(); if (/^https:\/\//.test(url)) void shell.openExternal(url); }
  });
  if (isDev) void win.loadURL('http://localhost:5173');
  else void win.loadFile(join(__dirname, '..', '..', 'dist', 'index.html'));
  win.webContents.once('did-finish-load', () => {
    if (pendingOpen) { sendToWindow('open-path', pendingOpen); pendingOpen = null; }
    void dictionary().catch(() => undefined);
  });
}

// ---------- start ----------
if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on('second-instance', (_e, argv) => {
    const p = pdfPathFromArgs(argv);
    if (win) { if (win.isMinimized()) win.restore(); win.focus(); }
    if (p) openPath(p);
  });
  pendingOpen = pdfPathFromArgs(process.argv);
  app.whenReady().then(() => {
    // No spell checking in a reader, and so no dictionary downloads from Google's servers.
    session.defaultSession.setSpellCheckerEnabled(false);
    session.defaultSession.setSpellCheckerLanguages([]);
    registerIPC();
    buildMenu();
    createWindow();
  });
  app.on('window-all-closed', () => app.quit());
}

