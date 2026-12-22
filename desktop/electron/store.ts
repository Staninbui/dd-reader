// Local data files: settings, notes, reading history and looked-up words. All JSON in the
// app's data folder; written atomically so a crash never leaves half a file.
import { app, safeStorage } from 'electron';
import { existsSync, mkdirSync, readFileSync, renameSync, unlinkSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { randomUUID } from 'node:crypto';
import type { Annotation, BookMeta, NotesFile, Settings, VocabularyContext, VocabularyEntry } from '../shared/types';
import { mergeSettings } from '../shared/types';
import { vocabularyKey } from '../shared/format';

export function dataDir(): string {
  const dir = process.env.DDREADER_DATA_DIR || join(app.getPath('userData'), 'data');
  mkdirSync(dir, { recursive: true });
  return dir;
}

function readJSON<T>(name: string, fallback: T): T {
  const path = join(dataDir(), name);
  try {
    return JSON.parse(readFileSync(path, 'utf8')) as T;
  } catch {
    if (existsSync(path)) {
      // Keep a damaged file aside instead of overwriting the reader's data with nothing.
      try { renameSync(path, `${path}.damaged-${Date.now()}`); } catch { /* ignore */ }
    }
    return fallback;
  }
}

function writeJSON(name: string, value: unknown): void {
  const path = join(dataDir(), name);
  const tmp = `${path}.${process.pid}.tmp`;
  writeFileSync(tmp, JSON.stringify(value, null, 2), 'utf8');
  renameSync(tmp, path);
}

// ---- settings ----
let settingsCache: Settings | null = null;
export function getSettings(): Settings {
  if (!settingsCache) settingsCache = mergeSettings(readJSON('settings.json', {}));
  return { ...settingsCache, ai: { ...settingsCache.ai, hasKey: hasAIKey() } };
}
export function setSettings(patch: Partial<Settings>): Settings {
  const current = getSettings();
  const next = mergeSettings({ ...current, ...patch, ai: { ...current.ai, ...(patch.ai ?? {}) } });
  delete (next.ai as { hasKey?: boolean }).hasKey;
  settingsCache = next;
  writeJSON('settings.json', next);
  return getSettings();
}

// ---- AI key, encrypted with the OS keychain where available ----
const keyFile = () => join(dataDir(), 'ai-key.bin');
export function hasAIKey(): boolean { return existsSync(keyFile()); }
export function setAIKey(key: string): void {
  const k = key.trim();
  if (!k) { if (existsSync(keyFile())) unlinkSync(keyFile()); return; }
  const data = safeStorage.isEncryptionAvailable() ? safeStorage.encryptString(k) : Buffer.from(`plain:${k}`, 'utf8');
  writeFileSync(keyFile(), data, { mode: 0o600 });
}
export function getAIKey(): string {
  if (!existsSync(keyFile())) return '';
  const data = readFileSync(keyFile());
  const text = data.subarray(0, 6).toString('utf8');
  if (text === 'plain:') return data.subarray(6).toString('utf8');
  try { return safeStorage.decryptString(data); } catch { return ''; }
}
export function keyIsEncrypted(): boolean { return safeStorage.isEncryptionAvailable(); }

// ---- notes ----
let notesCache: NotesFile | null = null;
function notes(): NotesFile {
  if (!notesCache) {
    const f = readJSON<NotesFile>('notes.json', { version: 1, annotations: [] });
    notesCache = { version: 1, annotations: Array.isArray(f.annotations) ? f.annotations : [] };
  }
  return notesCache;
}
export function listAnnotations(fingerprint?: string): Annotation[] {
  const all = notes().annotations;
  return fingerprint ? all.filter((a) => a.fingerprint === fingerprint) : all;
}
export function saveAnnotation(a: Annotation): Annotation {
  const n = notes();
  const now = new Date().toISOString();
  const item = { ...a, id: a.id || randomUUID(), updatedAt: now, createdAt: a.createdAt || now };
  const i = n.annotations.findIndex((x) => x.id === item.id);
  if (i >= 0) n.annotations[i] = item; else n.annotations.push(item);
  writeJSON('notes.json', n);
  return item;
}
export function deleteAnnotation(id: string): void {
  const n = notes();
  n.annotations = n.annotations.filter((a) => a.id !== id);
  writeJSON('notes.json', n);
}

// ---- reading history ----
let booksCache: BookMeta[] | null = null;
export function listBooks(): BookMeta[] {
  if (!booksCache) {
    const b = readJSON<BookMeta[]>('books.json', []);
    booksCache = Array.isArray(b) ? b : [];
  }
  return [...booksCache].sort((a, b) => (a.openedAt < b.openedAt ? 1 : -1));
}
export function getBook(fp: string): BookMeta | undefined { return listBooks().find((b) => b.fingerprint === fp); }
export function updateBook(meta: BookMeta): void {
  listBooks();
  const list = booksCache!;
  const i = list.findIndex((b) => b.fingerprint === meta.fingerprint);
  if (i >= 0) list[i] = { ...list[i], ...meta }; else list.push(meta);
  writeJSON('books.json', list);
}
export function forgetBook(fp: string): void {
  listBooks();
  booksCache = booksCache!.filter((b) => b.fingerprint !== fp);
  writeJSON('books.json', booksCache);
}

// ---- vocabulary ----
let vocabCache: VocabularyEntry[] | null = null;
export function listVocabulary(): VocabularyEntry[] {
  if (!vocabCache) {
    const v = readJSON<VocabularyEntry[]>('vocabulary.json', []);
    vocabCache = Array.isArray(v) ? v : [];
  }
  return [...vocabCache].sort((a, b) => (a.lastLookedUpAt < b.lastLookedUpAt ? 1 : a.lastLookedUpAt > b.lastLookedUpAt ? -1 : a.key < b.key ? -1 : 1));
}
export function recordVocabulary(term: string, definition: string, source: string, context: VocabularyContext | null,
  etymology?: { text: string; source: string; link?: string }): VocabularyEntry | null {
  const key = vocabularyKey(term);
  if (!key || !definition.trim()) return null;
  listVocabulary();
  const list = vocabCache!;
  const now = new Date().toISOString();
  let e = list.find((x) => x.key === key);
  if (!e) {
    e = { key, term: term.trim(), definition, definitionSource: source, etymologies: [], contexts: [], lookups: 0, firstLookedUpAt: now, lastLookedUpAt: now };
    list.push(e);
  }
  e.lookups += 1;
  e.lastLookedUpAt = now;
  e.definition = definition;
  e.definitionSource = source;
  if (etymology && !e.etymologies.some((x) => x.source === etymology.source)) e.etymologies.push(etymology);
  if (context && context.sentence) {
    e.contexts = [context, ...e.contexts.filter((c) => c.sentence !== context.sentence)].slice(0, 3);
  }
  writeJSON('vocabulary.json', list);
  return e;
}
export function forgetWord(key: string): void {
  listVocabulary();
  vocabCache = vocabCache!.filter((v) => v.key !== key);
  writeJSON('vocabulary.json', vocabCache);
}
