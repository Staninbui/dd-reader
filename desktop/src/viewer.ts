// The PDF view: pdf.js's own continuous viewer, plus our marks layer, selection geometry,
// page text for sentences, a simple back/forward history and reading position.
import * as pdfjsLib from 'pdfjs-dist';
import workerUrl from 'pdfjs-dist/build/pdf.worker.min.mjs?url';
import 'pdfjs-dist/web/pdf_viewer.css';
import type { Annotation, PdfRect } from '../shared/types';

(globalThis as any).pdfjsLib = pdfjsLib;
pdfjsLib.GlobalWorkerOptions.workerSrc = workerUrl;

type ViewerModule = typeof import('pdfjs-dist/web/pdf_viewer.mjs');
let viewerModule: Promise<ViewerModule> | null = null;
const loadViewer = () => (viewerModule ??= import('pdfjs-dist/web/pdf_viewer.mjs'));

export interface SelectionInfo {
  text: string;
  pageIndex: number;
  rects: PdfRect[];
  /** Offsets into this page's layer text, for the sentence around it. */
  start: number;
  end: number;
}

interface LayerText { text: string; nodes: { node: Text; start: number }[] }

export interface Location { page: number; top: number }

export class Reader {
  readonly container: HTMLDivElement;
  readonly viewerEl: HTMLDivElement;
  doc: pdfjsLib.PDFDocumentProxy | null = null;
  pageLabels: string[] | null = null;
  outline: any[] | null = null;
  private viewer: InstanceType<ViewerModule['PDFViewer']> | null = null;
  private linkService: InstanceType<ViewerModule['PDFLinkService']> | null = null;
  private findController: InstanceType<ViewerModule['PDFFindController']> | null = null;
  private eventBus: InstanceType<ViewerModule['EventBus']> | null = null;
  private marks = new Map<number, Annotation[]>();
  private pageTextCache = new Map<number, LayerText>();
  private back: Location[] = [];
  private forward: Location[] = [];
  onPageChange: (page: number, count: number) => void = () => {};
  onScaleChange: (scale: number) => void = () => {};
  onMarkClick: (a: Annotation, x: number, y: number) => void = () => {};
  onFindResult: (current: number, total: number, state: number) => void = () => {};
  onScroll: () => void = () => {};

  constructor(host: HTMLElement) {
    this.container = document.createElement('div');
    this.container.className = 'viewer-container';
    this.container.tabIndex = 0;
    this.viewerEl = document.createElement('div');
    this.viewerEl.className = 'pdfViewer';
    this.container.append(this.viewerEl);
    host.append(this.container);
    this.container.addEventListener('scroll', () => this.onScroll(), { passive: true });
    this.container.addEventListener('mouseup', (e) => this.handleClick(e));
    // Ctrl + wheel zooms, like every other reader.
    this.container.addEventListener('wheel', (e) => {
      if (!e.ctrlKey || !this.viewer) return;
      e.preventDefault();
      this.zoomBy(e.deltaY < 0 ? 1.1 : 1 / 1.1);
    }, { passive: false });
  }

  /** Asks for a password; null cancels. `again` is true after a wrong one. */
  askPassword: (again: boolean) => Promise<string | null> = async () => null;

  async open(data: Uint8Array): Promise<void> {
    const m = await loadViewer();
    this.close();
    this.eventBus = new m.EventBus();
    this.linkService = new m.PDFLinkService({ eventBus: this.eventBus, externalLinkTarget: m.LinkTarget.BLANK, externalLinkRel: 'noopener noreferrer' });
    this.findController = new m.PDFFindController({ eventBus: this.eventBus, linkService: this.linkService });
    this.viewer = new m.PDFViewer({
      container: this.container, viewer: this.viewerEl, eventBus: this.eventBus, linkService: this.linkService,
      findController: this.findController, textLayerMode: 1, annotationMode: pdfjsLib.AnnotationMode.ENABLE,
      removePageBorders: false, maxCanvasPixels: 2 ** 25,
    });
    this.linkService.setViewer(this.viewer);
    // Remember where we were before following a link, for "back".
    const goTo = this.linkService.goToDestination.bind(this.linkService);
    this.linkService.goToDestination = async (dest: any) => { this.pushHistory(); return goTo(dest); };
    this.eventBus.on('pagesinit', () => { if (this.viewer) this.viewer.currentScaleValue = 'page-width'; });
    this.eventBus.on('pagechanging', (e: { pageNumber: number }) => this.onPageChange(e.pageNumber, this.doc?.numPages ?? 0));
    this.eventBus.on('scalechanging', (e: { scale: number }) => this.onScaleChange(e.scale));
    this.eventBus.on('pagerendered', (e: { pageNumber: number }) => this.drawMarks(e.pageNumber - 1));
    this.eventBus.on('textlayerrendered', (e: { pageNumber: number }) => { this.pageTextCache.delete(e.pageNumber - 1); this.drawMarks(e.pageNumber - 1); });
    this.eventBus.on('updatefindmatchescount', (e: any) => this.onFindResult(e.matchesCount?.current ?? 0, e.matchesCount?.total ?? 0, -1));
    this.eventBus.on('updatefindcontrolstate', (e: any) => this.onFindResult(e.matchesCount?.current ?? 0, e.matchesCount?.total ?? 0, e.state));

    const task = pdfjsLib.getDocument({
      data, cMapUrl: './pdfjs/cmaps/', cMapPacked: true, standardFontDataUrl: './pdfjs/standard_fonts/',
      enableXfa: false,
    });
    task.onPassword = (update: (pw: string) => void, reason: number) => {
      void this.askPassword(reason === pdfjsLib.PasswordResponses.INCORRECT_PASSWORD).then((pw) => {
        if (pw === null) void task.destroy(); else update(pw);
      });
    };
    this.doc = await task.promise;
    const ready = new Promise<void>((resolve) => this.eventBus!.on('pagesinit', () => resolve(), { once: true }));
    this.viewer.setDocument(this.doc);
    this.linkService.setDocument(this.doc, null);
    this.findController.setDocument(this.doc);
    [this.pageLabels, this.outline] = await Promise.all([this.doc.getPageLabels().catch(() => null), this.doc.getOutline().catch(() => null)]);
    await ready;
  }

  close(): void {
    this.viewer?.setDocument(null as any);
    void this.doc?.destroy();
    this.doc = null;
    this.marks.clear();
    this.pageTextCache.clear();
    this.back = [];
    this.forward = [];
    this.viewerEl.innerHTML = '';
  }

  get pageCount(): number { return this.doc?.numPages ?? 0; }
  get currentPage(): number { return this.viewer?.currentPageNumber ?? 1; }
  get scale(): number { return this.viewer?.currentScale ?? 1; }
  get scaleValue(): string { return this.viewer?.currentScaleValue ?? 'page-width'; }

  label(pageIndex: number): string {
    return this.pageLabels?.[pageIndex]?.trim() ?? '';
  }

  setScale(value: string | number): void {
    if (!this.viewer) return;
    this.viewer.currentScaleValue = String(value);
  }

  zoomBy(factor: number): void {
    if (!this.viewer) return;
    const next = Math.min(6, Math.max(0.3, this.viewer.currentScale * factor));
    this.viewer.currentScale = next;
  }

  // ---- position & history ----
  location(): Location {
    const page = this.currentPage;
    const div = this.pageDiv(page - 1);
    if (!div) return { page, top: 0 };
    const top = (this.container.scrollTop - div.offsetTop) / Math.max(1, div.offsetHeight);
    return { page, top: Math.min(1, Math.max(0, top)) };
  }

  restore(loc: Location): void {
    if (!this.viewer) return;
    this.viewer.currentPageNumber = Math.min(Math.max(1, loc.page), this.pageCount);
    requestAnimationFrame(() => {
      const div = this.pageDiv(loc.page - 1);
      if (div) this.container.scrollTop = div.offsetTop + loc.top * div.offsetHeight;
    });
  }

  pushHistory(): void {
    this.back.push(this.location());
    if (this.back.length > 50) this.back.shift();
    this.forward = [];
  }

  goBack(): boolean {
    const loc = this.back.pop();
    if (!loc) return false;
    this.forward.push(this.location());
    this.restore(loc);
    return true;
  }

  goForward(): boolean {
    const loc = this.forward.pop();
    if (!loc) return false;
    this.back.push(this.location());
    this.restore(loc);
    return true;
  }

  goToPage(page: number): void {
    if (!this.viewer) return;
    this.pushHistory();
    this.viewer.currentPageNumber = Math.min(Math.max(1, page), this.pageCount);
  }

  /** Page number from what the reader typed: a printed label ("iv", "12") or a PDF page number. */
  resolvePage(input: string): number | null {
    const t = input.trim();
    if (!t) return null;
    const byLabel = this.pageLabels?.findIndex((l) => l?.trim().toLowerCase() === t.toLowerCase()) ?? -1;
    if (byLabel >= 0) return byLabel + 1;
    const n = Number(t);
    return Number.isInteger(n) && n >= 1 && n <= this.pageCount ? n : null;
  }

  async goToOutline(dest: unknown): Promise<void> {
    if (!this.linkService) return;
    await this.linkService.goToDestination(dest as any);
  }

  scrollToRect(pageIndex: number, rect: PdfRect | undefined): void {
    if (!this.viewer) return;
    this.pushHistory();
    const view = this.viewer.getPageView(pageIndex) as any;
    if (!rect || !view) { this.viewer.currentPageNumber = pageIndex + 1; return; }
    const [, top] = view.viewport.convertToViewportPoint(rect[0], Math.max(rect[1], rect[3]));
    this.viewer.currentPageNumber = pageIndex + 1;
    requestAnimationFrame(() => {
      const div = this.pageDiv(pageIndex);
      if (div) this.container.scrollTop = div.offsetTop + top - this.container.clientHeight / 3;
      this.flash(pageIndex, rect);
    });
  }

  private flash(pageIndex: number, rect: PdfRect): void {
    const div = this.pageDiv(pageIndex);
    const view = this.viewer?.getPageView(pageIndex) as any;
    if (!div || !view) return;
    const box = this.rectToPercent(view, rect);
    const el = document.createElement('div');
    el.className = 'dd-flash';
    Object.assign(el.style, box);
    div.append(el);
    setTimeout(() => el.remove(), 1600);
  }

  // ---- find ----
  find(query: string, again = false, previous = false): void {
    this.eventBus?.dispatch('find', { source: this, type: again ? 'again' : '', query, caseSensitive: false, entireWord: false, highlightAll: true, findPrevious: previous, matchDiacritics: false });
  }

  clearFind(): void {
    this.eventBus?.dispatch('findbarclose', { source: this });
  }

  // ---- marks ----
  setMarks(all: Annotation[]): void {
    this.marks.clear();
    for (const a of all) {
      const list = this.marks.get(a.pageIndex) ?? [];
      list.push(a);
      this.marks.set(a.pageIndex, list);
    }
    for (let i = 0; i < this.pageCount; i++) this.drawMarks(i);
  }

  private pageDiv(pageIndex: number): HTMLElement | null {
    return this.viewerEl.querySelector<HTMLElement>(`.page[data-page-number="${pageIndex + 1}"]`);
  }

  private rectToPercent(view: any, r: PdfRect): Record<string, string> {
    const vp = view.viewport;
    const [x1, y1, x2, y2] = vp.convertToViewportRectangle(r);
    const left = Math.min(x1, x2), top = Math.min(y1, y2), w = Math.abs(x2 - x1), hgt = Math.abs(y2 - y1);
    return { left: `${(left / vp.width) * 100}%`, top: `${(top / vp.height) * 100}%`, width: `${(w / vp.width) * 100}%`, height: `${(hgt / vp.height) * 100}%` };
  }

  drawMarks(pageIndex: number): void {
    const div = this.pageDiv(pageIndex);
    const view = this.viewer?.getPageView(pageIndex) as any;
    if (!div || !view) return;
    let layer = div.querySelector<HTMLElement>('.dd-marks');
    const list = this.marks.get(pageIndex) ?? [];
    if (!list.length) { layer?.remove(); return; }
    if (!layer) {
      layer = document.createElement('div');
      layer.className = 'dd-marks';
      const text = div.querySelector('.textLayer');
      if (text) div.insertBefore(layer, text); else div.append(layer);
    }
    layer.innerHTML = '';
    for (const a of list) {
      for (const r of a.rects) {
        const el = document.createElement('div');
        el.className = `dd-mark ${a.kind} ${a.color}${a.thought.trim() ? ' has-note' : ''}`;
        el.dataset.id = a.id;
        Object.assign(el.style, this.rectToPercent(view, r));
        layer.append(el);
      }
    }
  }

  private handleClick(e: MouseEvent): void {
    if (e.button !== 0) return;
    const sel = window.getSelection();
    if (sel && !sel.isCollapsed) return;
    const target = (e.target as HTMLElement).closest('.page') as HTMLElement | null;
    if (!target) return;
    const pageIndex = Number(target.dataset.pageNumber) - 1;
    const list = this.marks.get(pageIndex);
    if (!list?.length) return;
    const view = this.viewer?.getPageView(pageIndex) as any;
    const box = target.getBoundingClientRect();
    const [px, py] = view.viewport.convertToPdfPoint(e.clientX - box.left - target.clientLeft, e.clientY - box.top - target.clientTop);
    const hit = list.find((a) => a.rects.some((r) => px >= Math.min(r[0], r[2]) - 1 && px <= Math.max(r[0], r[2]) + 1 && py >= Math.min(r[1], r[3]) - 1 && py <= Math.max(r[1], r[3]) + 1));
    if (hit) this.onMarkClick(hit, e.clientX, e.clientY);
  }

  // ---- selection ----
  private layerText(pageIndex: number): LayerText | null {
    const cached = this.pageTextCache.get(pageIndex);
    if (cached) return cached;
    const layer = this.pageDiv(pageIndex)?.querySelector('.textLayer');
    if (!layer) return null;
    const nodes: LayerText['nodes'] = [];
    let text = '';
    let lastSize = 0;
    const sizeOf = (el: HTMLElement) => parseFloat(el.style.getPropertyValue('--font-height')) || 0;
    const walk = (el: Node) => {
      for (const child of Array.from(el.childNodes)) {
        if (child.nodeType === Node.ELEMENT_NODE && (child as HTMLElement).tagName === 'SPAN' && (child as HTMLElement).parentElement === layer) {
          // A new line in another font size (a heading next to body text) starts a new paragraph.
          const size = sizeOf(child as HTMLElement);
          if (size && lastSize && text.endsWith('\n') && Math.max(size, lastSize) / Math.min(size, lastSize) > 1.15) text += '\n';
          if (size) lastSize = size;
        }
        if (child.nodeType === Node.TEXT_NODE) {
          nodes.push({ node: child as Text, start: text.length });
          text += (child as Text).data;
        } else if (child.nodeName === 'BR') {
          text += '\n';
        } else if (child.nodeType === Node.ELEMENT_NODE) {
          const before = text.length;
          walk(child);
          // Separate spans that sit next to each other without a space.
          if (text.length > before && (child as HTMLElement).tagName === 'SPAN' && !/\s$/.test(text) && (child as HTMLElement).parentElement === layer) text += ' ';
        }
      }
    };
    walk(layer);
    const result = { text, nodes };
    this.pageTextCache.set(pageIndex, result);
    return result;
  }

  private offsetOf(lt: LayerText, node: Node, offset: number): number | null {
    if (node.nodeType === Node.TEXT_NODE) {
      const hit = lt.nodes.find((n) => n.node === node);
      return hit ? hit.start + offset : null;
    }
    // An element boundary: use the first text node at or after it.
    const child = node.childNodes[offset] ?? null;
    const after = lt.nodes.find((n) => child ? (child === n.node || child.contains(n.node) || !!(child.compareDocumentPosition(n.node) & Node.DOCUMENT_POSITION_FOLLOWING)) : !!(node.compareDocumentPosition(n.node) & Node.DOCUMENT_POSITION_FOLLOWING));
    return after ? after.start : lt.text.length;
  }

  pageText(pageIndex: number): string {
    return this.layerText(pageIndex)?.text ?? '';
  }

  selection(): SelectionInfo | null {
    const sel = window.getSelection();
    if (!sel || sel.isCollapsed || !sel.rangeCount) return null;
    const range = sel.getRangeAt(0);
    const startPage = (range.startContainer instanceof Element ? range.startContainer : range.startContainer.parentElement)?.closest('.page') as HTMLElement | null;
    if (!startPage || !this.viewerEl.contains(startPage)) return null;
    const pageIndex = Number(startPage.dataset.pageNumber) - 1;
    const text = sel.toString();
    if (!text.trim()) return null;
    const view = this.viewer?.getPageView(pageIndex) as any;
    const box = startPage.getBoundingClientRect();
    const rects: PdfRect[] = [];
    for (const r of Array.from(range.getClientRects())) {
      if (r.width < 1 || r.height < 2) continue;
      const cx = r.left + r.width / 2, cy = r.top + r.height / 2;
      if (cx < box.left || cx > box.right || cy < box.top || cy > box.bottom) continue;
      const ox = box.left + startPage.clientLeft, oy = box.top + startPage.clientTop;
      const [x1, y1] = view.viewport.convertToPdfPoint(r.left - ox, r.top - oy);
      const [x2, y2] = view.viewport.convertToPdfPoint(r.right - ox, r.bottom - oy);
      rects.push([Math.min(x1, x2), Math.min(y1, y2), Math.max(x1, x2), Math.max(y1, y2)]);
    }
    const lt = this.layerText(pageIndex);
    let start = 0, end = 0;
    if (lt) {
      start = this.offsetOf(lt, range.startContainer, range.startOffset) ?? 0;
      end = startPage.contains(range.endContainer) ? this.offsetOf(lt, range.endContainer, range.endOffset) ?? start + text.length : lt.text.length;
    }
    return { text, pageIndex, rects: mergeLineRects(rects), start, end };
  }

  /** Selects layer text [start, end) on a page, e.g. to grow a selection to its sentence. */
  selectOffsets(pageIndex: number, start: number, end: number): boolean {
    const lt = this.layerText(pageIndex);
    if (!lt) return false;
    const locate = (off: number): [Text, number] | null => {
      let found: { node: Text; start: number } | null = null;
      for (const n of lt.nodes) { if (n.start <= off) found = n; else break; }
      if (!found) return null;
      return [found.node, Math.min(found.node.data.length, off - found.start)];
    };
    const a = locate(start), b = locate(end);
    if (!a || !b) return false;
    const range = document.createRange();
    range.setStart(a[0], a[1]);
    range.setEnd(b[0], b[1]);
    const sel = window.getSelection()!;
    sel.removeAllRanges();
    sel.addRange(range);
    return true;
  }

  /** Chapter title for a page, from the outline (nearest heading at or before the page). */
  async chapterFor(pageIndex: number): Promise<string> {
    if (!this.doc || !this.outline?.length) return '';
    let best = '';
    let bestPage = -1;
    const visit = async (items: any[]) => {
      for (const item of items) {
        try {
          let dest = item.dest;
          if (typeof dest === 'string') dest = await this.doc!.getDestination(dest);
          if (Array.isArray(dest) && dest[0]) {
            const p = typeof dest[0] === 'object' ? await this.doc!.getPageIndex(dest[0]) : Number(dest[0]);
            if (p <= pageIndex && p >= bestPage) { best = item.title; bestPage = p; }
          }
        } catch { /* broken outline entry */ }
        if (item.items?.length) await visit(item.items);
      }
    };
    await visit(this.outline);
    return best.trim();
  }
}

/** Joins selection rectangles that sit on the same line into one. */
export function mergeLineRects(rects: PdfRect[]): PdfRect[] {
  const sorted = [...rects].sort((a, b) => b[3] - a[3] || a[0] - b[0]);
  const out: PdfRect[] = [];
  for (const r of sorted) {
    const last = out[out.length - 1];
    if (last) {
      const h = Math.min(last[3] - last[1], r[3] - r[1]);
      const overlap = Math.min(last[3], r[3]) - Math.max(last[1], r[1]);
      if (overlap > h * 0.6 && r[0] <= last[2] + h * 1.2 && r[2] >= last[0] - h * 1.2) {
        last[0] = Math.min(last[0], r[0]); last[1] = Math.min(last[1], r[1]);
        last[2] = Math.max(last[2], r[2]); last[3] = Math.max(last[3], r[3]);
        continue;
      }
    }
    out.push([...r] as PdfRect);
  }
  return out;
}
