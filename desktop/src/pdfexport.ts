// "导出带批注的 PDF": a copy of the PDF with marks as standard PDF annotations (highlight,
// underline, strike-out) that Acrobat, browsers and other readers show and print. The
// original file is never changed.
import { PDFDocument, PDFName, PDFString, PDFArray, PDFDict, PDFHexString } from 'pdf-lib';
import type { Annotation, MarkColor } from '../shared/types';

const rgb: Record<MarkColor, [number, number, number]> = {
  yellow: [1, 0.86, 0.25], green: [0.55, 0.85, 0.45], blue: [0.45, 0.7, 1], pink: [1, 0.55, 0.72], purple: [0.72, 0.58, 1],
};

const subtype = { highlight: 'Highlight', underline: 'Underline', strike: 'StrikeOut' } as const;

export async function annotatedCopy(original: Uint8Array, notes: Annotation[]): Promise<{ bytes: Uint8Array; written: number }> {
  const doc = await PDFDocument.load(original, { updateMetadata: false, ignoreEncryption: false });
  const ctx = doc.context;
  let written = 0;
  for (const a of notes) {
    if (a.pageIndex >= doc.getPageCount() || !a.rects.length) continue;
    const page = doc.getPage(a.pageIndex);
    const xs = a.rects.flatMap((r) => [r[0], r[2]]), ys = a.rects.flatMap((r) => [r[1], r[3]]);
    const rect = [Math.min(...xs), Math.min(...ys), Math.max(...xs), Math.max(...ys)];
    const [cr, cg, cb] = rgb[a.color];
    // QuadPoints per rect: top-left, top-right, bottom-left, bottom-right.
    const quads = a.rects.flatMap(([x1, y1, x2, y2]) => [x1, y2, x2, y2, x1, y1, x2, y1]);
    // Appearance: what the mark looks like, for readers that don't draw it themselves.
    const ops: string[] = [];
    for (const [x1, y1, x2, y2] of a.rects) {
      const w = x2 - x1, hgt = y2 - y1;
      if (a.kind === 'highlight') ops.push(`${x1} ${y1} ${w} ${hgt} re f`);
      else if (a.kind === 'underline') ops.push(`${x1} ${y1 + hgt * 0.06} ${w} ${Math.max(0.8, hgt * 0.07)} re f`);
      else ops.push(`${x1} ${y1 + hgt * 0.45} ${w} ${Math.max(0.8, hgt * 0.07)} re f`);
    }
    const stream = ctx.stream(`/GS0 gs ${cr} ${cg} ${cb} rg ${ops.join(' ')}`, {
      Type: 'XObject', Subtype: 'Form', BBox: rect, Matrix: [1, 0, 0, 1, 0, 0],
      Resources: { ExtGState: { GS0: { Type: 'ExtGState', BM: a.kind === 'highlight' ? 'Multiply' : 'Normal', CA: 1, ca: a.kind === 'highlight' ? 0.55 : 1 } } },
    });
    const ap = ctx.register(stream);
    const text = [a.thought.trim(), a.translation ? `译文：${a.translation.trim()}` : ''].filter(Boolean).join('\n\n');
    const annot = ctx.obj({
      Type: 'Annot', Subtype: subtype[a.kind], Rect: rect, QuadPoints: quads, C: [cr, cg, cb], F: 4, T: PDFString.of('DD Reader'),
      CA: a.kind === 'highlight' ? 0.55 : 1, AP: { N: ap }, NM: PDFString.of(`ddr-${a.id}`),
    }) as PDFDict;
    if (text) annot.set(PDFName.of('Contents'), PDFHexString.fromText(text));
    const ref = ctx.register(annot);
    let annots = page.node.lookup(PDFName.of('Annots'));
    if (!(annots instanceof PDFArray)) { annots = ctx.obj([]); page.node.set(PDFName.of('Annots'), annots); }
    (annots as PDFArray).push(ref);
    written++;
  }
  return { bytes: await doc.save({ useObjectStreams: false }), written };
}

