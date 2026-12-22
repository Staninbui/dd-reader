import { test, expect, _electron as electron, type ElectronApplication, type Page } from '@playwright/test';
import { existsSync, mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

let app: ElectronApplication;
let page: Page;

test.beforeAll(async () => {
  const dataDir = mkdtempSync(join(tmpdir(), 'dd-data-'));
  writeFileSync(join(dataDir, 'settings.json'), JSON.stringify({ seenGuide: true }));
  app = await electron.launch({ ...(process.env.DD_EXE ? { executablePath: process.env.DD_EXE, args: ['--no-sandbox'] } : { args: ['.', '--no-sandbox'] }), env: { ...process.env, DDREADER_DATA_DIR: dataDir, NODE_OPTIONS: '' } });
  page = await app.firstWindow();
  await page.setViewportSize({ width: 1360, height: 860 });
});
test.afterAll(async () => { await app?.close(); });

test('holding Ctrl over a word looks it up without clicking', async () => {
  await page.getByRole('button', { name: '先用示例试试' }).click();
  const span = page.locator('.textLayer span', { hasText: 'Inside the dark hive' }).first();
  await span.waitFor({ timeout: 20000 });
  const box = (await span.boundingBox())!;
  const text = (await span.textContent())!;
  const i = text.indexOf('hive');
  await page.mouse.move(box.x + 1, box.y - 30);
  await page.keyboard.down('Control');
  await page.mouse.move(box.x + box.width * ((i + 2) / text.length), box.y + box.height / 2, { steps: 4 });
  await expect(page.locator('.word')).toHaveText(/^hive$/i, { timeout: 10000 });
  await page.keyboard.up('Control');
});

test('a password-protected PDF asks for its password, and a wrong one asks again', async () => {
  test.skip(!existsSync('/tmp/locked.pdf'), 'needs /tmp/locked.pdf (qpdf --encrypt abc abc 256)');
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0]!.webContents.send('open-path', '/tmp/locked.pdf'));
  await expect(page.getByRole('dialog', { name: '这个 PDF 有密码' })).toBeVisible({ timeout: 10000 });
  await page.getByLabel('输入打开密码').fill('wrong');
  await page.getByRole('button', { name: '确定' }).click();
  await expect(page.getByRole('dialog', { name: '密码不对，再试一次' })).toBeVisible({ timeout: 10000 });
  await page.getByLabel('输入打开密码').fill('abc');
  await page.getByRole('button', { name: '确定' }).click();
  await expect(page.locator('.textLayer span').first()).toBeVisible({ timeout: 15000 });
  await expect(page.locator('.doc-title')).toHaveText('locked');
});

test('notes from every book can be searched and opened from another book', async () => {
  await page.locator('.tb', { hasText: '首页' }).click();
  await page.getByRole('button', { name: '先用示例试试' }).click();
  const span = page.locator('.textLayer span', { hasText: 'Scientists call this' }).first();
  await span.waitFor({ timeout: 20000 });
  await page.waitForTimeout(300);
  const box = (await span.boundingBox())!;
  await page.mouse.move(box.x + 2, box.y + box.height / 2);
  await page.mouse.down();
  await page.mouse.move(box.x + box.width - 2, box.y + box.height / 2, { steps: 8 });
  await page.mouse.up();
  await page.locator('.actions button.primary').first().click();
  await expect(page.locator('.dd-mark').first()).toBeVisible();
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0]!.webContents.send('open-path', '/tmp/locked.pdf'));
  await page.getByLabel('输入打开密码').fill('abc');
  await page.getByRole('button', { name: '确定' }).click();
  await expect(page.locator('.doc-title')).toHaveText('locked', { timeout: 15000 });
  await page.getByRole('tab', { name: '笔记' }).click();
  await page.getByLabel('范围').first().selectOption('all');
  await expect(page.locator('.note-book').first()).toHaveText('欢迎使用 DD Reader（示例）');
  await page.getByLabel('搜索笔记').fill('waggle');
  await expect(page.locator('.note')).toHaveCount(1);
  await page.locator('.note-quote').first().click();
  await expect(page.locator('.doc-title')).toHaveText('欢迎使用 DD Reader（示例）', { timeout: 15000 });
});
