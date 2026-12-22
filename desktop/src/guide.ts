// Help: the quick start, the shortcut list and the about box.
import { api } from './api';
import { h, modal, modKey } from './dom';

export function showGuide(onClose?: () => void): void {
  const step = (n: number, title: string, text: string) =>
    h('div', { class: 'guide-step' }, h('div', { class: 'num' }, String(n)), h('div', {}, h('h3', {}, title), h('p', {}, text)));
  modal('快速上手', h('div', { class: 'guide' },
    step(1, '双击一个单词', '右边会显示中文意思、读音和例句。查过的词自动记进「生词本」。按住 Ctrl 把指针停在单词上，不用点也能查。'),
    step(2, '拖选一句话', '按住鼠标拖过一句话再松开，右边显示整句翻译和句子里的难词。翻译要先在设置里接一个 AI 服务。'),
    step(3, '高亮、记一笔', '选中文字后点「高亮」，或点「记一笔」写下想法。点页面上的高亮可以换颜色或删除。'),
    step(4, '笔记和生词带走', '笔记可以导出到 Obsidian 或存成 Markdown，生词可以导出成 Anki 卡片。'),
    h('p', { class: 'muted' }, `随时按 F1 再看这页。读到哪里会自动记住，下次打开接着读。`)),
  { onClose, buttons: [{ label: '开始阅读', primary: true }] });
}

export function showShortcuts(): void {
  const rows: [string, string][] = [
    ['打开 PDF', `${modKey}+O`], ['查找', `${modKey}+F`], ['前往页', `${modKey}+G`], ['目录', `${modKey}+T`],
    ['后退 / 前进', 'Alt+← / Alt+→'], ['放大 / 缩小 / 适合宽度', `${modKey}+= / ${modKey}+- / ${modKey}+0`],
    ['查询选中的文字 / 扩展到整句', `${modKey}+D / ${modKey}+Shift+D`], ['高亮', `${modKey}+Shift+H`], ['记一笔', `${modKey}+Shift+N`],
    ['复制引用（带书名页码）', `${modKey}+Shift+C`], ['笔记 / 生词本', `${modKey}+Shift+L / ${modKey}+Shift+V`],
    ['导出本书笔记到 Obsidian', `${modKey}+Shift+E`], ['导出全部生词卡到 Anki', `${modKey}+Alt+E`], ['设置', `${modKey}+,`], ['快速上手', 'F1'],
    ['悬停查词', '按住 Ctrl 指向单词'], ['清掉选区和查询', 'Esc'], ['翻页', 'PageUp / PageDown / 空格'],
  ];
  modal('快捷键', h('table', { class: 'shortcuts' }, ...rows.map(([a, k]) => h('tr', {}, h('td', {}, a), h('td', {}, h('kbd', {}, k))))));
}

export async function showAbout(): Promise<void> {
  const info = await api.info();
  const link = (text: string, url: string) => h('a', { href: '#', onclick: (e: Event) => { e.preventDefault(); void api.openExternal(url); } }, text);
  modal('关于 DD Reader', h('div', { class: 'about' },
    h('img', { src: './icon.png', alt: '', class: 'logo small' }),
    h('p', {}, h('b', {}, `DD Reader ${info.version}`), `（${info.platform === 'win32' ? 'Windows' : info.platform === 'linux' ? 'Linux' : info.platform}）`),
    h('p', {}, '读英文 PDF 的阅读器：查词、翻译、笔记。'),
    h('p', { class: 'small' }, '词典：', link('ECDICT', 'https://github.com/skywind3000/ECDICT'), '（MIT）。PDF 显示：', link('pdf.js', 'https://github.com/mozilla/pdf.js'), '（Apache-2.0）。界面：Electron（MIT）。'),
    h('p', { class: 'small' }, link('项目主页', 'https://github.com/Staninbui/dd-reader'), ' · MIT 许可')));
}
