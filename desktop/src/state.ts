// What the window knows right now: the open book, its notes and the settings.
import type { Annotation, BookMeta, Settings } from '../shared/types';
import { defaultSettings } from '../shared/types';
import { pageDisplay } from '../shared/format';
import { api } from './api';

export interface OpenBook { fingerprint: string; title: string; path: string; pageCount: number }

type Listener = () => void;

class State {
  settings: Settings = defaultSettings;
  book: OpenBook | null = null;
  notes: Annotation[] = [];
  private listeners = new Map<string, Set<Listener>>();

  on(event: 'notes' | 'settings' | 'book', fn: Listener): void {
    if (!this.listeners.has(event)) this.listeners.set(event, new Set());
    this.listeners.get(event)!.add(fn);
  }

  emit(event: 'notes' | 'settings' | 'book'): void {
    this.listeners.get(event)?.forEach((fn) => fn());
  }

  async loadSettings(): Promise<void> {
    this.settings = await api.getSettings();
    this.emit('settings');
  }

  async updateSettings(patch: Partial<Settings>): Promise<void> {
    this.settings = await api.setSettings(patch);
    this.emit('settings');
  }

  async loadNotes(): Promise<void> {
    this.notes = this.book ? await api.listNotes(this.book.fingerprint) : [];
    this.emit('notes');
  }

  async saveNote(a: Annotation): Promise<Annotation> {
    const saved = await api.saveNote(a);
    const i = this.notes.findIndex((n) => n.id === saved.id);
    if (i >= 0) this.notes[i] = saved; else this.notes.push(saved);
    this.emit('notes');
    return saved;
  }

  async deleteNote(id: string): Promise<Annotation | undefined> {
    const old = this.notes.find((n) => n.id === id);
    await api.deleteNote(id);
    this.notes = this.notes.filter((n) => n.id !== id);
    this.emit('notes');
    return old;
  }

  pageDisplay(pageIndex: number, label: string): string {
    return pageDisplay(pageIndex, label);
  }

  bookMeta(extra: Partial<BookMeta>): BookMeta | null {
    if (!this.book) return null;
    return {
      fingerprint: this.book.fingerprint, title: this.book.title, path: this.book.path, pageCount: this.book.pageCount,
      lastPage: 1, lastOffset: 0, scale: 'page-width', openedAt: new Date().toISOString(), ...extra,
    };
  }
}

export const state = new State();
