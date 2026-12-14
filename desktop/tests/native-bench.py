"""Run from the repo root with a packaged Scribe build:

nix shell nixpkgs#sway-unwrapped -c python3 -B desktop/tests/native-bench.py ./result/bin/scribe

The fixture serves the build's UI with stub APIs on an already-bound ephemeral
port, so the wrapper never starts locald. Raw logs remain in the printed directory.
Frame intervals exclude the first (idle) gap. Latency uses host and WPE wall time,
not compositor presentation time. Compare only like backends and similar host load.
"""
import http.server
import json
import math
import os
from pathlib import Path
import signal
import statistics
import subprocess as sp
import sys
import tempfile
import threading
import time

binary = Path(sys.argv[1]).resolve(strict=True)
ui = binary.parents[1] / 'share/scribe/ui'
root = Path(tempfile.mkdtemp(prefix='scribe-native-'))
print(binary, root, flush=True)
text = ''.join(f'Row {i:04d} The quick brown fox jumps over the lazy dog. Synthetic benchmark text.\n\n' for i in range(1200))[:85000]
(root / 'Notes').mkdir()
(root / 'Notes/fixture.md').write_text(text)
reports = []
probe = Path(__file__).with_name('native-probe.js').read_text()


class Fixture(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, body, mime='application/json'):
        self.send_response(200)
        self.send_header('Content-Type', mime)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = self.path.split('?')[0]
        if path == '/':
            index = (ui / 'index.html').read_text()
            self.reply(index.replace('</body>', f'<script>{probe}</script></body>').encode(), 'text/html')
        elif path.startswith('/assets/') and (ui / path[1:]).resolve().parent == ui / 'assets':
            file = ui / path[1:]
            self.reply(file.read_bytes(), {'.js': 'text/javascript', '.css': 'text/css'}.get(file.suffix, 'application/octet-stream'))
        else:
            data = {'/api/note': dict(rel_path='fixture.md', markdown=text), '/api/tree': dict(nodes=[]),
                    '/api/phone/live': dict(connected=False), '/api/record/status': dict(recording=False)}
            self.reply(json.dumps(data.get(path, {})).encode())

    def do_POST(self):
        if self.path == '/probe':
            reports.append(json.loads(self.rfile.read(int(self.headers['Content-Length']))))
        self.reply(b'{}')


server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Fixture)
threading.Thread(target=server.serve_forever, daemon=True).start()
port = str(server.server_port)
env = dict(PATH=os.environ['PATH'], HOME=str(root), XDG_RUNTIME_DIR=str(root), TMPDIR=str(root),
           LANG='C.UTF-8', WLR_BACKENDS='headless', WLR_RENDERER='pixman', WLR_LIBINPUT_NO_DEVICES='1',
           DBUS_SESSION_BUS_ADDRESS='disabled:', SCRIBE_PORT=port, SCRIBE_THEME='light', LEANUI_STATS='1',
           SCRIBE_UI_URL=f'http://127.0.0.1:{port}/?open=fixture.md', XDG_DATA_DIRS='/run/current-system/sw/share')
(root / 'config').write_text('xwayland disable\ndefault_border none\noutput * mode 1280x800\nseat seat0 fallback true\n')
processes = []


def start(name, *args):
    with (root / name).open('wb') as log:
        processes.append(sp.Popen(args, env=env, cwd=root, stdout=log, stderr=sp.STDOUT, start_new_session=True))


def wait(test):
    for _ in range(200):
        if test():
            return
        if any(p.poll() is not None for p in processes):
            break
        time.sleep(.05)
    raise RuntimeError(f'not ready; see {root}')


def stats(values):
    if not values:
        return None
    return dict(n=len(values), median=round(statistics.median(values), 2), p95=round(sorted(values)[math.ceil(.95 * len(values))-1], 2))


try:
    start('sway.log', 'sway', '-c', root / 'config')
    wait(lambda: list(root.glob('sway-ipc*.sock')) and list(root.glob('wayland-?')))
    env['WAYLAND_DISPLAY'] = next(root.glob('wayland-?')).name
    from native_pointer import virtual_mouse
    mouse = virtual_mouse(root / env['WAYLAND_DISPLAY'])
    start('app.log', binary)
    wait(lambda: any(isinstance(r, dict) and r.get('line', '').startswith('Row 0000') for r in reports))
    time.sleep(.6)
    ready = next(r for r in reports if isinstance(r, dict))
    print(ready, flush=True)
    if ready['height'] != 800 or ready['width'] != 1060:
        raise RuntimeError('Expected scale 1, 1280x800 with a 220px sidebar')
    # Stationary samples distinguish position error from coalescing during drag.
    errors = []
    for x, y in [(423, 105), (884, 317), (955, 645), (610, 473), (480, 160)]:
        start_index = len(reports)
        mouse(1, x, y, 1280, 800)
        wait(lambda: any(e[0] == 'mousemove' for batch in reports[start_index:] for e in batch))
        move = next(e for batch in reversed(reports[start_index:]) for e in reversed(batch) if e[0] == 'mousemove')
        errors.append(math.hypot(move[2] - (x - 220), move[3] - y))
    print('stationary_error_px', errors, flush=True)
    time.sleep(.5)
    for phase in ['selection', 'scroll']:
        begin = time.monotonic() * 1000
        if phase == 'selection':
            mouse(2, 272, 1)
        sent = []
        for i in range(180):
            x, y = 480 + i * 2, 160 + i * 2
            t = time.time() * 1000
            if phase == 'selection':
                mouse(1, x, y, 1280, 800)
            else:
                mouse(3, 0, 15 * 256)
            sent.append([t, x, y])
            time.sleep(max(0, .01667 - (time.time() - t/1000)))
        if phase == 'selection':
            mouse(2, 272, 0)
        end = time.monotonic() * 1000
        time.sleep(1)
        (root / phase).write_text(json.dumps(dict(begin_ms=begin, end_ms=end, inputs=sent)))
        events = [e for batch in reports if isinstance(batch, list) for e in batch]
        rows = [list(map(int, row.split())) for row in (root / 'leanui-stats.log').read_text().splitlines()[1:]]
        active = [r for r in rows if begin <= r[0] <= end]
        print(phase, 'interval_ms', stats([r[3]/1000 for r in active[1:]]),
              'render_ms', stats([r[2]/1000 for r in active]), flush=True)
        if phase == 'selection':
            # Match unique positions only; dropped/coalesced events have no latency sample.
            targets = {(x-220, y): t for t, x, y in sent}
            moves = [e for e in events if e[0] == 'mousemove' and e[4] == 1]
            delays = [e[1] - targets[tuple(e[2:4])] for e in moves if tuple(e[2:4]) in targets]
            up = next(e for e in events if e[0] == 'mouseup')
            print('drag_moves', len(moves), 'of', len(sent), 'matched_send_to_DOM_ms', stats(delays),
                  'release_error_px', math.hypot(up[2]-618, up[3]-518), 'selected_chars', up[6])
            if not up[6] or not moves:
                raise RuntimeError('No DOM selection')
        else:
            offsets = [e[5] for e in events if e[0] == 'scroll' and e[1] >= sent[0][0] and e[5]]
            print('scroll_events', len(offsets), 'max_scrollTop', max(offsets, default=0))
            if not offsets:
                raise RuntimeError('No DOM scroll')
finally:
    for p in reversed(processes):
        try:
            os.killpg(p.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    server.shutdown()
    server.server_close()
    (root / 'reports.json').write_text(json.dumps(reports))
    for p in processes:
        try:
            p.wait(timeout=2)
        except sp.TimeoutExpired:
            os.killpg(p.pid, signal.SIGKILL)
            p.wait()
