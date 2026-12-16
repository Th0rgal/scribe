"""Keep the packaged editor and shell together when another build owns locald."""

import http.client
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import threading
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

port = int(os.environ['SCRIBE_PORT'])
root = Path(os.environ['SCRIBE_UI_DIST'])
shell = sys.argv[1:]


def current_ui():
    conn = http.client.HTTPConnection('127.0.0.1', port, timeout=0.15)
    try:
        conn.request('GET', '/')
        response = conn.getresponse()
        index = (root / 'index.html').read_bytes()
        return response.status == 200 and response.read(len(index) + 1) == index
    except (OSError, http.client.HTTPException):
        # A busy or restarting daemon can still own the API. Serve our
        # editor locally instead of aborting startup or opening another DB.
        return False
    finally:
        conn.close()


class PackagedUI(SimpleHTTPRequestHandler):
    # Serve immutable assets locally, forwarding only API requests to the
    # existing daemon. Never open a second database, recorder or sync loop.
    def __init__(self, *args):
        super().__init__(*args, directory=str(root))

    def log_message(self, *args):
        pass

    def do_GET(self):
        if urlsplit(self.path).path.startswith('/api/'):
            self.api()
        else:
            super().do_GET()

    def do_POST(self):
        if self.path != '/api/copilot/selection':
            return self.api()
        # A legacy daemon cannot provide a guaranteed tool-free response.
        # Use the packaged, stateless completion here; never open a NoteStore.
        origin = f'http://127.0.0.1:{self.server.server_port}'
        if (self.headers.get('Origin') != origin or self.headers.get_content_type() != 'application/json'
                or 'Transfer-Encoding' in self.headers):
            return self.send_error(403)
        try:
            size = int(self.headers.get('Content-Length', 0))
            if not 0 < size <= 2**20:
                return self.send_error(413)
            data = json.loads(self.rfile.read(size))
            from scribe_daemon.copilot import run_copilot_selection
            result = run_copilot_selection(data.get('prompt'), data.get('selection'))
            status = 200
        except ValueError as exc:
            result, status = {'error': str(exc)}, 400
        except Exception:
            result, status = {'error': 'Could not get a text-only reply.'}, 502
        body = json.dumps(result).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def api(self):
        if not self.path.startswith('/api/') or 'Transfer-Encoding' in self.headers:
            self.send_error(400)
            return
        conn = http.client.HTTPConnection('127.0.0.1', port, timeout=300)
        try:
            headers = {k: self.headers[k] for k in ('Content-Length', 'Content-Type') if k in self.headers}
            conn.putrequest(self.command, self.path)
            for k, v in headers.items():
                conn.putheader(k, v)
            conn.endheaders()
            remaining = int(headers.get('Content-Length', 0))
            while remaining > 0:
                chunk = self.rfile.read(min(65536, remaining))
                if not chunk:
                    return
                conn.send(chunk)
                remaining -= len(chunk)
            response = conn.getresponse()
            self.send_response(response.status)
            for k, v in response.getheaders():
                if k.lower() in ('content-type', 'content-length', 'content-disposition'):
                    self.send_header(k, v)
            self.end_headers()
            shutil.copyfileobj(response, self.wfile)
        finally:
            conn.close()

    do_DELETE = api


if current_ui():
    os.execv(shell[0], shell)

sys.path.insert(0, str(Path(__file__).resolve().parent))
with ThreadingHTTPServer(('127.0.0.1', 0), PackagedUI) as server:
    os.environ['SCRIBE_UI_URL'] = f'http://127.0.0.1:{server.server_port}/'
    threading.Thread(target=server.serve_forever, daemon=True).start()
    sys.exit(subprocess.call(shell))
