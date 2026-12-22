// Builds the offline English–Chinese dictionary shipped with DD Reader for Windows and Linux.
// Source: ECDICT by skywind3000 (MIT), pinned to one commit and checked by SHA-256.
// Output: resources/dict/ecdict.tsv.gz, one entry per line, sorted by lowercased word.
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { gzipSync } from 'node:zlib';

const COMMIT = '39cfb9672c0906b63569e0453c2e6abfb9ab182a';
const SHA256 = 'd1ecbdf9ee2b920afb6f430ca6b6bb9f559588cf0dff86e04bd255f9390843cc';
const BASE = `https://raw.githubusercontent.com/skywind3000/ECDICT/${COMMIT}`;

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const cacheDir = join(root, '.cache');
const outDir = join(root, 'resources', 'dict');
const csvPath = join(cacheDir, `ecdict-${COMMIT.slice(0, 8)}.csv`);

async function download(url) {
  const res = await fetch(url);
  if (!res.ok) throw new Error(`${url}: HTTP ${res.status}`);
  return Buffer.from(await res.arrayBuffer());
}

mkdirSync(cacheDir, { recursive: true });
mkdirSync(outDir, { recursive: true });
if (process.argv.includes('--if-missing') && existsSync(join(outDir, 'ecdict.tsv.gz'))) process.exit(0);
let csv;
if (existsSync(csvPath)) csv = readFileSync(csvPath);
else {
  console.log('downloading ECDICT…');
  csv = await download(`${BASE}/ecdict.csv`);
}
const digest = createHash('sha256').update(csv).digest('hex');
if (digest !== SHA256) throw new Error(`ECDICT checksum mismatch: ${digest}`);
writeFileSync(csvPath, csv);
writeFileSync(join(outDir, 'ECDICT-LICENSE.txt'), await download(`${BASE}/LICENSE`));

/** Minimal RFC 4180 reader: quoted fields may hold commas, quotes ("") and newlines. */
function* rows(text) {
  let i = 0;
  const n = text.length;
  while (i < n) {
    const row = [];
    for (;;) {
      let field = '';
      if (text[i] === '"') {
        i++;
        for (;;) {
          const q = text.indexOf('"', i);
          if (q < 0) { field += text.slice(i); i = n; break; }
          field += text.slice(i, q);
          i = q + 1;
          if (text[i] === '"') { field += '"'; i++; } else break;
        }
      } else {
        let j = i;
        while (j < n && text[j] !== ',' && text[j] !== '\n' && text[j] !== '\r') j++;
        field = text.slice(i, j);
        i = j;
      }
      row.push(field);
      if (text[i] === ',') { i++; continue; }
      if (text[i] === '\r') i++;
      if (text[i] === '\n') i++;
      break;
    }
    yield row;
  }
}

const clean = (s) => s.replace(/\\n/g, '\n').replace(/\r/g, '').replace(/\t/g, ' ').trim().replace(/\n/g, '\\n');
const num = (s) => (s && s !== '0' ? s : '');

let header;
const out = [];
for (const r of rows(csv.toString('utf8'))) {
  if (!header) { header = r; continue; }
  const e = Object.fromEntries(header.map((h, k) => [h, r[k] ?? '']));
  const word = e.word.trim();
  if (!word || !e.translation) continue;
  const signal = num(e.frq) || num(e.bnc) || e.tag || num(e.collins) || num(e.oxford);
  const plain = word.split(' ').length <= 3 && /^[A-Za-z][A-Za-z' -]*$/.test(word) && word.length <= 24 && e.definition;
  if (!signal && !plain) continue;
  out.push([word.toLowerCase(), [word, clean(e.phonetic), clean(e.translation), clean(e.definition), e.exchange.trim(),
    e.tag.trim(), num(e.collins), num(e.oxford), num(e.frq), num(e.bnc)].join('\t')]);
}
const byKey = (a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0);
out.sort(byKey);
// Inflected forms → dictionary word ("ran" → "run"), so the app never builds this at start-up.
const formTypes = new Set(['p', 'd', 'i', '3', 'r', 't', 's']);
const kept = new Set(out.map((x) => x[0]));
const forms = new Map();
for (const [key, line] of out) {
  const exchange = line.split('\t')[4] ?? '';
  for (const part of exchange.split('/')) {
    const i = part.indexOf(':');
    if (i <= 0 || !formTypes.has(part.slice(0, i))) continue;
    const form = part.slice(i + 1).toLowerCase().trim();
    if (form && form !== key && !forms.has(form)) forms.set(form, key);
  }
}
const formLines = [...forms].filter(([, lemma]) => kept.has(lemma)).sort(byKey).map(([f, l]) => `${f}\t${l}`);
// One file: entries, a line with a single form feed, then the form table.
const body = out.map((x) => x[1]).join('\n') + '\n\f\n' + formLines.join('\n') + '\n';
const gz = gzipSync(Buffer.from(body, 'utf8'), { level: 9 });
writeFileSync(join(outDir, 'ecdict.tsv.gz'), gz);
console.log(`${out.length} entries, ${formLines.length} forms, ${(gz.length / 1e6).toFixed(1)} MB`);
