window.addEventListener('load', async () => {
  const post = data => fetch('/probe', {method:'POST', body:JSON.stringify(data)});
  await window.__SCRIBE_OPEN_PATH__('fixture.md', 'note');
  window.__SCRIBE_TOGGLE_MODE__();
  if (new URLSearchParams(location.search).has('geometry')) {
    await document.fonts.ready;
    await new Promise(resolve => setTimeout(resolve, 600));
    try {
      const view = document.querySelector('.cm-content').cmTile.root.view;
      const rect = ({left, top, right, bottom}) => ({left, top, right, bottom});
      // Independent oracle: plain ASCII fixture rows separated by a blank line.
      // Use both halves of wide glyphs, away from ambiguous midpoint rounding.
      const rows = [...view.contentDOM.querySelectorAll('.cm-line')].filter(line => {
        const box = line.getBoundingClientRect();
        return /^Row \d{4} /.test(line.textContent) && box.top > 50 && box.bottom < innerHeight - 20;
      });
      if (rows.length < 4) throw Error('Too few visible fixture rows');
      const targets = [2, 19, 31, 49, 64, 69].map((column, i) => {
        const line = rows[Math.round(i * (rows.length - 1) / 5)];
        const row = Number(line.textContent.slice(4, 8));
        const from = view.state.doc.line(row * 2 + 1).from;
        const walker = document.createTreeWalker(line, NodeFilter.SHOW_TEXT);
        let node = walker.nextNode(), offset = column;
        while (offset >= node.length) {
          offset -= node.length;
          node = walker.nextNode();
        }
        const range = document.createRange();
        range.setStart(node, offset);
        range.setEnd(node, offset + 1);
        const glyph = range.getBoundingClientRect();
        const after = i % 2;
        const x = Math.round((glyph.left + glyph.width * (after ? .8 : .2)) * 4) / 4;
        const y = Math.round((glyph.top + glyph.height / 2) * 4) / 4;
        return {row, column, char:node.data[offset], glyph:rect(glyph), x, y,
                expected:from + column + after, edge:after ? glyph.right : glyph.left,
                intended:view.posAtCoords({x, y})};
      });
      let down, pointer;
      window.addEventListener('pointermove', e => {
        if (!e.buttons) pointer = {x:e.clientX, y:e.clientY};
      }, true);
      window.addEventListener('mousedown', e => {
        const x = e.clientX, y = e.clientY;
        down = {x, y, pointer, target:e.target.className, inEditor:view.contentDOM.contains(e.target), delivered:view.posAtCoords({x, y})};
        pointer = null;
      }, true);
      window.addEventListener('mouseup', e => requestAnimationFrame(() => {
        const cursor = view.dom.querySelector('.cm-cursor-primary, .cm-cursor');
        const {head, anchor} = view.state.selection.main;
        const caret = view.coordsAtPos(head);
        const selection = getSelection();
        const dom = selection.rangeCount && selection.getRangeAt(0).getBoundingClientRect();
        post({click:{...down, head, anchor, buttons:e.buttons, painted:cursor && rect(cursor.getBoundingClientRect()),
          caret:caret && rect(caret), dom:dom && rect(dom)}});
      }), true);
      post({width:innerWidth, height:innerHeight, dpr:devicePixelRatio, line:view.state.doc.line(1).text, targets});
    } catch (error) {
      post({error:String(error)});
    }
    return;
  }
  const events = [];
  // PointerEvent can retain subpixels where MouseEvent truncates coordinates.
  window.addEventListener('pointermove', e => {
    events.push(['pointermove', Date.now(), e.clientX, e.clientY, e.buttons]);
  }, {capture:true, passive:true});
  for (const type of ['mousedown', 'mousemove', 'mouseup', 'wheel', 'scroll']) {
    window.addEventListener(type, e => {
      events.push([type, Date.now(), e.clientX, e.clientY, e.buttons, e.target.scrollTop,
                   type === 'mouseup' ? String(getSelection()).length : null]);
    }, {capture:true, passive:true});
  }
  setInterval(() => {
    if (events.length) post(events.splice(0));
  }, 300);
  setTimeout(() => post({width:innerWidth, height:innerHeight, dpr:devicePixelRatio, line:document.querySelector('.cm-line')?.textContent}), 300);
});
