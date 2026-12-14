window.addEventListener('load', async () => {
  const post = data => fetch('/probe', {method:'POST', body:JSON.stringify(data)});
  await window.__SCRIBE_OPEN_PATH__('fixture.md', 'note');
  window.__SCRIBE_TOGGLE_MODE__();
  const events = [];
  for (const type of ['mousedown', 'mousemove', 'mouseup', 'wheel', 'scroll']) {
    window.addEventListener(type, e => {
      events.push([type, Date.now(), e.clientX, e.clientY, e.buttons, e.target.scrollTop,
                   type === 'mouseup' ? String(getSelection()).length : null]);
    }, {capture:true, passive:true});
  }
  setInterval(() => {
    if (events.length) post(events.splice(0));
  }, 300);
  setTimeout(() => post({width:innerWidth, height:innerHeight, line:document.querySelector('.cm-line')?.textContent}), 300);
});
