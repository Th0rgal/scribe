window.addEventListener('load', async () => {
  const post = data => fetch('/probe', {method:'POST', body:JSON.stringify(data)});
  await window.__SCRIBE_OPEN_PATH__('fixture.md', 'note');
  window.__SCRIBE_TOGGLE_MODE__();
  const events = [];
  // PointerEvent can retain subpixels where MouseEvent truncates coordinates.
  window.addEventListener('pointermove', e => {
    if (!e.buttons) events.push(['pointermove', Date.now(), e.clientX, e.clientY]);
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
