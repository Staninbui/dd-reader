// The settings window: lookup, translation & AI, online features, exports, appearance.
import type { Settings } from '../shared/types';
import { api, errorText, streamAI } from './api';
import { clear, h, modal, toast } from './dom';
import { state } from './state';

const cloudPresets = [
  { name: 'DeepSeek', baseURL: 'https://api.deepseek.com/v1', model: 'deepseek-chat', site: 'https://platform.deepseek.com/' },
  { name: '硅基流动 SiliconFlow', baseURL: 'https://api.siliconflow.cn/v1', model: '', site: 'https://cloud.siliconflow.cn/' },
  { name: 'OpenAI', baseURL: 'https://api.openai.com/v1', model: '', site: 'https://platform.openai.com/' },
  { name: 'OpenRouter', baseURL: 'https://openrouter.ai/api/v1', model: '', site: 'https://openrouter.ai/' },
  { name: '其他（兼容 OpenAI 接口）', baseURL: '', model: '', site: '' },
];

const field = (label: string, control: HTMLElement, hint?: string) =>
  h('label', { class: 'field' }, h('span', {}, label), control, hint ? h('small', { class: 'muted' }, hint) : null);

const check = (label: string, checked: boolean, onChange: (v: boolean) => void, hint?: string) => {
  const input = h('input', { type: 'checkbox' });
  input.checked = checked;
  input.addEventListener('change', () => onChange(input.checked));
  return h('label', { class: 'check' }, input, h('span', {}, label, hint ? h('small', { class: 'muted block' }, hint) : null));
};

export function openSettings(section?: string): void {
  const s = state.settings;
  const save = (patch: Partial<Settings>) => void state.updateSettings(patch);
  const tabs: Record<string, [string, () => HTMLElement]> = {
    lookup: ['查词', () => h('div', {},
      check('双击单词就查', s.lookupOnDoubleClick, (v) => save({ lookupOnDoubleClick: v })),
      check('按住 Ctrl 把指针停在单词上就查', s.lookupOnHover, (v) => save({ lookupOnHover: v }), '不用点击，适合连着查很多词。'),
      check('拖选文字松开鼠标就查询', s.lookupOnSelect, (v) => save({ lookupOnSelect: v }), '选一句话会显示翻译和难词。关掉后可以用 Ctrl+D 手动查。'),
      field('翻译成', select(['zh-Hans', '简体中文'], ['zh-Hant', '繁體中文'], ['ja', '日本語'], ['en', 'English'])(s.translateTo, (v) => save({ translateTo: v as Settings['translateTo'] }))),
      h('p', { class: 'muted small' }, '单词释义来自随软件附带的 ECDICT 英汉词典，不联网也能用。'))],
    ai: ['翻译和 AI', aiSection],
    online: ['联网', () => h('div', {},
      check('从维基词典查词源', s.onlineWiktionary, (v) => save({ onlineWiktionary: v }), '只有你在查词面板展开「词源」时，才把这个单词发给 en.wiktionary.org。不发送句子、笔记或文件。内容按 CC BY-SA 4.0 署名。'),
      check('没有本机朗读声音时，联网取单词读音', s.onlinePronunciation, (v) => save({ onlinePronunciation: v }), '只在你点喇叭、而这台电脑没有英文语音时，把这个单词发给 api.dictionaryapi.dev，读音录音来自 Wikimedia Commons。'),
      h('p', { class: 'muted small' }, 'DD Reader 没有统计或遥测。除了上面两项和你设置的 AI 服务，不会主动联网。'))],
    export: ['导出', exportSection],
    look: ['外观', () => h('div', {},
      field('主题', select(['system', '跟随系统'], ['light', '浅色'], ['dark', '深色'])(s.theme, (v) => save({ theme: v as Settings['theme'] }))),
      check('夜间阅读：把 PDF 页面变暗', s.nightPages, (v) => save({ nightPages: v })),
      field('界面大小', select(['1', '标准'], ['1.15', '大'], ['1.3', '特大'])(String(s.uiScale), (v) => save({ uiScale: Number(v) })), '只放大按钮和面板文字；页面用 Ctrl + 滚轮缩放。'))],
    data: ['数据', dataSection],
  };
  const nav = h('nav', { class: 'settings-nav' });
  const pane = h('div', { class: 'settings-pane' });
  const show = (key: string) => {
    nav.querySelectorAll('button').forEach((b) => b.classList.toggle('on', b.dataset.key === key));
    clear(pane);
    pane.append(tabs[key]![1]());
  };
  for (const [key, [label]] of Object.entries(tabs)) nav.append(h('button', { 'data-key': key, onclick: () => show(key) }, label));
  modal('设置', h('div', { class: 'settings' }, nav, pane), { wide: true });
  show(section && tabs[section] ? section : 'lookup');
}

function select(...options: [string, string][]) {
  return (value: string, onChange: (v: string) => void) => {
    const el = h('select', { onchange: () => onChange(el.value) }, ...options.map(([v, l]) => h('option', { value: v }, l)));
    el.value = value;
    return el;
  };
}

function aiSection(): HTMLElement {
  const s = state.settings;
  const box = h('div', {});
  const detail = h('div', { class: 'ai-detail' });
  const mode = (m: Settings['ai']['mode'], label: string, hint: string) => {
    const r = h('input', { type: 'radio', name: 'ai-mode', value: m });
    r.checked = s.ai.mode === m;
    r.addEventListener('change', async () => { await state.updateSettings({ ai: { ...state.settings.ai, mode: m } }); render(); });
    return h('label', { class: 'check radio' }, r, h('span', {}, h('b', {}, label), h('small', { class: 'muted block' }, hint)));
  };
  box.append(h('p', {}, '整句翻译和「AI 讲解」需要一个 AI 服务。单词释义不需要。'),
    mode('off', '不用 AI', '只用词典查单词，完全不联网。'),
    mode('local', '本机模型（免费）', '在这台电脑上运行 Ollama 或 LM Studio，不需要账号，文字不出这台电脑。'),
    mode('cloud', '云端服务（用你自己的 API key）', '翻译质量好、速度快。选中的文字和本页前后文会发给你选的服务，费用由你的账号承担。'),
    detail);
  const render = () => {
    clear(detail);
    const cur = state.settings.ai;
    if (cur.mode === 'local') detail.append(localPane());
    if (cur.mode === 'cloud') detail.append(cloudPane());
    if (cur.mode !== 'off') detail.append(testRow());
  };
  render();
  return box;
}

function localPane(): HTMLElement {
  const cur = state.settings.ai;
  const out = h('div', { class: 'card' });
  const model = h('select', { 'aria-label': '模型' });
  const scan = async () => {
    clear(out);
    out.append(h('span', { class: 'muted' }, '正在查找本机的 AI 服务…'));
    const found = await api.detectLocalAI().catch(() => []);
    clear(out);
    if (!found.length) {
      out.append(h('p', {}, '没找到正在运行的本机模型。'),
        h('ol', {},
          h('li', {}, '安装 Ollama（', h('a', { href: '#', onclick: (e: Event) => { e.preventDefault(); void api.openExternal('https://ollama.com/download'); } }, 'ollama.com'), '），打开它。'),
          h('li', {}, '在终端运行 ', h('code', {}, 'ollama pull qwen3:4b'), ' 下载一个中英文都好的小模型（约 2.5 GB）。'),
          h('li', {}, '回到这里点「重新查找」。')),
        h('button', { onclick: scan }, '重新查找'));
      return;
    }
    const svc = found[0]!;
    clear(model);
    for (const m of svc.models) model.append(h('option', { value: m }, m));
    model.value = svc.models.includes(cur.model) ? cur.model : svc.models[0] ?? '';
    const apply = () => void state.updateSettings({ ai: { mode: 'local', baseURL: svc.baseURL, model: model.value } });
    model.onchange = apply;
    apply();
    out.append(h('p', {}, `找到 ${svc.name}（${svc.baseURL}）`), svc.models.length ? field('模型', model) : h('p', { class: 'error' }, `${svc.name} 里还没有模型，先下载一个。`),
      h('button', { class: 'link', onclick: scan }, '重新查找'));
  };
  void scan();
  return out;
}

function cloudPane(): HTMLElement {
  const cur = state.settings.ai;
  const presetSel = h('select', { 'aria-label': '服务' }, ...cloudPresets.map((p, i) => h('option', { value: String(i) }, p.name)));
  const url = h('input', { type: 'url', value: cur.baseURL, placeholder: 'https://…/v1', spellcheck: 'false' });
  const key = h('input', { type: 'password', placeholder: cur.hasKey ? '已保存（不显示）。要换就粘贴新的' : '粘贴你的 API key', autocomplete: 'off' });
  const model = h('input', { type: 'text', value: cur.model, placeholder: '模型名，例如 deepseek-chat', list: 'model-list', spellcheck: 'false' });
  const dl = h('datalist', { id: 'model-list' });
  const site = h('p', { class: 'small' });
  const idx = cloudPresets.findIndex((p) => p.baseURL && p.baseURL === cur.baseURL);
  presetSel.value = String(idx >= 0 ? idx : cur.baseURL ? cloudPresets.length - 1 : 0);
  const showSite = () => {
    const p = cloudPresets[Number(presetSel.value)]!;
    clear(site);
    if (p.site) site.append('在 ', h('a', { href: '#', onclick: (e: Event) => { e.preventDefault(); void api.openExternal(p.site); } }, p.site), ' 注册并创建 API key。');
  };
  presetSel.addEventListener('change', () => {
    const p = cloudPresets[Number(presetSel.value)]!;
    url.value = p.baseURL;
    if (p.model) model.value = p.model;
    showSite();
    void persist();
  });
  const persist = async () => {
    if (key.value.trim()) { await api.setKey(key.value.trim()); key.value = ''; key.placeholder = '已保存（不显示）。要换就粘贴新的'; }
    await state.updateSettings({ ai: { mode: 'cloud', baseURL: url.value.trim(), model: model.value.trim() } });
  };
  for (const el of [url, key, model]) el.addEventListener('change', () => void persist());
  const fetchModels = async () => {
    await persist();
    try {
      const list = await api.listModels(url.value.trim(), true);
      clear(dl);
      for (const m of list) dl.append(h('option', { value: m }));
      toast(`找到 ${list.length} 个模型，点模型框可以选`);
    } catch (e) { toast(`拿不到模型列表：${errorText(e)}`, { kind: 'error' }); }
  };
  if (presetSel.value === '0' && !cur.baseURL) { url.value = cloudPresets[0]!.baseURL; model.value = cloudPresets[0]!.model; }
  showSite();
  return h('div', { class: 'card' }, field('服务', presetSel), site, field('服务地址', url), field('API key', key, 'key 用系统钥匙串加密保存在这台电脑上，只发给上面这个地址。'),
    field('模型', h('div', { class: 'row' }, model, h('button', { onclick: fetchModels }, '列出模型'))), dl);
}

function testRow(): HTMLElement {
  const out = h('span', { class: 'muted' });
  return h('div', { class: 'row test' }, h('button', {
    onclick: () => {
      out.textContent = '正在测试…';
      streamAI('translate', { text: 'Reading is to the mind what exercise is to the body.' }, (all) => { out.textContent = all; },
        (all, err) => { out.textContent = err ? `没成功：${err}` : `可以用了：${all.trim()}`; out.className = err ? 'error' : 'ok'; });
    },
  }, '测试一下'), out);
}

function exportSection(): HTMLElement {
  const s = state.settings;
  const vault = h('code', {}, s.obsidianVault || '还没选');
  const anki = h('code', {}, s.ankiFolder || '还没选');
  const sub = h('input', { type: 'text', value: s.obsidianSubfolder });
  sub.addEventListener('change', () => void state.updateSettings({ obsidianSubfolder: sub.value }));
  const deck = h('input', { type: 'text', value: s.ankiDeck });
  deck.addEventListener('change', () => void state.updateSettings({ ankiDeck: deck.value }));
  return h('div', {},
    h('h3', {}, 'Obsidian'),
    h('div', { class: 'row' }, h('span', {}, '库文件夹：'), vault, h('button', {
      onclick: async () => {
        const r = await api.chooseFolder('obsidian');
        if (!r) return;
        await state.loadSettings();
        vault.textContent = r.folder;
        if (!r.looksLikeVault) toast('这个文件夹里没有 .obsidian，看起来还不是 Obsidian 库。也可以用，Obsidian 打开它后就是库了。');
      },
    }, '选择…')),
    field('放在库里的文件夹', sub, '每本书一个「书名.md」。再次导出只更新 DD Reader 写的那一段，你在 Obsidian 里加的内容会保留。'),
    check('带上译文', s.obsidianIncludeTranslation, (v) => void state.updateSettings({ obsidianIncludeTranslation: v })),
    h('h3', {}, 'Anki 生词卡'),
    h('div', { class: 'row' }, h('span', {}, '存放文件夹：'), anki, h('button', { onclick: async () => { const r = await api.chooseFolder('anki'); if (r) { await state.loadSettings(); anki.textContent = r.folder; } } }, '选择…')),
    field('牌组名', deck, '在 Anki 里「文件 › 导入」选导出的 .txt 文件。同一个词再导入会更新原来的卡片，不会重复。需要 Anki 2.1.55 或更新。'));
}

function dataSection(): HTMLElement {
  const box = h('div', {});
  void api.info().then((info) => {
    box.append(h('p', {}, '笔记、阅读记录、生词和设置都存在这台电脑上：'), h('p', {}, h('code', {}, info.dataDir)),
      h('p', { class: 'muted small' }, info.keyEncrypted ? 'API key 用系统钥匙串加密保存。' : '这台电脑没有可用的系统钥匙串，API key 以普通文件保存在数据文件夹里，只有你的账户能读。'),
      h('p', { class: 'muted small' }, `DD Reader ${info.version} · ${info.platform}`));
  });
  return box;
}
