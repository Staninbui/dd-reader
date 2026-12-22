import { test, expect, _electron as electron } from '@playwright/test';
import { mkdtempSync, writeFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

// Opens a large PDF (make one with any 800-page file at /tmp/big.pdf) and reports timings.
test('a large PDF opens quickly', async () => {
  test.skip(!existsSync('/tmp/big.pdf'), 'needs /tmp/big.pdf');
  const dataDir = mkdtempSync(join(tmpdir(), 'dd-data-'));
  writeFileSync(join(dataDir, 'settings.json'), JSON.stringify({ seenGuide: true }));
  const t0 = Date.now();
  const app = await electron.launch({ ...(process.env.DD_EXE ? { executablePath: process.env.DD_EXE, args: ['--no-sandbox', '/tmp/big.pdf'] } : { args: ['.', '--no-sandbox', '/tmp/big.pdf'] }), env: { ...process.env, DDREADER_DATA_DIR: dataDir, NODE_OPTIONS: '' } });
  const page = await app.firstWindow();
  await expect(page.locator('.textLayer span').first()).toBeVisible({ timeout: 30000 });
  const firstPage = Date.now() - t0;
  await page.locator('.page-input').fill('700');
  await page.locator('.page-input').press('Enter');
  const t1 = Date.now();
  await expect(page.locator('.page[data-page-number="700"] .textLayer span').first()).toBeVisible({ timeout: 30000 });
  const jump = Date.now() - t1;
  const metrics = await app.evaluate(({ app }) => app.getAppMetrics().reduce((s, m) => s + m.memory.workingSetSize, 0));
  console.log(JSON.stringify(await app.evaluate(({ app }) => app.getAppMetrics().map((m) => [m.type, Math.round(m.memory.workingSetSize / 1024)]))));
  console.log(`first page ${firstPage} ms (incl. app start), jump to p700 ${jump} ms, total memory ${(metrics / 1024).toFixed(0)} MB`);
  await app.close();
});
