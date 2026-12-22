// Builds the sample PDF opened by "先用示例试试": an easy page for first-time readers and a
// short paper-style page for researchers. All text is original to this project (MIT).
import { PDFDocument, StandardFonts, rgb } from 'pdf-lib';
import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const doc = await PDFDocument.create();
doc.setTitle('Welcome to DD Reader');
doc.setAuthor('DD Reader');
const serif = await doc.embedFont(StandardFonts.TimesRoman);
const serifBold = await doc.embedFont(StandardFonts.TimesRomanBold);
const sans = await doc.embedFont(StandardFonts.Helvetica);
const W = 595, H = 842;

function wrap(text, font, size, width) {
  const lines = [];
  for (const para of text.split('\n')) {
    let line = '';
    for (const word of para.split(' ')) {
      const next = line ? `${line} ${word}` : word;
      if (font.widthOfTextAtSize(next, size) > width && line) { lines.push(line); line = word; } else line = next;
    }
    lines.push(line);
  }
  return lines;
}

function block(page, text, { x, y, width, font = serif, size = 13, leading = 1.5, color = rgb(0.1, 0.1, 0.12) }) {
  for (const line of wrap(text, font, size, width)) {
    page.drawText(line, { x, y, size, font, color });
    y -= size * leading;
  }
  return y;
}

// Page 1: an easy story.
let p = doc.addPage([W, H]);
let y = block(p, 'Welcome to DD Reader', { x: 72, y: 760, width: 450, font: serifBold, size: 26 });
y = block(p, 'Try it: double-click any word on this page.', { x: 72, y: y - 6, width: 450, font: sans, size: 12, color: rgb(0.23, 0.43, 0.97) });
y -= 18;
y = block(p, 'How Bees Talk', { x: 72, y, width: 450, font: serifBold, size: 17 });
y -= 4;
const story = [
  'When a honeybee finds a field full of flowers, she flies home to tell her sisters. But bees cannot speak, so how do they share the news? They dance.',
  'Inside the dark hive, the bee walks in a small circle, then runs straight ahead while shaking her body from side to side. Scientists call this the waggle dance. The direction of the straight run points the way to the flowers, compared with the position of the sun. The longer she waggles, the farther away the food is.',
  'The other bees crowd around her and follow her steps. A few minutes later, many of them leave the hive and fly straight to the flowers, even though they have never been there before. Isn\'t that remarkable?',
  'Now drag your mouse across the whole sentence above to see its translation and the difficult words in it. Then press the highlight button to keep it.',
];
for (const para of story) { y = block(p, para, { x: 72, y, width: 450 }) - 10; }

// Page 2: a paper-style page in two columns.
p = doc.addPage([W, H]);
y = block(p, 'Estimating Foraging Distance from Waggle-Run Duration: A Simple Linear Model', { x: 60, y: 770, width: 475, font: serifBold, size: 16, leading: 1.3 });
y = block(p, 'DD Reader Sample Paper · For practice only', { x: 60, y: y - 2, width: 475, font: sans, size: 10, color: rgb(0.4, 0.4, 0.45) });
y -= 10;
y = block(p, 'Abstract. We propose a minimal linear model that relates the duration of a honeybee\'s waggle run to the distance of the advertised food source. Using synthetic observations, we show that the model explains most of the variance at short and medium distances, whereas its accuracy declines beyond three kilometres, presumably because of wind and landscape effects that the model deliberately ignores.', { x: 60, y, width: 475, size: 11, leading: 1.45 });
y -= 14;
const colW = 225, left = 60, right = 310, top = y;
let ly = block(p, '1  Introduction', { x: left, y: top, width: colW, font: serifBold, size: 12 });
ly = block(p, 'Since the classic behavioural studies of the twentieth century, the waggle dance has been regarded as a symbolic signal that encodes both direction and distance. Direction is conveyed by the angle of the run relative to gravity, which corresponds to the angle between the food source and the sun. Distance, by contrast, is thought to be encoded by the duration of the run, although the precise mapping varies between colonies and environments.', { x: left, y: ly - 2, width: colW, size: 10.5, leading: 1.45 });
ly = block(p, '2  Model', { x: left, y: ly - 8, width: colW, font: serifBold, size: 12 });
ly = block(p, 'Let d denote the distance to the food source and t the mean waggle-run duration. We assume d = a t + b, where a and b are colony-specific constants estimated by ordinary least squares. The assumption of linearity is a simplification; nevertheless, it provides an interpretable baseline against which richer models can be compared.', { x: left, y: ly - 2, width: colW, size: 10.5, leading: 1.45 });
let ry = block(p, '3  Results', { x: right, y: top, width: colW, font: serifBold, size: 12 });
ry = block(p, 'On simulated data with moderate noise, the fitted model achieved a coefficient of determination of 0.91 for distances below three kilometres. Residuals increased markedly at greater distances, suggesting that bees may integrate visual flow rather than flight time alone. Fig. 1 is omitted in this sample.', { x: right, y: ry - 2, width: colW, size: 10.5, leading: 1.45 });
ry = block(p, '4  Discussion', { x: right, y: ry - 8, width: colW, font: serifBold, size: 12 });
ry = block(p, 'The present results should be interpreted with caution: they rely on synthetic observations and ignore inter-individual variability. Future work should test the model against field recordings and examine whether a logarithmic relation, consistent with the hypothesis of optic-flow odometry, fits long-distance dances better.', { x: right, y: ry - 2, width: colW, size: 10.5, leading: 1.45 });
block(p, 'Tip: select a long sentence and try the expert explanation (AI) in the panel on the right.', { x: 60, y: 70, width: 475, font: sans, size: 10, color: rgb(0.23, 0.43, 0.97) });

mkdirSync(join(root, 'resources', 'sample'), { recursive: true });
writeFileSync(join(root, 'resources', 'sample', 'welcome.pdf'), await doc.save());
console.log('sample written');
