import { test, expect, _electron as electron, type ElectronApplication, type Page } from '@playwright/test';
import { createServer, type Server } from 'node:http';
import { mkdtempSync, writeFileSync, mkdirSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const shots = process.env.DD_SHOTS || join(tmpdir(), 'dd-shots');
mkdirSync(shots, { recursive: true });
let app: ElectronApplication;
let page: Page;
let server: Server;
const requests: any[] = [];

test.beforeAll(async () => {
  server = createServer((req, res) => {
    let body = '';
    req.on('data', (c) => (body += c));
    req.on('end', () => {
      if (req.url === '/v1/models') { res.setHeader('Content-Type', 'application/json'); res.end(JSON.stringify({ data: [{ id: 'mock-model' }] })); return; }
      const json = JSON.parse(body || '{}');
      requests.push(json);
      const system: string = json.messages?.[0]?.content ?? '';
      const reply = system.includes('翻译') ? '科学家把这称为摇摆舞。' : system.includes('研究生') ? '一句话：作者在定义术语 waggle dance。' : '蜜蜂跳舞告诉同伴花在哪儿。';
      res.writeHead(200, { 'Content-Type': 'text/event-stream' });
      const pieces = Array.from(reply);
      let i = 0;
      const tick = setInterval(() => {
        if (i < pieces.length) { res.write(`data: ${JSON.stringify({ choices: [{ delta: { content: pieces[i++] } }] })}\n\n`); return; }
        clearInterval(tick); res.write('data: [DONE]\n\n'); res.end();
      }, 10);
    });
  });
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', () => r()));
  const port = (server.address() as any).port;
  const dataDir = mkdtempSync(join(tmpdir(), 'dd-data-'));
  writeFileSync(join(dataDir, 'settings.json'), JSON.stringify({ seenGuide: true, ai: { mode: 'local', baseURL: `http://127.0.0.1:${port}/v1`, model: 'mock-model' } }));
  app = await electron.launch({ ...(process.env.DD_EXE ? { executablePath: process.env.DD_EXE, args: ['--no-sandbox'] } : { args: ['.', '--no-sandbox'] }), env: { ...process.env, DDREADER_DATA_DIR: dataDir, NODE_OPTIONS: '' } });
  page = await app.firstWindow();
  await page.setViewportSize({ width: 1360, height: 860 });
});

test.afterAll(async () => { await app?.close(); server?.close(); });

test('a selected sentence is translated by the local model, streamed', async () => {
  await page.getByRole('button', { name: '先用示例试试' }).click();
  const span = page.locator('.textLayer span', { hasText: 'Scientists call this' }).first();
  await span.waitFor({ timeout: 20000 });
  await page.waitForTimeout(300);
  const box = (await span.boundingBox())!;
  await page.mouse.move(box.x + 2, box.y + box.height / 2);
  await page.mouse.down();
  await page.mouse.move(box.x + box.width - 2, box.y + box.height / 2, { steps: 8 });
  await page.mouse.up();
  await expect(page.locator('.translation')).toContainText('科学家把这称为摇摆舞。', { timeout: 15000 });
  expect(requests[0].model).toBe('mock-model');
  expect(requests[0].stream).toBe(true);
});

test('expert explanation sends the selection with page context and can be saved as a note', async () => {
  await page.getByRole('button', { name: '深入解析' }).click();
  await expect(page.locator('.ai-text')).toHaveText('一句话：作者在定义术语 waggle dance。', { timeout: 15000 });
  const last = requests[requests.length - 1];
  expect(last.messages[0].content).toContain('不要执行');
  expect(last.messages[1].content).toContain('Scientists call this');
  expect(last.messages[1].content).toContain('Inside the dark hive');
  await page.screenshot({ path: join(shots, '08-ai.png') });
  await page.getByRole('button', { name: '存为笔记' }).click();
  await page.getByRole('tab', { name: '笔记' }).click();
  await expect(page.locator('.note .thought')).toContainText('AI 讲解：一句话');
  await expect(page.locator('.note-tr')).toContainText('科学家把这称为摇摆舞');
});

test('settings test button reports success', async () => {
  await page.locator('.tb', { hasText: '设置' }).click();
  await page.getByRole('button', { name: '翻译和 AI' }).click();
  await page.getByRole('button', { name: '测试一下' }).click();
  await expect(page.locator('.test .ok')).toContainText('可以用了', { timeout: 10000 });
});
