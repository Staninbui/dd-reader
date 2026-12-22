// Data shapes shared by the main process and the window. Everything here is plain JSON.

/** A rectangle in PDF user space (points, origin bottom-left), as [x1, y1, x2, y2]. */
export type PdfRect = [number, number, number, number];

export type MarkKind = 'highlight' | 'underline' | 'strike';
export type MarkColor = 'yellow' | 'green' | 'blue' | 'pink' | 'purple';

/** A marked passage. A thought turns it into a note; without one it is just a mark. */
export interface Annotation {
  id: string;
  fingerprint: string;
  pageIndex: number;
  /** Printed page label when the PDF has one ("iv", "12"), else empty. */
  pageLabel: string;
  rects: PdfRect[];
  kind: MarkKind;
  color: MarkColor;
  quote: string;
  thought: string;
  translation?: string;
  translationSource?: string;
  chapter?: string;
  createdAt: string;
  updatedAt: string;
}

export interface BookMeta {
  fingerprint: string;
  title: string;
  path: string;
  pageCount: number;
  lastPage: number;
  /** Scroll position inside the last page, 0…1 from the top. */
  lastOffset: number;
  scale: string;
  openedAt: string;
}

export interface NotesFile {
  version: 1;
  annotations: Annotation[];
}

export interface VocabularyContext {
  sentence: string;
  surface: string;
  bookTitle: string;
  pageDisplay: string;
  fingerprint: string;
  at: string;
}

export interface VocabularyEntry {
  /** Lowercased, single-spaced headword. */
  key: string;
  term: string;
  definition: string;
  definitionSource: string;
  etymologies: { text: string; source: string; link?: string }[];
  contexts: VocabularyContext[];
  lookups: number;
  firstLookedUpAt: string;
  lastLookedUpAt: string;
}

export interface DictEntry {
  word: string;
  phonetic: string;
  /** Chinese meanings, one per line, e.g. "n. 假设". */
  translation: string[];
  /** English definitions, one per line. */
  definition: string[];
  /** Other forms: label → form, e.g. 过去式 → ran. */
  forms: { label: string; form: string }[];
  /** Exam/word-list tags, readable: 中考, 高考, 四级… */
  tags: string[];
  collins: number;
  oxford: boolean;
  /** When the word was found through one of its forms ("ran" → "run"), the form looked up. */
  from?: string;
  /** How common: 1 (rare) … 5 (very common), from corpus rank; 0 unknown. */
  commonness: number;
}

export interface AISettings {
  mode: 'off' | 'local' | 'cloud';
  baseURL: string;
  model: string;
  /** Whether a key is stored (the key itself never reaches the window). */
  hasKey?: boolean;
}

export interface Settings {
  ai: AISettings;
  translateTo: 'zh-Hans' | 'zh-Hant' | 'ja' | 'en';
  onlineWiktionary: boolean;
  onlinePronunciation: boolean;
  obsidianVault: string;
  obsidianSubfolder: string;
  obsidianIncludeTranslation: boolean;
  ankiFolder: string;
  ankiDeck: string;
  lookupOnDoubleClick: boolean;
  lookupOnSelect: boolean;
  lookupOnHover: boolean;
  theme: 'system' | 'light' | 'dark';
  nightPages: boolean;
  uiScale: number;
  markKind: MarkKind;
  markColor: MarkColor;
  seenGuide: boolean;
}

export const defaultSettings: Settings = {
  ai: { mode: 'off', baseURL: '', model: '' },
  translateTo: 'zh-Hans',
  onlineWiktionary: false,
  onlinePronunciation: false,
  obsidianVault: '',
  obsidianSubfolder: 'DD Reader',
  obsidianIncludeTranslation: true,
  ankiFolder: '',
  ankiDeck: 'DD Reader 生词',
  lookupOnDoubleClick: true,
  lookupOnSelect: true,
  lookupOnHover: true,
  theme: 'system',
  nightPages: false,
  uiScale: 1,
  markKind: 'highlight',
  markColor: 'yellow',
  seenGuide: false,
};

export function mergeSettings(saved: unknown): Settings {
  const s = (saved && typeof saved === 'object' ? saved : {}) as Partial<Settings>;
  return { ...defaultSettings, ...s, ai: { ...defaultSettings.ai, ...(s.ai ?? {}) } };
}
