// bun install --frozen-lockfile
// CHROMIUM=/path/to/chromium bun tests/editor.browser.mjs
import assert from 'node:assert/strict';
import { chromium } from 'playwright-core';
import { createServer } from 'vite';

const passage = 'Café 👩🏽‍💻 é 東京';
const markdown = ['Start', `[link](https://example.invalid/${'long'.repeat(120)}) **formatted**`, passage, 'Last line', ''].join('\n');
const server = await createServer({
  server: { host: '127.0.0.1', port: 0, strictPort: false, hmr: false },
  optimizeDeps: { include: [] },
  plugins: [{
    name: 'editor-test-probe',
    resolveId: id => id === '/probe.js' ? id : null,
    load: id => id === '/probe.js' ? `export { EditorView } from '@codemirror/view'` : null,
  }],
});
let browser;
try {
  await server.listen();
  const origin = `http://127.0.0.1:${server.httpServer.address().port}`;
  browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
  const { geometry } = await import('./geometry.mjs');
  for (const [index, scale] of [1, 1.25, 1.5, 1.6, 1.75, 2].entries()) {
    const theme = index % 2 ? 'light' : 'dark';
    const [width, height] = [[1200, 800], [1120, 760], [1440, 900], [1280, 720], [1024, 768], [1366, 820]][index];
    const page = await browser.newPage({ colorScheme: theme, deviceScaleFactor: scale, viewport: { width, height } });
    page.setDefaultTimeout(10000);
    page.setDefaultNavigationTimeout(45000);
    const errors = [], prompts = [];
    page.on('pageerror', e => errors.push(e.message));
    await page.route('**/*', route => {
      const url = new URL(route.request().url());
      if (url.origin !== origin) return route.abort();
      if (!url.pathname.startsWith('/api/')) return route.continue();
      if (url.pathname === '/api/health') return route.fulfill({ json: { tree_revision: 1 } });
      if (url.pathname === '/api/tree') return route.fulfill({ json: { nodes: ['Journal', 'Notes'].map(folder => ({
        type: 'folder', name: folder, rel_path: folder, children: [{ type: 'note', title: 'Untitled Note', name: 'My note.md', rel_path: `${folder}/My note.md` }],
      })) } });
      if (url.pathname === '/api/copilot/selection') prompts.push(route.request().postDataJSON());
      return route.fulfill({ json: url.pathname === '/api/note' ? { markdown, rel_path: 'test.md' } :
        url.pathname === '/api/copilot/selection' ? { readonly: true, reply: 'Résumé 🐈' } : {} });
    });
    await page.goto(`${origin}/?open=test.md`);
    await page.locator('.preview').getByText(passage, { exact: false }).first().waitFor();
    if (index === 0) {
      await page.evaluate(() => {
        window.webkit = { messageHandlers: { leanuiNative: { postMessage: msg => {
          if (JSON.parse(msg).command === 'vault_changed') window.refreshed = true;
        } } } };
      });
      await page.waitForFunction(() => window.refreshed);
      await page.evaluate(() => Object.defineProperty(navigator, 'share', {
        value: async ({ text }) => { window.sharedMarkdown = text; },
      }));
      await page.locator('.mode-tabs button').filter({ hasText: 'Share' }).click();
      assert.equal(await page.evaluate(() => window.sharedMarkdown), markdown);
    }
    const key = k => page.keyboard.press(k);
    const editor = page.locator('.cm-content');
    const line = i => editor.locator('.cm-line').nth(i);
    const settle = () => page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))));
    await key('Control+/');
    await page.locator('.cm-content:focus').waitFor();
    assert.equal(await line(1).textContent(), markdown.split('\n')[1]);
    await key('Control+/');
    await settle();
    assert.ok(await editor.isVisible());
    assert.equal(await page.locator('html').getAttribute('data-theme'), theme);
    const first = await line(0).boundingBox(), last = await line(3).boundingBox();
    await page.mouse.move(first.x + 2, first.y + first.height / 2);
    await page.mouse.down();
    await page.mouse.move(last.x + last.width / 2, last.y + last.height / 2, { steps: 10 });
    await settle();
    const moved = (await line(3).boundingBox()).y - last.y;
    await page.mouse.up();
    await settle();
    console.log(theme, 'drag displacement:', moved, 'selection:', await page.evaluate(() => getSelection().toString().slice(-35)));
    assert.equal(moved, 0);
    assert.match(await page.evaluate(() => getSelection().toString()), /Last/);
    assert.ok((await line(3).boundingBox()).y > last.y, 'source revealed after release');
    const toolbar = page.locator('.et-selection');
    await toolbar.waitFor();
    await key('Control+End');
    await settle();
    await page.mouse.move(last.x + last.width / 2, last.y + last.height / 2);
    await page.mouse.down();
    await page.mouse.move(first.x + 2, first.y + first.height / 2, { steps: 10 });
    await settle();
    assert.equal((await line(3).boundingBox()).y, last.y);
    assert.equal(await toolbar.isVisible(), false);
    await page.mouse.up();
    await toolbar.waitFor();
    assert.match(await page.evaluate(() => getSelection().toString()), /Last/);
    await key('Control+End');
    await page.locator('.et-plus').click();
    await page.locator('.et-menu input:focus').waitFor();
    for (const event of ['blur', 'pointercancel']) {
      await page.keyboard.type('todo');
      await page.evaluate(type => window.dispatchEvent(type === 'blur' ? new Event(type) : new PointerEvent(type)), event);
      await settle();
      assert.equal(await page.locator('.et-menu').isVisible(), false);
      if (event === 'blur') await page.evaluate(() => window.dispatchEvent(new Event('focus')));
      await page.locator('.cm-content:focus').waitFor();
      await page.locator('.et-plus').click();
      await page.locator('.et-menu input:focus').waitFor();
      assert.equal(await page.locator('.et-menu input').inputValue(), '');
    }
    await page.keyboard.type('todo');
    await key('Enter');
    assert.equal(await line(4).textContent(), '- [ ] ');
    await key('Control+z');
    assert.equal(await line(4).textContent(), '');
    await key('Control+Shift+d');
    await page.locator('.scribe-shell.writing').waitFor();
    await page.keyboard.type('/h');
    await page.locator('.et-menu').waitFor();
    await key('Escape');
    assert.ok(await page.locator('.scribe-shell.writing').isVisible());
    await key('Escape');
    assert.equal(await page.locator('.scribe-shell.writing').count(), 0);
    await key('Backspace');
    await key('Backspace');
    await page.keyboard.type('/copilot');
    await page.locator('.et-menu').waitFor();
    await key('Enter');
    const prompt = page.getByLabel('Copilot prompt');
    await prompt.waitFor();
    await settle();
    assert.match(await page.locator('.cp-scope [aria-pressed=true]').textContent(), /Chat/);
    await key('Escape');
    await page.locator('.cm-content:focus').waitFor();
    assert.equal(await prompt.isVisible(), false);
    await key('Control+k');
    await page.locator('.copilot-pane textarea:focus').waitFor();
    await page.getByLabel('Close Copilot').click();
    await page.locator('.cm-content:focus').waitFor();
    await line(2).click();
    await key('Home');
    await key('Shift+End');
    assert.equal(await page.evaluate(() => getSelection().toString()), passage);
    await key('Control+b');
    assert.equal(await line(2).textContent(), `**${passage}**`);
    await key('Control+z');
    assert.equal(await line(2).textContent(), passage);
    await page.locator('[data-action=ai]').click();
    await key('ArrowDown');
    await key('Enter');
    const replace = page.getByText('Replace selection…');
    await replace.waitFor();
    assert.equal(prompts.length, 1);
    assert.deepEqual(Object.keys(prompts[0]).sort(), ['prompt', 'selection']);
    assert.equal(prompts[0].selection, passage);
    assert.match(prompts[0].prompt, /clarity/);
    await replace.click();
    assert.equal(await page.locator('.cp-review .before').textContent(), passage);
    await page.getByText('Confirm replacement').click();
    assert.equal(await line(2).textContent(), 'Résumé 🐈');
    await key('Control+z');
    assert.equal(await line(2).textContent(), passage);
    await replace.click();
    await page.getByText(/Note or selection changed/).waitFor();
    assert.equal(await page.locator('.cp-review').count(), 0);
    await page.getByLabel('Close Copilot').click();
    // Chromium headless uses an isolated clipboard, never the desktop seat.
    await editor.focus();
    await key('Control+Home');
    await key('Shift+End');
    await key('Control+c');
    await key('End');
    const saved = page.waitForRequest(r => new URL(r.url()).pathname === '/api/note' &&
      r.method() === 'POST' && r.postDataJSON().markdown.startsWith('StartStart\n'));
    await key('Control+v');
    await saved;
    assert.equal(await line(0).textContent(), 'StartStart');
    await key('Control+z');
    assert.equal(await line(0).textContent(), 'Start');
    await key('Control+y');
    assert.equal(await line(0).textContent(), 'StartStart');
    await key('Control+z');
    await geometry(page, scale);
    const input = page.getByLabel('Copilot prompt');
    await page.locator('.cp-scope button').first().click();
    await input.fill('First');
    const single = await input.boundingBox();
    await key('Shift+Enter');
    await page.keyboard.type('Second');
    assert.equal(await input.inputValue(), 'First\nSecond');
    assert.ok((await input.boundingBox()).height > single.height);
    await page.getByRole('button', { name: 'Tag a note' }).click();
    await page.getByRole('option').first().click();
    assert.equal(await input.inputValue(), 'First\nSecond');
    await page.locator('.cp-target').click();
    await input.fill('Review @Un');
    const choices = page.getByRole('option');
    assert.equal(await choices.count(), 2);
    await key('Escape');
    assert.ok(await input.isVisible());
    await input.fill('Review @Untitled N');
    await key('ArrowDown');
    await key('Enter');
    assert.equal(await input.inputValue(), 'Review ');
    const request = page.waitForRequest(r => r.url().endsWith('/api/copilot/chat'));
    await key('Enter');
    const payload = (await request).postDataJSON();
    assert.equal(payload.current_path, 'Notes/My note.md');
    assert.match(payload.messages.at(-1).content, /Notes\/My note\.md/);
    await page.locator('.cp-target').click();
    await input.fill('user@example.org');
    assert.equal(await choices.count(), 0);
    await input.fill('Edit @Journal/');
    await choices.first().click();
    assert.match(await page.locator('.cp-target').textContent(), /Journal\/My note\.md/);
    if (index === 0) {
      const path = 'Journal/Local/recording.md';
      await page.evaluate(() => {
        window.nativeEvents = [];
        window.webkit = { messageHandlers: { leanuiNative: { postMessage: m => window.nativeEvents.push(JSON.parse(m)) } } };
        window.__SCRIBE_NEW_RECORDING__('Journal/Local');
      });
      await page.route('**/api/record/start', r => r.fulfill({ json: { recording: true } }));
      await page.route('**/api/record/stop', r => {
        assert.equal(r.request().postDataJSON().folder, 'Journal/Local');
        return r.fulfill({ json: { rel_path: path } });
      });
      await page.route('**/api/note?path=Journal*', r => r.fulfill({ json: {
        rel_path: path, markdown: '# Recording', audio_rel_path: path.replace('.md', '.wav'),
      } }));
      await page.locator('.orb-record-btn').click();
      await page.locator('.orb-stop-btn').click();
      await page.getByText(`Saved locally · ${path}`).waitFor();
      assert.match(await page.locator('.recording-card audio').getAttribute('src'), /recording\.wav$/);
      assert.equal(await page.evaluate(() => window.nativeEvents.find(e => e.command === 'vault_changed')?.reveal), path);
      await page.evaluate(() => window.__SCRIBE_NEW_RECORDING__());
      await page.route('**/api/record/start', r => r.fulfill({ status: 400, json: { error: 'No microphone' } }));
      await page.locator('.orb-record-btn').click();
      await page.getByRole('alert').getByText(/No microphone/).waitFor();
    }
    assert.deepEqual(errors, []);
    await page.close();
  }
} finally {
  await browser?.close();
  await server.close();
}
