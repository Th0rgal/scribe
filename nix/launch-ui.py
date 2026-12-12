"""Keep the packaged editor and shell together when another build owns locald."""

import http.client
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
    conn = http.client.HTTPConnection('127.0.0.1', port, timeout=2)
    try:
        conn.request('GET', '/')
        response = conn.getresponse()
        index = (root / 'index.html').read_bytes()
        return response.status == 200 and response.read(len(index) + 1) == index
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

    do_POST = do_DELETE = api


if current_ui():
    os.execv(shell[0], shell)

with ThreadingHTTPServer(('127.0.0.1', 0), PackagedUI) as server:
    os.environ['SCRIBE_UI_URL'] = f'http://127.0.0.1:{server.server_port}/'
    threading.Thread(target=server.serve_forever, daemon=True).start()
    sys.exit(subprocess.call(shell))
