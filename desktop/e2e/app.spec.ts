import { test, expect, _electron as electron, type ElectronApplication, type Page } from '@playwright/test';
import { mkdtempSync, readFileSync, readdirSync, writeFileSync, mkdirSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const shots = process.env.DD_SHOTS || join(tmpdir(), 'dd-shots');
mkdirSync(shots, { recursive: true });
let app: ElectronApplication;
let page: Page;
let dataDir: string;
let vault: string;
let ankiDir: string;

test.beforeAll(async () => {
  dataDir = mkdtempSync(join(tmpdir(), 'dd-data-'));
  vault = mkdtempSync(join(tmpdir(), 'dd-vault-'));
  ankiDir = mkdtempSync(join(tmpdir(), 'dd-anki-'));
  mkdirSync(join(vault, '.obsidian'));
  writeFileSync(join(dataDir, 'settings.json'), JSON.stringify({ obsidianVault: vault, ankiFolder: ankiDir, seenGuide: true }));
  app = await electron.launch({ ...(process.env.DD_EXE ? { executablePath: process.env.DD_EXE, args: ['--no-sandbox'] } : { args: ['.', '--no-sandbox'] }), env: { ...process.env, DDREADER_DATA_DIR: dataDir, NODE_OPTIONS: '' } });
  page = await app.firstWindow();
  await page.setViewportSize({ width: 1360, height: 860 });
});

test.afterAll(async () => { await app?.close(); });

test('home screen offers to open a PDF or the sample', async () => {
  await expect(page.getByRole('button', { name: '打开 PDF' })).toBeVisible();
  await page.screenshot({ path: join(shots, '01-home.png') });
});

test('sample opens and double-click looks a word up offline', async () => {
  await page.getByRole('button', { name: '先用示例试试' }).click();
  await expect(page.locator('.textLayer span').first()).toBeVisible({ timeout: 20000 });
  const word = page.locator('.textLayer span', { hasText: 'honeybee' }).first();
  await word.waitFor();
  const box = (await word.boundingBox())!;
  // "When a honeybee finds" — double-click on "honeybee".
  const text = (await word.textContent())!;
  const i = text.indexOf('honeybee');
  const x = box.x + box.width * ((i + 4) / text.length);
  await page.mouse.dblclick(x, box.y + box.height / 2);
  await expect(page.locator('.word')).toHaveText(/honeybee/i, { timeout: 15000 });
  await expect(page.locator('.meanings')).toContainText('蜜蜂');
  await page.screenshot({ path: join(shots, '02-word.png') });
});

test('a form finds its dictionary word and the sentence is shown', async () => {
  const span = page.locator('.textLayer span', { hasText: 'flies home' }).first();
  const box = (await span.boundingBox())!;
  const text = (await span.textContent())!;
  const i = text.indexOf('flies');
  await page.mouse.dblclick(box.x + box.width * ((i + 2) / text.length), box.y + box.height / 2);
  await expect(page.locator('.word')).toHaveText(/^fly$/i, { timeout: 15000 });
  await expect(page.locator('.from-note')).toContainText('flies');
  await expect(page.locator('.sentence')).toHaveText(/^When a honeybee finds .*flies home to tell her sisters\.$/);
});

test('dragging over a sentence shows hard words and the translation setup', async () => {
  const span = page.locator('.textLayer span', { hasText: 'Scientists call this' }).first();
  const box = (await span.boundingBox())!;
  await page.mouse.move(box.x + 2, box.y + box.height / 2);
  await page.mouse.down();
  await page.mouse.move(box.x + box.width - 2, box.y + box.height / 2, { steps: 8 });
  await page.mouse.up();
  await expect(page.locator('.hard-words .hard').first()).toBeVisible({ timeout: 15000 });
  await expect(page.getByRole('button', { name: '设置翻译' })).toBeVisible();
  await page.screenshot({ path: join(shots, '03-passage.png') });
});

test('highlight with a thought, then it appears in notes and exports to Obsidian and PDF data', async () => {
  await page.getByRole('button', { name: '记一笔' }).click();
  await page.getByLabel('想法').fill('蜜蜂靠跳舞传递方向');
  await page.getByRole('button', { name: '保存笔记' }).click();
  await expect(page.locator('.dd-mark').first()).toBeVisible();
  await page.getByRole('tab', { name: '笔记' }).click();
  await expect(page.locator('.note')).toHaveCount(1);
  await expect(page.locator('.note .thought')).toHaveText('蜜蜂靠跳舞传递方向');
  await page.screenshot({ path: join(shots, '04-notes.png') });
  await page.getByRole('button', { name: '导出到 Obsidian' }).click();
  await expect(page.locator('.toast.ok')).toContainText('条笔记', { timeout: 10000 });
  const files = readdirSync(join(vault, 'DD Reader'));
  expect(files).toHaveLength(1);
  const md = readFileSync(join(vault, 'DD Reader', files[0]!), 'utf8');
  expect(md).toContain('蜜蜂靠跳舞传递方向');
  expect(md).toContain('<!-- dd-reader:start fingerprint=');
  expect(md).toContain('Scientists call this');
  expect(files[0]).toBe('欢迎使用 DD Reader（示例）.md');
});

test('clicking a mark opens its menu and recolours it', async () => {
  const mark = page.locator('.dd-mark').first();
  const box = (await mark.boundingBox())!;
  await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
  await expect(page.locator('.mark-menu')).toBeVisible();
  await page.locator('.mark-menu').getByRole('button', { name: '绿色' }).click();
  await expect(page.locator('.dd-mark.green').first()).toBeVisible();
});

test('words looked up go to the word list and export to Anki', async () => {
  await page.getByRole('tab', { name: '生词本' }).click();
  await expect(page.locator('.word-item')).not.toHaveCount(0);
  await page.screenshot({ path: join(shots, '05-words.png') });
  await page.locator('.words').getByRole('button', { name: '导出到 Anki' }).click();
  await expect(page.locator('.toast.ok').last()).toContainText('生词卡', { timeout: 10000 });
  const txt = readFileSync(join(ankiDir, readdirSync(ankiDir)[0]!), 'utf8');
  expect(txt).toContain('#deck:DD Reader 生词');
  expect(txt).toMatch(/ddr-[0-9a-f]{16}\t/);
});

test('settings open with the AI section', async () => {
  await page.getByRole('button', { name: '设置', exact: false }).filter({ hasText: '设置' }).first().click();
  await page.getByRole('button', { name: '翻译和 AI' }).click();
  await expect(page.getByText('本机模型（免费）')).toBeVisible();
  await page.screenshot({ path: join(shots, '06-settings.png') });
  await page.keyboard.press('Escape');
});

test('reading position is remembered on the home screen', async () => {
  await page.locator('.viewer-container').evaluate((el) => { el.scrollTop = el.scrollHeight; });
  await page.waitForTimeout(1200);
  await page.getByRole('button', { name: '首页' }).click();
  await expect(page.locator('.book')).toHaveCount(1);
  await expect(page.locator('.book-title')).toHaveText('欢迎使用 DD Reader（示例）');
  await expect(page.locator('.book .muted')).toContainText('第 2 页');
  await page.screenshot({ path: join(shots, '07-home-recent.png') });
  await page.locator('.book-open').click();
  await expect(page.locator('.page-input')).toHaveValue('2', { timeout: 15000 });
});
