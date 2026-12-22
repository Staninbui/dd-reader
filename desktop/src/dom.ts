// Tiny DOM helpers: elements, toasts and modal dialogs.
type Child = Node | string | null | undefined | false;

export function h<K extends keyof HTMLElementTagNameMap>(tag: K, attrs: Record<string, any> = {}, ...children: Child[]): HTMLElementTagNameMap[K] {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (v === undefined || v === null || v === false) continue;
    if (k === 'class') el.className = v;
    else if (k === 'style' && typeof v === 'object') Object.assign(el.style, v);
    else if (k.startsWith('on') && typeof v === 'function') el.addEventListener(k.slice(2).toLowerCase(), v);
    else if (k === 'html') el.innerHTML = v;
    else if (v === true) el.setAttribute(k, '');
    else el.setAttribute(k, String(v));
  }
  for (const c of children) if (c !== null && c !== undefined && c !== false) el.append(c);
  return el;
}

export function clear(el: Element): void { while (el.firstChild) el.firstChild.remove(); }

let toastBox: HTMLElement | null = null;
export function toast(message: string, opts: { action?: string; onAction?: () => void; kind?: 'info' | 'error' | 'ok'; ms?: number } = {}): void {
  if (!toastBox) { toastBox = h('div', { class: 'toasts', role: 'status', 'aria-live': 'polite' }); document.body.append(toastBox); }
  const t = h('div', { class: `toast ${opts.kind ?? 'info'}` }, h('span', {}, message));
  if (opts.action && opts.onAction) {
    t.append(h('button', { class: 'link', onclick: () => { opts.onAction!(); t.remove(); } }, opts.action));
  }
  t.append(h('button', { class: 'close', 'aria-label': '关闭', onclick: () => t.remove() }, '×'));
  toastBox.append(t);
  setTimeout(() => t.remove(), opts.ms ?? (opts.action ? 8000 : opts.kind === 'error' ? 9000 : 4000));
}

export function modal(title: string, body: Node, opts: { wide?: boolean; onClose?: () => void; buttons?: { label: string; primary?: boolean; onClick?: () => boolean | void | Promise<boolean | void> }[] } = {}): () => void {
  const close = () => { backdrop.remove(); document.removeEventListener('keydown', onKey, true); opts.onClose?.(); };
  const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') { e.stopPropagation(); close(); } };
  const footer = h('div', { class: 'modal-buttons' });
  for (const b of opts.buttons ?? [{ label: '好的', primary: true }]) {
    footer.append(h('button', { class: b.primary ? 'primary' : '', onclick: async () => { if ((await b.onClick?.()) !== false) close(); } }, b.label));
  }
  const box = h('div', { class: `modal${opts.wide ? ' wide' : ''}`, role: 'dialog', 'aria-modal': 'true', 'aria-label': title },
    h('div', { class: 'modal-head' }, h('h2', {}, title), h('button', { class: 'close', 'aria-label': '关闭', onclick: close }, '×')),
    h('div', { class: 'modal-body' }, body), footer);
  const backdrop = h('div', { class: 'backdrop', onmousedown: (e: MouseEvent) => { if (e.target === backdrop) close(); } }, box);
  document.body.append(backdrop);
  document.addEventListener('keydown', onKey, true);
  const first = box.querySelector<HTMLElement>('input, select, textarea, button.primary');
  setTimeout(() => first?.focus(), 30);
  return close;
}

export function prompt(title: string, label: string, value = '', secret = false): Promise<string | null> {
  return new Promise((resolve) => {
    const input = h('input', { type: secret ? 'password' : 'text', value, 'aria-label': label, autocomplete: 'off' });
    let done = false;
    const close = modal(title, h('label', { class: 'field' }, h('span', {}, label), input), {
      onClose: () => { if (!done) resolve(null); },
      buttons: [{ label: '取消' }, { label: '确定', primary: true, onClick: () => { done = true; resolve(input.value); } }],
    });
    input.addEventListener('keydown', (e) => { if (e.key === 'Enter') { done = true; resolve(input.value); close(); } });
  });
}

export function confirmBox(title: string, message: string, ok = '确定'): Promise<boolean> {
  return new Promise((resolve) => {
    let done = false;
    modal(title, h('p', {}, message), {
      onClose: () => { if (!done) resolve(false); },
      buttons: [{ label: '取消' }, { label: ok, primary: true, onClick: () => { done = true; resolve(true); } }],
    });
  });
}

export const isMac = navigator.platform.toLowerCase().includes('mac');
export const modKey = isMac ? '⌘' : 'Ctrl';
