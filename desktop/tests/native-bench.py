"""Run from the repo root with a packaged Scribe build:

nix shell nixpkgs#sway-unwrapped -c python3 -B desktop/tests/native-bench.py ./result/bin/scribe
Default --gpu uses GLES2 Sway on renderD128 + Vulkan Scribe (--no-gpu for pixman).
Use --geometry instead of timing for real CodeMirror glyph clicks; --scale 1.25 for
fractional scale and quarter-pixel probes. MouseEvent client coordinates may
be integer-quantized in WebKit. --verify-frames requires strace; discard its timings.

The fixture serves the build's UI with stub APIs on an already-bound ephemeral
port, so the wrapper never starts locald. Raw logs remain in the printed directory.
Frame intervals exclude the first (idle) gap. Latency uses host and WPE wall time,
not compositor presentation time. Compare only like backends and similar host load.
"""
import argparse
import http.server
import json
import math
import os
from pathlib import Path
import signal
import statistics
import subprocess as sp
from native_pointer import virtual_mouse
import tempfile
import threading
import time

parser = argparse.ArgumentParser()
parser.add_argument('binary', type=Path)
parser.add_argument('--gpu', action=argparse.BooleanOptionalAction, default=True, help='require vkInstanced and zeroCopy=true')
parser.add_argument('--geometry', action='store_true', help='check glyph hit testing and caret instead of timing')
parser.add_argument('--scale', type=float, default=1, choices=[1, 1.25, 1.5, 1.6, 1.75, 2])
parser.add_argument('--verify-frames', action='store_true', help='trace WPE frame transport (not for timing)')
args = parser.parse_args()
if args.geometry and args.verify_frames:
    parser.error('--verify-frames requires the timing workload')
binary = args.binary.resolve(strict=True)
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
if args.gpu:
    env.update(WLR_RENDERER='gles2', WLR_RENDER_DRM_DEVICE='/dev/dri/renderD128', ORB_LEANUI_GPU='1')
    for key in ('VK_DRIVER_FILES', 'VK_ICD_FILENAMES', 'VK_ADD_DRIVER_FILES', 'DRI_PRIME',
                'MESA_VK_DEVICE_SELECT', '__EGL_VENDOR_LIBRARY_FILENAMES', 'LIBGL_DRIVERS_PATH'):
        if key in os.environ:
            env[key] = os.environ[key]
    driver = Path('/run/opengl-driver')
    if driver.is_dir():
        env['XDG_DATA_DIRS'] = str(driver / 'share') + ':' + env['XDG_DATA_DIRS']
        env['LD_LIBRARY_PATH'] = str(driver / 'lib')
mode = f'{int(1280*args.scale)}x{int(800*args.scale)}'
(root / 'config').write_text(f'xwayland disable\ndefault_border none\noutput * mode {mode} scale {args.scale}\nseat seat0 fallback true\n')
processes = []


def start(name, *args):
    with (root / name).open('wb') as log:
        processes.append(sp.Popen(args, env=env, cwd=root, stdout=log, stderr=sp.STDOUT, start_new_session=True))


def wait(test):
    for _ in range(900 if args.verify_frames else 300):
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


def geometry(targets, width, height):
    results = []
    for target in targets:
        x, y = target['x'], target['y']
        start_index = len(reports)
        mouse(1, round(4*(x+220)), round(4*y), 4*width, 4*height)
        time.sleep(.08)
        mouse(2, 272, 1)
        time.sleep(.05)
        mouse(2, 272, 0)
        wait(lambda: len(reports) > start_index)
        click = reports[start_index]['click']
        dx, dy = click['x'] - x, click['y'] - y
        pointer = click['pointer']
        delta = [pointer['x'] - x, pointer['y'] - y]
        # Report transport rounding separately; gate on actual hit and both caret boxes.
        painted = click['painted']
        ok = (click['inEditor'] and not click['buttons'] and painted
              and max(map(abs, delta)) * args.scale <= 1.001
              and abs((painted['left'] + painted['right']) / 2 - target['edge']) * args.scale <= 1.001
              and target['expected'] == target['intended'] == click['delivered'] == click['head'] == click['anchor']
              and all(box and abs(box['left'] - target['edge']) <= 1 and box['top'] <= y <= box['bottom']
                      for box in (click['caret'], click['dom'])))
        results.append(dict(target=target, click=click, delta=[dx, dy], pointer_delta=delta, ok=bool(ok)))
        print('glyph', target['row'], target['column'], 'delta_css', dx, dy, 'pointer', delta,
              'expected/intended/delivered/head', target['expected'], target['intended'], click['delivered'],
              click['head'], 'caret', click['caret'], 'ok', ok)
    summary = dict(requested=args.scale, sway=output['scale'], dpr=ready['dpr'], logical=[width, height], results=results)
    (root / 'geometry.json').write_text(json.dumps(summary, indent=2))
    if not all(r['ok'] for r in results):
        raise RuntimeError(f'Geometry mismatch; see {root}/geometry.json')
    # Drag backwards across the divider and release inside native chrome. A
    # subsequent click must place a fresh caret, not extend a stuck selection.
    time.sleep(.5)
    start_index = len(reports)
    mouse(2, 272, 1)
    for x in (860, 670, 400, 221, 100):
        mouse(1, x, 280, width, height)
        time.sleep(.06)
    mouse(2, 272, 0)
    wait(lambda: len(reports) > start_index)
    drag = reports[start_index]['click']
    if drag['buttons'] or drag['head'] >= drag['anchor']:
        raise RuntimeError(f'Lost or empty cross-sidebar release: {drag}')
    # The floating palette occupies the row just above the active endpoint.
    target = targets[0]
    mouse(1, round(4*(target['x']+220)), round(4*target['y']), 4*width, 4*height)
    time.sleep(.1)
    mouse(2, 272, 1)
    mouse(2, 272, 0)
    wait(lambda: len(reports) > start_index + 1)
    fresh = reports[start_index + 1]['click']
    if not fresh['inEditor'] or fresh['head'] != fresh['anchor'] or fresh['head'] != target['expected']:
        raise RuntimeError(f'Caret after sidebar release: {fresh}')
    print('reverse drag across sidebar and fresh caret passed')


try:
    start('sway.log', 'sway', '-c', root / 'config')
    wait(lambda: list(root.glob('sway-ipc*.sock')) and list(root.glob('wayland-?')))
    env['WAYLAND_DISPLAY'] = next(root.glob('wayland-?')).name
    ipc = next(root.glob('sway-ipc*.sock'))
    output, = json.loads(sp.check_output(['swaymsg', '-s', ipc, '-rt', 'get_outputs'], env=env))
    width, height = output['rect']['width'], output['rect']['height']
    print('requested', args.scale, 'sway', output['scale'], 'logical', width, height, flush=True)
    if args.geometry:
        env['SCRIBE_UI_URL'] += '&geometry=1'
    mouse = virtual_mouse(root / env['WAYLAND_DISPLAY'])
    if args.verify_frames:
        start('app.log', 'strace', '-f', '-e', 'sendmsg', '-s', '8', '-xx', '-o', root / 'frames.trace', binary)
    else:
        start('app.log', binary)
    wait(lambda: any(isinstance(r, dict) for r in reports))
    ready = next(r for r in reports if isinstance(r, dict))
    print({k: v for k, v in ready.items() if k != 'targets'}, flush=True)
    if not (ready.get('line') or '').startswith('Row 0000'):
        raise RuntimeError('Fixture not ready')
    time.sleep(.6)
    backend = next(line for line in (root / 'app.log').read_text().splitlines() if 'scribe: backend=' in line)
    print(backend, flush=True)
    if args.gpu and 'vkInstanced zeroCopy=true' not in backend:
        raise RuntimeError('GPU run fell back; see app.log')
    if (ready['height'] != height or ready['width'] != width - 220 or
            abs(ready['dpr'] - output['scale']) > .005):
        raise RuntimeError('Expected Sway logical size with 220px sidebar and effective DPR')
    if args.geometry:
        geometry(ready['targets'], width, height)
        raise SystemExit(0)
    # Stationary samples distinguish position error from coalescing during drag.
    errors, pointer_errors = [], []
    samples = [(423, 105), (884, 317), (955, 645), (610, 473)]
    if args.scale != 1:
        samples.extend([(541.25, 222.75), (688.5, 333.5), (812.75, 444.25)])
    samples.append((480, 160))
    for x, y in samples:
        start_index = len(reports)
        mouse(1, round(4*x), round(4*y), 4*width, 4*height)
        wait(lambda: any(e[0] == 'mousemove' for batch in reports[start_index:] for e in batch))
        latest = {e[0]: e for batch in reports[start_index:] for e in batch}
        for kind, dest in [('mousemove', errors), ('pointermove', pointer_errors)]:
            move = latest.get(kind)
            dest.append([move[2] - (x - 220), move[3] - y] if move else None)
    print('stationary_delta_css_px', errors, 'pointer_delta_css_px', pointer_errors, flush=True)
    (root / 'positions.json').write_text(json.dumps(dict(targets=samples, deltas=errors, pointer=pointer_errors)))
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
                mouse(1, x, y, width, height)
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
        header, *lines = (root / 'leanui-stats.log').read_text().splitlines()
        if header.split()[:4] != ['t_ms', 'poll_us', 'render_us', 'since_prev_us']:
            raise RuntimeError(f'Unexpected LeanUI stats: {header}')
        rows = [list(map(int, row.split()[:4])) for row in lines]
        # t_ms is truncated to milliseconds; successive differences can be off by ~1ms.
        if any(abs(b[0] - a[0] - b[3]/1000) > 1.001 for a, b in zip(rows, rows[1:])):
            raise RuntimeError('LeanUI interval units disagree with monotonic timestamps')
        active = [r for r in rows if begin <= r[0] <= end]
        if len(active) < 2:
            raise RuntimeError(f'Insufficient LeanUI frames during {phase}')
        print(phase, 'interval_ms', stats([r[3]/1000 for r in active[1:]]),
              'render_ms', stats([r[2]/1000 for r in active]), flush=True)
        if phase == 'selection':
            # Match unique positions only; dropped/coalesced events have no latency sample.
            targets = {(x-220, y): t for t, x, y in sent}
            moves = [e for e in events if e[0] == 'mousemove' and e[4] == 1]
            delays = [e[1] - targets[tuple(e[2:4])] for e in moves if tuple(e[2:4]) in targets]
            # Compare to the nearest injected sample on the known 2px diagonal;
            # fractional PointerEvent coordinates avoid integer MouseEvent truncation.
            samples = [e for e in events if e[0] == 'pointermove' and e[4] == 1]
            matches = [(e, round((e[2]-260)/2)) for e in samples]
            pointer_delays = [e[1]-sent[i][0] for e, i in matches if 0 <= i < len(sent)
                              and abs(e[2]+220-sent[i][1]) < 1 and abs(e[3]-sent[i][2]) < 1]
            print('pointer_send_to_DOM_ms', stats(pointer_delays), 'slow_frames_gt_16ms',
                  sum(r[2] > 16000 for r in active))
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
    if args.verify_frames:
        # LeanUI webview wire header (type, payload size) followed by SCM_RIGHTS.
        # Trace our child process tree only; never attach to an existing app.
        packets = [line for line in (root / 'frames.trace').read_text().splitlines()
                   if 'sendmsg(3,' in line and 'SCM_RIGHTS' in line and 'iov_len=8}' in line]

        def count_frames(kind, size):
            header = kind.to_bytes(4, 'little') + size.to_bytes(4, 'little')
            encoded = ''.join(f'\\x{byte:02x}' for byte in header)
            return sum(f'iov_base="{encoded}"' in line for line in packets)

        dma, copied = count_frames(106, 60), count_frames(101, 20)
        print('WPE frame sends: DMA-BUF', dma, 'copied', copied)
        if not (dma or copied) or (args.gpu and (not dma or copied)):
            raise RuntimeError('Unexpected WPE transport; inspect frames.trace')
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
