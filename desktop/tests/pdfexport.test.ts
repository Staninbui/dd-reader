import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { PDFDocument, PDFName, PDFArray, PDFDict } from 'pdf-lib';
import { annotatedCopy } from '../src/pdfexport';
import type { Annotation } from '../shared/types';

const sample = new Uint8Array(readFileSync(new URL('../resources/sample/welcome.pdf', import.meta.url)));
const a = (over: Partial<Annotation>): Annotation => ({
  id: 'x', fingerprint: 'f', pageIndex: 0, pageLabel: '', rects: [[72, 600, 300, 614]], kind: 'highlight', color: 'yellow',
  quote: 'q', thought: '蜜蜂', createdAt: '', updatedAt: '', ...over,
});

describe('annotated pdf', () => {
  it('writes standard markup annotations and keeps the original bytes untouched', async () => {
    const before = sample.slice();
    const { bytes, written } = await annotatedCopy(sample, [a({}), a({ id: 'y', kind: 'underline', color: 'blue', pageIndex: 1 }), a({ id: 'z', kind: 'strike', thought: '' })]);
    expect(written).toBe(3);
    expect(Buffer.compare(Buffer.from(before), Buffer.from(sample))).toBe(0);
    const doc = await PDFDocument.load(bytes);
    const kinds = (i: number) => ((doc.getPage(i).node.lookup(PDFName.of('Annots')) as PDFArray).asArray().map((r) => (doc.context.lookup(r) as PDFDict).get(PDFName.of('Subtype'))!.toString()));
    expect(kinds(0)).toEqual(['/Highlight', '/StrikeOut']);
    expect(kinds(1)).toEqual(['/Underline']);
    const first = doc.context.lookup((doc.getPage(0).node.lookup(PDFName.of('Annots')) as PDFArray).get(0)) as PDFDict;
    expect(first.get(PDFName.of('Contents'))!.toString()).toMatch(/^<FEFF/i);
    expect(first.get(PDFName.of('QuadPoints'))).toBeTruthy();
  });
});
