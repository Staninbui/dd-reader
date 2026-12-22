// Copies pdf.js character maps and standard fonts next to the window's files, so PDFs with
// CJK text or unembedded standard fonts display correctly offline.
import { cpSync, mkdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const pdfjs = join(root, 'node_modules', 'pdfjs-dist');
mkdirSync(join(root, 'public', 'pdfjs'), { recursive: true });
for (const dir of ['cmaps', 'standard_fonts']) cpSync(join(pdfjs, dir), join(root, 'public', 'pdfjs', dir), { recursive: true });
console.log('pdf.js assets copied');
