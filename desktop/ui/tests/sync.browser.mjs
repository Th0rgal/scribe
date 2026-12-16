// Build dist first. CHROMIUM=/path/to/chromium node tests/sync.browser.mjs
import assert from 'node:assert/strict';
import { chromium } from 'playwright-core';
import { preview } from 'vite';

const server = await preview({ preview: { host: '127.0.0.1', port: 0 } });
let browser;
try {
  const origin = `http://127.0.0.1:${server.httpServer.address().port}`;
  browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
  const page = await browser.newPage();
  page.setDefaultTimeout(5000);
  const path = 'phone/test.md';
  let markdown = 'Original';
  const writes = [];
  const errors = [];
  page.on('pageerror', e => errors.push(e.message));
  await page.route('**/*', route => {
    const request = route.request();
    const url = new URL(request.url());
    if (url.origin !== origin) return route.abort();
    if (!url.pathname.startsWith('/api/')) return route.continue();
    if (url.pathname === '/api/tree') return route.fulfill({ json: { nodes: markdown === null ? [] :
      [{ type: 'note', name: 'test.md', rel_path: path, title: 'Test' }] } });
    if (url.pathname === '/api/path' && request.method() === 'DELETE') {
      writes.push(`DELETE ${url.searchParams.get('path')}`);
      markdown = null;
    }
    if (url.pathname === '/api/note') {
      if (request.method() === 'POST') {
        writes.push('POST');
        markdown = request.postDataJSON().markdown;
      }
      if (markdown === null) return route.fulfill({ status: 404, json: {} });
      return route.fulfill({ json: { rel_path: path, markdown } });
    }
    return route.fulfill({ json: {} });
  });
  await page.goto(`${origin}/?native=1&open=${path}`);
  const refresh = () => page.evaluate(() => window.__SCRIBE_RELOAD_TREE__());
  await page.locator('.preview').getByText('Original').waitFor();
  markdown = 'Downloaded';
  await refresh();
  await page.locator('.preview').getByText('Downloaded').waitFor();
  await page.keyboard.press('Control+/');
  const editor = page.locator('.cm-content:focus');
  await editor.waitFor();
  await page.keyboard.press('Control+End');
  await page.keyboard.type(' local');
  await refresh();
  assert.equal(await editor.textContent(), 'Downloaded local');
  assert.deepEqual(writes, [], 'refresh must not flush the debounce');
  markdown = null;
  await refresh();
  await page.getByRole('alert').waitFor();
  assert.equal(await editor.textContent(), 'Downloaded local');
  assert.deepEqual(writes, [], 'remote deletion must not be undone by autosave');
  await page.keyboard.type('!');
  await page.evaluate(() => window.__SCRIBE_DELETE_PATHS__(['phone']));
  await page.waitForTimeout(600);
  assert.deepEqual(writes, ['DELETE phone']);
  await page.locator('.cm-placeholder').waitFor();
  markdown = 'Restored elsewhere';
  await page.evaluate(p => window.__SCRIBE_OPEN_PATH__(p), path);
  await page.locator('.cm-content').getByText('Restored elsewhere').waitFor();
  markdown = null;
  await refresh();
  await page.locator('.cm-placeholder').waitFor();
  assert.deepEqual(writes, ['DELETE phone']);
  // A native delete must wait even if blur already sent the POST.
  markdown = 'Original';
  await page.evaluate(p => window.__SCRIBE_OPEN_PATH__(p), path);
  await page.locator('.cm-content').focus();
  let release;
  const blocked = new Promise(resolve => { release = resolve; });
  await page.route('**/api/note', async route => {
    if (route.request().method() === 'POST') await blocked;
    await route.fallback();
  });
  const saving = page.waitForRequest(r => r.method() === 'POST' && r.url().endsWith('/api/note'));
  await page.keyboard.type('edit');
  await saving;
  await page.evaluate(() => { window.done = window.__SCRIBE_DELETE_PATHS__(['phone']); });
  release();
  await page.evaluate(() => window.done);
  assert.deepEqual(writes, ['DELETE phone', 'POST', 'DELETE phone']);
  assert.equal(markdown, null);
  assert.deepEqual(errors, []);
} finally {
  await browser?.close();
  await server.close();
}
