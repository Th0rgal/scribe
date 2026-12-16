import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Daemon(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == '/' and self.server.index is None:
            self.server.release.wait(5)
            return
        body = self.server.index if self.path == '/' else b'api'
        self.send_response(200)
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class LauncherTest(unittest.TestCase):
    def launch(self, index):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        (root / 'index.html').write_bytes(b'editor')
        server = self.enterContext(ThreadingHTTPServer(('127.0.0.1', 0), Daemon))
        server.index = index
        server.release = threading.Event()
        threading.Thread(target=server.serve_forever, args=(0.02,), daemon=True).start()
        self.addCleanup(server.shutdown)
        self.addCleanup(server.release.set)
        env = dict(os.environ, SCRIBE_PORT=str(server.server_port), SCRIBE_UI_DIST=str(root))
        env.pop('SCRIBE_UI_URL', None)
        shell = """
import os
from urllib.request import urlopen
url = os.getenv('SCRIBE_UI_URL')
if url:
    print(urlopen(url).read(), urlopen(url + 'api/health').read())
else:
    print('direct')
"""
        return subprocess.check_output(
            [sys.executable, '-I', Path(__file__).with_name('launch-ui.py'),
             sys.executable, '-I', '-c', shell], env=env, timeout=2, text=True,
        ).strip()

    def test_matching(self):
        self.assertEqual(self.launch(b'editor'), 'direct')

    def test_different(self):
        self.assertEqual(self.launch(b'older'), "b'editor' b'api'")

    def test_stalled(self):
        self.assertEqual(self.launch(None), "b'editor' b'api'")


if __name__ == '__main__':
    unittest.main()
