// The 查询 tab: what a word means, what a passage says, and buttons to mark or note it.
import type { DictEntry, MarkColor, MarkKind, VocabularyContext } from '../shared/types';
import { candidateWords, cleanPdfText, wordCount } from '../shared/sentence';
import { api, errorText, streamAI } from './api';
import { clear, h, modKey, toast } from './dom';
import { state } from './state';
import { icons } from './icons';

export interface LookupTarget {
  text: string;
  /** The sentence it was read in, if known. */
  sentence: string;
  pageIndex: number;
  pageLabel: string;
  /** Text around it on the page, for AI explanations. */
  context: string;
}

export interface PanelActions {
  mark(kind: MarkKind, color: MarkColor, thought?: string, translation?: string): Promise<void>;
  growToSentence(): void;
  openSettings(section?: string): void;
}

const colorNames: Record<MarkColor, string> = { yellow: '黄', green: '绿', blue: '蓝', pink: '粉', purple: '紫' };
const kindNames: Record<MarkKind, string> = { highlight: '高亮', underline: '下划线', strike: '删除线' };

let voices: SpeechSynthesisVoice[] = [];
const loadVoices = () => { voices = speechSynthesis.getVoices().filter((v) => v.lang.toLowerCase().startsWith('en')); };
if ('speechSynthesis' in window) { loadVoices(); speechSynthesis.addEventListener('voiceschanged', loadVoices); }

async function speak(text: string): Promise<void> {
  if (voices.length) {
    speechSynthesis.cancel();
    const u = new SpeechSynthesisUtterance(text);
    u.voice = voices.find((v) => /en-US/i.test(v.lang)) ?? voices[0]!;
    u.rate = 0.9;
    speechSynthesis.speak(u);
    return;
  }
  if (state.settings.onlinePronunciation) {
    try {
      const r = await api.pronounce(text);
      if (!r) { toast(`没找到「${text}」的读音`); return; }
      const url = URL.createObjectURL(new Blob([r.data as BlobPart], { type: 'audio/mpeg' }));
      const audio = new Audio(url);
      audio.onended = () => URL.revokeObjectURL(url);
      await audio.play();
    } catch (e) { toast(`读音没取到：${errorText(e)}`, { kind: 'error' }); }
    return;
  }
  toast('这台电脑没有英文朗读声音。可以联网取单词读音（只发送这个单词）。', {
    action: '打开联网发音', ms: 10000,
    onAction: () => void state.updateSettings({ onlinePronunciation: true }).then(() => speak(text)),
  });
}

export class LookupPanel {
  readonly el: HTMLElement;
  private body: HTMLElement;
  private stopAI: (() => void) | null = null;
  private current: LookupTarget | null = null;
  private translation: { text: string; source: string } | null = null;

  constructor(private actions: PanelActions) {
    this.body = h('div', { class: 'panel-body' });
    this.el = h('section', { class: 'lookup', 'aria-label': '查询' }, this.body);
    this.showEmpty();
  }

  private stop() { this.stopAI?.(); this.stopAI = null; }

  showEmpty(): void {
    this.stop();
    this.current = null;
    clear(this.body);
    this.body.append(
      h('div', { class: 'empty' },
        h('div', { class: 'empty-title' }, '在页面上试试'),
        h('ol', { class: 'tips' },
          h('li', {}, h('b', {}, '双击'), '一个英文单词，这里显示中文意思和读音'),
          h('li', {}, h('b', {}, '按住鼠标拖过'), '一句话，松开就能看翻译和难词'),
          h('li', {}, h('b', {}, '按住 Ctrl'), '把指针停在单词上，不用点也能查'),
          h('li', {}, '选中后点', h('b', {}, '高亮'), '或', h('b', {}, '记一笔'), '，笔记都在「笔记」里'),
        ),
        h('p', { class: 'muted' }, `快捷键：${modKey}+D 查询选中的文字，${modKey}+Shift+H 高亮。`),
      ),
    );
  }

  async show(target: LookupTarget): Promise<void> {
    this.stop();
    this.current = target;
    this.translation = null;
    const text = cleanPdfText(target.text);
    const words = wordCount(text);
    clear(this.body);
    if (words <= 4 && text.length <= 60) await this.showWord(text, target);
    else this.showPassage(text, target);
  }

  // ---------- one word or a short phrase ----------
  private async showWord(text: string, target: LookupTarget): Promise<void> {
    const loading = h('div', { class: 'muted pad' }, '正在查…');
    this.body.append(loading);
    let entry: DictEntry | null = null;
    try { entry = await api.lookup(text); } catch (e) { loading.textContent = `词典还没准备好：${errorText(e)}`; return; }
    if (this.current !== target) return;
    loading.remove();

    const head = h('div', { class: 'word-head' },
      h('div', { class: 'word' }, entry?.word ?? text),
      entry?.phonetic ? h('div', { class: 'phonetic' }, `/${entry.phonetic}/`) : null,
      h('button', { class: 'icon-btn', title: '朗读', 'aria-label': '朗读', onclick: () => void speak(entry?.word ?? text), html: icons.speaker }),
    );
    this.body.append(head);
    if (entry?.from && entry.from.toLowerCase() !== entry.word.toLowerCase()) {
      this.body.append(h('div', { class: 'from-note' }, `你选的是「${entry.from}」，下面是它的原形「${entry.word}」`));
    }
    if (entry && (entry.tags.length || entry.commonness)) {
      const chips = h('div', { class: 'chips' });
      if (entry.commonness) chips.append(h('span', { class: 'chip', title: '根据语料库词频，5 颗星最常用' }, `常用度 ${'★'.repeat(entry.commonness)}${'☆'.repeat(5 - entry.commonness)}`));
      for (const t of entry.tags) chips.append(h('span', { class: 'chip tag' }, t));
      this.body.append(chips);
    }

    if (!entry) {
      this.body.append(h('div', { class: 'card' }, h('p', {}, `词典里没找到「${text}」。`),
        h('p', { class: 'muted' }, '可能是人名、缩写或专业术语。可以试试「AI 讲解」，或选中整句看翻译。')));
    } else {
      const meanings = h('ul', { class: 'meanings' });
      for (const line of entry.translation.slice(0, 8)) meanings.append(h('li', {}, line));
      this.body.append(h('div', { class: 'card' }, meanings));
      if (entry.forms.length) {
        this.body.append(h('div', { class: 'forms' }, ...entry.forms.map((f) => h('span', {}, h('em', {}, f.label), ' ', f.form))));
      }
      if (entry.definition.length) {
        const list = h('ul', { class: 'defs' });
        for (const d of entry.definition.slice(0, 6)) list.append(h('li', {}, d));
        this.body.append(h('details', { class: 'section' }, h('summary', {}, '英文释义'), list));
      }
      const definition = entry.translation.join('\n');
      const ctx: VocabularyContext | null = target.sentence ? {
        sentence: cleanPdfText(target.sentence), surface: text, bookTitle: state.book?.title ?? '', fingerprint: state.book?.fingerprint ?? '',
        pageDisplay: state.pageDisplay(target.pageIndex, target.pageLabel), at: new Date().toISOString(),
      } : null;
      void api.recordWord(entry.word, definition, 'ECDICT 英汉词典', ctx).catch(() => undefined);
    }

    // Etymology
    const ety = h('details', { class: 'section' }, h('summary', {}, '词源'));
    const etyBody = h('div', { class: 'ety' });
    ety.append(etyBody);
    ety.addEventListener('toggle', () => { if (ety.open && !etyBody.childNodes.length) void this.loadEtymology(entry?.word ?? text, etyBody, entry); });
    this.body.append(ety);

    if (target.sentence && cleanPdfText(target.sentence) !== text) {
      this.body.append(h('div', { class: 'section' }, h('div', { class: 'label' }, '原句'), h('div', { class: 'sentence' }, cleanPdfText(target.sentence)),
        h('button', { class: 'link', onclick: () => this.actions.growToSentence() }, '查整句的意思 →')));
    }
    this.body.append(this.actionRow(text));
    this.body.append(this.aiBlock(text, target));
  }

  private async loadEtymology(word: string, box: HTMLElement, entry: DictEntry | null): Promise<void> {
    if (!state.settings.onlineWiktionary) {
      box.append(h('p', { class: 'muted' }, '词源来自维基词典，需要联网。打开后只发送这个单词，不发送句子、笔记或文件。'),
        h('button', { onclick: async () => { await state.updateSettings({ onlineWiktionary: true }); clear(box); void this.loadEtymology(word, box, entry); } }, '打开联网查词源'));
      return;
    }
    box.append(h('span', { class: 'muted' }, '正在查维基词典…'));
    try {
      const r = await api.etymology(word);
      clear(box);
      if (!r) { box.append(h('p', { class: 'muted' }, '维基词典里没有这个词的英语词源。')); return; }
      box.append(h('p', { class: 'ety-text' }, r.text), h('p', { class: 'credit' }, r.source, ' · ', h('a', { href: r.link ?? '#', onclick: (e: Event) => { e.preventDefault(); if (r.link) void api.openExternal(r.link); } }, '原页面')));
      if (entry) void api.recordWord(entry.word, entry.translation.join('\n'), 'ECDICT 英汉词典', null, r).catch(() => undefined);
    } catch (e) {
      clear(box);
      box.append(h('p', { class: 'error' }, `没查到：${errorText(e)}`));
    }
  }

  // ---------- a sentence or a passage ----------
  private showPassage(text: string, target: LookupTarget): void {
    this.body.append(h('div', { class: 'section' }, h('div', { class: 'label' }, '选中的文字'), h('div', { class: 'quote' }, text)));
    const tr = h('div', { class: 'card translation' });
    this.body.append(h('div', { class: 'section' }, h('div', { class: 'label' }, `翻译 · 英→${state.settings.translateTo === 'en' ? '英' : state.settings.translateTo === 'ja' ? '日' : '中'}`), tr));
    if (state.settings.ai.mode === 'off') {
      tr.append(h('p', {}, '整句翻译要用 AI。可以用电脑上免费的本机模型，也可以用你自己的云端账号。'),
        h('button', { class: 'primary', onclick: () => this.actions.openSettings('ai') }, '设置翻译'));
    } else {
      this.translate(text, tr);
    }
    const hard = h('div', { class: 'hard-words' }, h('span', { class: 'muted' }, '正在找难词…'));
    this.body.append(h('div', { class: 'section' }, h('div', { class: 'label' }, '句子里的难词'), hard));
    void this.fillHardWords(text, hard, target);
    this.body.append(this.actionRow(text));
    this.body.append(this.aiBlock(text, target));
  }

  private translate(text: string, box: HTMLElement): void {
    clear(box);
    const out = h('p', { class: 'streaming' }, '…');
    const stopBtn = h('button', { class: 'link', onclick: () => this.stop() }, '停止');
    box.append(out, stopBtn);
    this.stopAI = streamAI('translate', { text }, (all) => { out.textContent = all; }, (all, err) => {
      stopBtn.remove();
      out.classList.remove('streaming');
      if (err) { out.textContent = ''; box.append(h('p', { class: 'error' }, err), h('button', { onclick: () => this.translate(text, box) }, '再试一次'), h('button', { class: 'link', onclick: () => this.actions.openSettings('ai') }, '检查设置')); return; }
      out.textContent = all.trim();
      this.translation = { text: all.trim(), source: `${state.settings.ai.model}` };
    });
  }

  private async fillHardWords(text: string, box: HTMLElement, target: LookupTarget): Promise<void> {
    const words = candidateWords(text).slice(0, 60);
    const glosses = await api.gloss(words).catch(() => []);
    if (this.current !== target) return;
    clear(box);
    const list = glosses
      .map((g, i) => (g ? { ...g, surface: words[i]! } : null))
      .filter((g): g is NonNullable<typeof g> => !!g && g.commonness < 5)
      // Rarest first: 0 means no frequency data at all, which usually means rare or technical.
      .sort((a, b) => (a.commonness || 0.5) - (b.commonness || 0.5));
    if (!list.length) { box.append(h('span', { class: 'muted' }, '没有生僻词，都是常用词。')); return; }
    for (const g of list.slice(0, 10)) {
      box.append(h('button', { class: 'hard', title: '点击看详细释义', onclick: () => this.show({ ...target, text: g.surface, sentence: text }) },
        h('b', {}, g.word), h('span', {}, g.meaning)));
    }
  }

  // ---------- shared pieces ----------
  private actionRow(text: string): HTMLElement {
    const s = state.settings;
    const mark = h('button', { class: 'primary', title: `${modKey}+Shift+H`, onclick: () => void this.actions.mark(s.markKind, s.markColor, undefined, this.translation?.text) },
      h('span', { class: `swatch ${s.markColor} ${s.markKind}` }), kindNames[s.markKind]);
    const styles = h('div', { class: 'styles', role: 'group', 'aria-label': '标记样式' });
    for (const c of Object.keys(colorNames) as MarkColor[]) {
      styles.append(h('button', { class: `swatch-btn${c === s.markColor && s.markKind === 'highlight' ? ' on' : ''}`, title: `${colorNames[c]}色高亮`, 'aria-label': `${colorNames[c]}色高亮`,
        onclick: async () => { await state.updateSettings({ markColor: c, markKind: 'highlight' }); await this.actions.mark('highlight', c, undefined, this.translation?.text); } }, h('span', { class: `swatch ${c}` })));
    }
    for (const k of ['underline', 'strike'] as MarkKind[]) {
      styles.append(h('button', { class: `swatch-btn${k === s.markKind ? ' on' : ''}`, title: kindNames[k], 'aria-label': kindNames[k],
        onclick: async () => { await state.updateSettings({ markKind: k }); await this.actions.mark(k, s.markColor, undefined, this.translation?.text); } }, h('span', { class: `glyph ${k}` }, 'A')));
    }
    const composer = h('div', { class: 'composer hidden' });
    const area = h('textarea', { placeholder: '写下你的想法…（可以留空，只保存摘录）', rows: '4', 'aria-label': '想法' });
    const save = async () => { await this.actions.mark(s.markKind, s.markColor, area.value, this.translation?.text); composer.classList.add('hidden'); area.value = ''; };
    area.addEventListener('keydown', (e) => { if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) { e.preventDefault(); void save(); } if (e.key === 'Escape') composer.classList.add('hidden'); });
    composer.append(area, h('div', { class: 'row' }, h('span', { class: 'muted' }, `${modKey}+Enter 保存`), h('button', { onclick: () => composer.classList.add('hidden') }, '取消'), h('button', { class: 'primary', onclick: save }, '保存笔记')));
    const note = h('button', { title: `${modKey}+Shift+N`, onclick: () => { composer.classList.remove('hidden'); area.focus(); } }, '记一笔');
    const copy = h('button', { title: '复制这段文字和出处', onclick: () => this.copyCitation(text) }, '复制引用');
    return h('div', { class: 'actions' }, h('div', { class: 'row' }, mark, note, copy), styles, composer);
  }

  openComposer(): void {
    const btn = Array.from(this.body.querySelectorAll('button')).find((b) => b.textContent === '记一笔');
    btn?.click();
  }

  copyCitation(text?: string): void {
    const t = this.current;
    const quote = cleanPdfText(text ?? t?.text ?? '');
    if (!quote || !t) return;
    const cite = `“${quote}”（${state.book?.title ?? ''}，${state.pageDisplay(t.pageIndex, t.pageLabel)}）`;
    void navigator.clipboard.writeText(cite).then(() => toast('已复制引用'));
  }

  private aiBlock(text: string, target: LookupTarget): HTMLElement {
    const out = h('div', { class: 'ai-out' });
    const run = (kind: 'explain-simple' | 'explain-expert') => {
      if (state.settings.ai.mode === 'off') { this.actions.openSettings('ai'); return; }
      this.stop();
      clear(out);
      const p = h('div', { class: 'ai-text streaming' }, '…');
      const stopBtn = h('button', { class: 'link', onclick: () => this.stop() }, '停止');
      out.append(p, stopBtn);
      this.stopAI = streamAI(kind, { text, context: target.context }, (all) => { p.textContent = all; }, (all, err) => {
        stopBtn.remove();
        p.classList.remove('streaming');
        if (err) { p.textContent = ''; out.append(h('p', { class: 'error' }, err)); return; }
        p.textContent = all.trim();
        out.append(h('div', { class: 'row' },
          h('button', { onclick: () => void this.actions.mark(state.settings.markKind, state.settings.markColor, `AI 讲解：${all.trim()}`, this.translation?.text) }, '存为笔记'),
          h('button', { onclick: () => void navigator.clipboard.writeText(all.trim()).then(() => toast('已复制')) }, '复制')),
          h('p', { class: 'credit' }, `由 ${state.settings.ai.model} 生成，可能出错`));
      });
    };
    const sent = state.settings.ai.mode === 'cloud' ? '会把选中的文字和本页前后约 800 字发给你设置的云端服务' : state.settings.ai.mode === 'local' ? '只在这台电脑上处理' : '还没设置 AI';
    return h('div', { class: 'section ai' }, h('div', { class: 'label' }, 'AI 讲解'),
      h('div', { class: 'row' },
        h('button', { title: '用最简单的话讲，适合刚开始读英文', onclick: () => run('explain-simple') }, '讲简单点'),
        h('button', { title: '拆解长句和术语，适合读论文', onclick: () => run('explain-expert') }, '深入解析')),
      h('p', { class: 'muted small' }, sent), out);
  }
}
