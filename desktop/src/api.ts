// Typed access to the preload bridge.
import type { Annotation, BookMeta, DictEntry, Settings, VocabularyContext, VocabularyEntry } from '../shared/types';

export interface OpenedFile { data: Uint8Array; fingerprint: string; path: string; title: string; meta: BookMeta | null }
export interface AppInfo { version: string; platform: string; dataDir: string; keyEncrypted: boolean; samplePath: string }
type Ety = { text: string; source: string; link?: string };

export interface Api {
  info(): Promise<AppInfo>;
  openDialog(): Promise<string | null>;
  readFile(path: string): Promise<OpenedFile>;
  fileExists(path: string): Promise<boolean>;
  pathForFile(file: File): string;
  dictReady(): Promise<number>;
  lookup(term: string): Promise<DictEntry | null>;
  gloss(words: string[]): Promise<({ word: string; meaning: string; commonness: number } | null)[]>;
  getSettings(): Promise<Settings>;
  setSettings(patch: Partial<Settings>): Promise<Settings>;
  setKey(key: string): Promise<Settings>;
  listNotes(fp?: string): Promise<Annotation[]>;
  saveNote(a: Annotation): Promise<Annotation>;
  deleteNote(id: string): Promise<void>;
  listBooks(): Promise<(BookMeta & { exists: boolean })[]>;
  updateBook(meta: BookMeta): Promise<void>;
  forgetBook(fp: string): Promise<void>;
  listWords(): Promise<VocabularyEntry[]>;
  recordWord(term: string, definition: string, source: string, ctx: VocabularyContext | null, ety?: Ety): Promise<VocabularyEntry | null>;
  forgetWord(key: string): Promise<void>;
  chooseFolder(purpose: 'obsidian' | 'anki'): Promise<{ folder: string; looksLikeVault: boolean } | null>;
  exportObsidian(fp: string | 'all'): Promise<{ file: string; created: boolean; notes: number; title: string }[]>;
  exportAnki(fp: string | 'all'): Promise<{ file: string; created: boolean; cards: number }>;
  exportMarkdown(fp: string): Promise<{ file: string; notes: number } | null>;
  savePdf(name: string, bytes: Uint8Array, sourcePath: string): Promise<{ file: string } | null>;
  openExternal(url: string): Promise<unknown>;
  showItem(path: string): Promise<void>;
  detectLocalAI(): Promise<{ name: string; baseURL: string; models: string[] }[]>;
  listModels(baseURL: string, useStoredKey: boolean): Promise<string[]>;
  aiStart(id: string, kind: 'translate' | 'explain-simple' | 'explain-expert' | 'chat', payload: { text: string; context?: string }): Promise<boolean>;
  aiStop(id: string): Promise<void>;
  etymology(term: string): Promise<Ety | null>;
  pronounce(word: string): Promise<{ data: Uint8Array; credit: string } | null>;
  on(channel: 'menu' | 'open-path' | 'ai:chunk' | 'ai:done', fn: (...args: any[]) => void): () => void;
}

export const api: Api = (window as unknown as { dd: Api }).dd;

/** Errors from the main process arrive as "Error invoking remote method 'x': Error: message". */
export function errorText(e: unknown): string {
  const m = e instanceof Error ? e.message : String(e);
  return m.replace(/^Error invoking remote method '[^']+': (Error: )?/, '');
}

let aiSeq = 0;
/** Runs one AI request, streaming pieces to onText. Returns a stop function. */
export function streamAI(kind: Parameters<Api['aiStart']>[1], payload: { text: string; context?: string },
  onText: (all: string) => void, onDone: (all: string, error: string | null) => void): () => void {
  const id = `ai-${Date.now()}-${++aiSeq}`;
  let all = '';
  const offChunk = api.on('ai:chunk', (rid: string, t: string) => { if (rid === id) { all += t; onText(all); } });
  const offDone = api.on('ai:done', (rid: string, text: string, err: string | null) => {
    if (rid !== id) return;
    offChunk(); offDone();
    onDone(text || all, err);
  });
  void api.aiStart(id, kind, payload).catch((e) => { offChunk(); offDone(); onDone('', errorText(e)); });
  return () => void api.aiStop(id);
}
