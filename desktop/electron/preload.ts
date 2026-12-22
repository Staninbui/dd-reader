// The only bridge between the window and the main process.
import { contextBridge, ipcRenderer, webUtils } from 'electron';

const invoke = (channel: string) => (...args: unknown[]) => ipcRenderer.invoke(channel, ...args);

const api = {
  info: invoke('app:info'),
  openDialog: invoke('file:open-dialog'),
  readFile: invoke('file:read'),
  fileExists: invoke('file:exists'),
  pathForFile: (file: File) => webUtils.getPathForFile(file),
  dictReady: invoke('dict:ready'),
  lookup: invoke('dict:lookup'),
  gloss: invoke('dict:gloss'),
  getSettings: invoke('settings:get'),
  setSettings: invoke('settings:set'),
  setKey: invoke('settings:set-key'),
  listNotes: invoke('notes:list'),
  saveNote: invoke('notes:save'),
  deleteNote: invoke('notes:delete'),
  listBooks: invoke('books:list'),
  updateBook: invoke('books:update'),
  forgetBook: invoke('books:forget'),
  listWords: invoke('vocab:list'),
  recordWord: invoke('vocab:record'),
  forgetWord: invoke('vocab:forget'),
  chooseFolder: invoke('export:choose-folder'),
  exportObsidian: invoke('export:obsidian'),
  exportAnki: invoke('export:anki'),
  exportMarkdown: invoke('export:markdown'),
  savePdf: invoke('export:save-pdf'),
  openExternal: invoke('shell:open-external'),
  showItem: invoke('shell:show-item'),
  detectLocalAI: invoke('ai:detect-local'),
  listModels: invoke('ai:models'),
  aiStart: invoke('ai:start'),
  aiStop: invoke('ai:stop'),
  etymology: invoke('wiktionary:etymology'),
  pronounce: invoke('audio:pronounce'),
  on: (channel: 'menu' | 'open-path' | 'ai:chunk' | 'ai:done', fn: (...args: any[]) => void) => {
    const listener = (_e: unknown, ...args: unknown[]) => fn(...args);
    ipcRenderer.on(channel, listener);
    return () => ipcRenderer.removeListener(channel, listener);
  },
};

contextBridge.exposeInMainWorld('dd', api);
export type DDApi = typeof api;
