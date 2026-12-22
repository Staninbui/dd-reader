import { test, expect, _electron as electron } from '@playwright/test';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const shots = process.env.DD_SHOTS || join(tmpdir(), 'dd-shots');

test('dragging inside the left column of a two-column page stays in that column', async () => {
  const dataDir = mkdtempSync(join(tmpdir(), 'dd-data-'));
  writeFileSync(join(dataDir, 'settings.json'), JSON.stringify({ seenGuide: true }));
  const app = await electron.launch({ ...(process.env.DD_EXE ? { executablePath: process.env.DD_EXE, args: ['--no-sandbox'] } : { args: ['.', '--no-sandbox'] }), env: { ...process.env, DDREADER_DATA_DIR: dataDir, NODE_OPTIONS: '' } });
  const page = await app.firstWindow();
  await page.setViewportSize({ width: 1360, height: 860 });
  await page.getByRole('button', { name: '先用示例试试' }).click();
  await expect(page.locator('.page-input')).toHaveValue('1', { timeout: 20000 });
  await page.locator('.page-input').fill('2');
  await page.locator('.page-input').press('Enter');
  const a = page.locator('.page[data-page-number="2"] .textLayer span', { hasText: 'Since the classic' }).first();
  await a.waitFor({ timeout: 20000 });
  await a.scrollIntoViewIfNeeded();
  const b = page.locator('.page[data-page-number="2"] .textLayer span', { hasText: 'symbolic signal' }).first();
  const ab = (await a.boundingBox())!, bb = (await b.boundingBox())!;
  await page.mouse.move(ab.x + 2, ab.y + ab.height / 2);
  await page.mouse.down();
  await page.mouse.move(bb.x + bb.width - 2, bb.y + bb.height / 2, { steps: 10 });
  await page.mouse.up();
  await expect(page.locator('.quote')).toBeVisible({ timeout: 10000 });
  const quote = await page.locator('.quote').textContent();
  console.log('QUOTE:', quote);
  expect(quote).toContain('Since the classic');
  expect(quote).not.toContain('Results');
  await page.screenshot({ path: join(shots, '09-columns.png') });
  await app.close();
});
