import assert from 'node:assert/strict';

const wrapped = 'North שלום עולם ' + 'café 東京 مرحبا '.repeat(9) + 'target é 👩🏽‍💻 שלום South';
const rows = ['Anchor point', wrapped, '', '- [ ] Verify', '', 'Inline $x^2$ math', '',
  ...Array.from({ length: 480 }, (_, i) => `Paragraph ${i} — ${i % 7 ? 'text' : wrapped}`), 'Finish'];
const markdown = rows.join('\n');

export async function geometry(page, scale) {
  const key = k => page.keyboard.press(k);
  const settle = () => page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))));
  await page.evaluate(async markdown => {
    const { EditorView } = await import('/probe.js');
    const view = window.testView = EditorView.findFromDOM(document.querySelector('.cm-content'));
    view.dispatch({ changes: { from: 0, to: view.state.doc.length, insert: markdown }, selection: { anchor: 0 } });
    await document.fonts.ready;
  }, markdown);
  await settle();
  assert.ok(Math.abs(await page.evaluate(() => devicePixelRatio) - scale) < 1e-6);
  // Obtain glyph rects from a DOM Range independently of CodeMirror's coordsAtPos.
  // The target lines are plain text so UTF-16 offsets also index the source.
  async function point(number, token) {
    const result = await page.evaluate(({ number, token }) => {
      const view = window.testView, line = view.state.doc.line(number);
      const node = Array.from(view.contentDOM.querySelectorAll('.cm-line')).find(el => el.textContent === line.text);
      if (!node) throw Error(`Missing line ${number}`);
      const offset = line.text.lastIndexOf(token);
      if (offset < 0) throw Error(`Missing ${token}`);
      const walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT);
      let start = offset, text;
      while ((text = walker.nextNode()) && start >= text.length) start -= text.length;
      const range = document.createRange();
      range.setStart(text, start);
      range.setEnd(text, start + token.length);
      const rect = range.getBoundingClientRect();
      const x = Math.round(rect.left + rect.width * (token === 'ש' ? .8 : .2));
      const y = Math.round(rect.top + rect.height / 2);
      const expected = line.from + offset;
      return { x, y, expected, hit: view.posAtCoords({ x, y }), visible: view.contentDOM.contains(document.elementFromPoint(x, y)) };
    }, { number, token });
    assert.ok(result.visible, `line ${number} ${token} occluded at ${JSON.stringify(result)}`);
    assert.equal(result.hit, result.expected, `${scale}x ${number} ${token}: ${JSON.stringify(result)}`);
    return result;
  }
  async function click(number, token) {
    const { x, y, expected } = await point(number, token);
    await page.mouse.click(x, y);
    await settle();
    const positions = await page.evaluate(() => {
      const view = window.testView, selection = getSelection();
      return [view.state.selection.main.head, view.posAtDOM(selection.focusNode, selection.focusOffset)];
    });
    assert.deepEqual(positions, [expected, expected], `${scale}x ${token} selection head`);
  }
  const task = page.locator('.cm-live-task');
  await task.waitFor();
  await page.locator('.cm-live-math .katex').waitFor();
  await task.click();
  assert.equal(await page.evaluate(() => window.testView.state.doc.line(4).text), '- [x] Verify');
  await key('Control+z');
  assert.equal(await page.evaluate(() => window.testView.state.doc.line(4).text), '- [ ] Verify');
  const top = await point(2, 'N'), bottom = await point(2, 'S');
  assert.ok(bottom.y > top.y, 'bidi line wraps');
  for (const token of ['N', 'é', '👩🏽‍💻', 'ש', 'S']) await click(2, token);
  const word = await point(1, 'c');
  await page.mouse.dblclick(word.x, word.y);
  assert.equal(await page.evaluate(() => getSelection().toString()), 'Anchor');
  await page.mouse.click(word.x, word.y, { clickCount: 3 });
  assert.equal(await page.evaluate(() => getSelection().toString().trim()), rows[0]);
  await key('Control+Home');
  for (const mode of ['Raw Markdown', 'Live preview']) {
    await page.getByLabel('Note options').click();
    await page.getByText(mode, { exact: true }).click();
    await settle();
    assert.equal(await task.count(), mode === 'Raw Markdown' ? 0 : 1);
    await click(2, 'S');
  }
  await key('Control+/');
  await page.locator('.mode-preview .preview').waitFor();
  await key('Control+/');
  await page.locator('.cm-content:focus').waitFor();
  await key('Control+k');
  const pane = page.locator('.copilot-pane');
  await page.locator('.copilot-pane input:focus').waitFor();
  await settle();
  await click(2, 'S');
  const before = await pane.boundingBox();
  await page.mouse.move(before.x, before.y + 100);
  await page.mouse.down();
  await page.mouse.move(before.x + 70, before.y + 100, { steps: 4 });
  await page.mouse.up();
  await settle();
  assert.ok((await pane.boundingBox()).width < before.width, 'resized Copilot');
  await click(2, 'S');
  await key('Control+End');
  await page.waitForFunction(() => window.testView.scrollDOM.scrollTop > 10000);
  await settle();
  await click(rows.length, 'F');
  assert.equal(await page.evaluate(() => window.testView.state.doc.toString()), markdown);
  console.log(`${scale}x ${page.viewportSize().width}×${page.viewportSize().height} geometry passed`);
}
