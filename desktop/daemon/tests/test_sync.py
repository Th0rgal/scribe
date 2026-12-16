"""Run from desktop/daemon: python -m unittest discover -s tests"""
import io
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

from scribe_daemon.hindsight_sync import HindsightNoteSyncer
from scribe_daemon.store import NoteStore


class Replica(HindsightNoteSyncer):
    def __init__(self):
        super().__init__(api_url='https://invalid.invalid', folder_prefix='scribe')
        self.docs = {}

    def list_remote_notes(self):
        return [dict(rel_path=k, document_id=self.document_id_for(k)) for k in self.docs]

    def fetch_remote_markdown(self, doc):
        return self.docs[self.rel_path_from_doc_id(doc)]

    def sync_note(self, rel, title, markdown, is_voice=False):
        self.docs[rel] = markdown
        return dict(status='synced', content_hash=self.content_hash(markdown), synced_at='now')


class SyncTests(unittest.TestCase):
    path = 'phone/a.md'

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        token = patch('scribe_daemon.hindsight_sync.resolve_hindsight_token', return_value='fixture')
        token.start()
        self.addCleanup(token.stop)
        self.sync = Replica()
        self.a, self.b = self.store('a'), self.store('b')
        self.a.write_note(self.path, '# To do:\n\nExample')
        self.assertEqual(self.sync.sync_all(self.a)['synced'], 1)
        self.assertEqual(self.sync.sync_all(self.b)['pulled'], 1)

    def store(self, name):
        root = self.root / name
        store = NoteStore(root / 'notes', root / 'state.db')
        self.addCleanup(store.conn.close)
        return store

    def test_offline_folder_delete_restart_and_stale_timer(self):
        original = self.sync.docs[self.path]
        self.a.delete_path('phone')
        a = self.store('a')
        with self.assertRaises(FileNotFoundError):
            a.write_note(self.path, 'stale autosave')
        self.assertEqual(self.sync.sync_all(a, only=self.path)['synced'], 1)
        self.assertEqual(self.sync.docs[self.path], f'<!-- scribe-deleted-v1:{self.sync.content_hash(original)} -->')
        self.assertEqual(self.sync.sync_all(self.b)['removed'], 1)
        self.assertEqual(next(self.b.recovery.rglob('a.md')).read_text(), original)
        self.sync.docs[self.path] = original
        for store in (a, self.b):
            self.sync.sync_all(store)
            self.assertFalse(store.list_notes())

    def test_two_way_and_conflict(self):
        self.b.write_note(self.path, 'b')
        self.sync.sync_all(self.b)
        self.sync.sync_all(self.a)
        self.assertEqual(self.a.read_note(self.path)['markdown'], 'b')
        self.a.write_note(self.path, 'offline')
        self.b.write_note(self.path, 'remote')
        self.sync.sync_all(self.b)
        self.assertEqual(self.sync.sync_all(self.a)['conflicts'], 1)
        self.assertEqual(self.sync.docs[self.path], 'remote')
        self.assertEqual(self.a.read_note(self.path)['markdown'], 'offline')
        self.a.delete_note(self.path)
        self.assertEqual(self.sync.sync_all(self.a)['conflicts'], 1)
        self.assertEqual(self.sync.docs[self.path], 'remote')

    def test_dirty_note_survives_remote_deletion(self):
        self.b.write_note(self.path, 'pending')
        self.a.delete_note(self.path)
        self.sync.sync_all(self.a)
        self.assertEqual(self.sync.sync_all(self.b)['conflicts'], 1)
        self.assertEqual(self.b.read_note(self.path)['markdown'], 'pending')
        fresh = self.store('c')
        self.sync.sync_all(fresh)
        self.assertFalse(fresh.list_notes())

    def test_failed_inventory_and_delete_retry(self):
        self.a.delete_note(self.path)
        for method in ('list_remote_notes', 'fetch_remote_markdown', 'sync_note'):
            with patch.object(self.sync, method, side_effect=OSError):
                self.assertEqual(self.sync.sync_all(self.a)['status'], 'partial')
                self.assertFalse(self.a.list_notes())
        self.assertEqual(self.sync.sync_all(self.a)['synced'], 1)

    def test_delete_while_pushing(self):
        self.a.write_note(self.path, 'updated')
        send = self.sync.sync_note
        def delayed(*args):
            self.a.delete_note(self.path)
            return send(*args)
        with patch.object(self.sync, 'sync_note', delayed):
            self.sync.sync_all(self.a)
        self.assertEqual(self.sync.sync_all(self.a)['synced'], 1)
        self.assertFalse(self.a.list_notes())

    def test_rename_and_private_note(self):
        self.a.rename_path('phone', 'moved')
        self.a.write_note('private.md', '#private')
        self.sync.sync_all(self.a)
        self.sync.sync_all(self.b)
        self.assertEqual([n['rel_path'] for n in self.b.list_notes()], ['moved/a.md'])
        self.assertNotIn('private.md', self.sync.docs)

    def test_concurrent_store(self):
        def edit(i):
            self.a.write_note(f'{i}.md', str(i))
            self.a.list_notes()
        with ThreadPoolExecutor(8) as pool:
            list(pool.map(edit, range(60)))
        self.assertEqual(len(self.a.list_notes()), 61)

    def test_http_delete_and_late_editor_save(self):
        import json
        import threading
        from http.client import HTTPConnection
        from http.server import ThreadingHTTPServer
        from scribe_daemon.server import make_handler

        handler = make_handler(self.a, self.sync, self.root, None)
        with ThreadingHTTPServer(('127.0.0.1', 0), handler) as server, patch('threading.Timer'):
            worker = threading.Thread(target=server.serve_forever, daemon=True)
            worker.start()
            client = HTTPConnection(*server.server_address, timeout=3)
            try:
                body = json.dumps(dict(rel_path=self.path, markdown='stale editor', expected_markdown='outdated'))
                client.request('POST', '/api/note', body)
                self.assertEqual(client.getresponse().status, 409)
                self.assertTrue(self.a.read_note(self.path)['synced'])
                client.request('DELETE', '/api/path?path=phone%2Fa.md')
                self.assertEqual(client.getresponse().status, 200)
                body = json.dumps(dict(rel_path=self.path, markdown='stale editor'))
                client.request('POST', '/api/note', body)
                self.assertEqual(client.getresponse().status, 409)
                client.request('POST', '/api/sync', '{}')
                self.assertEqual(json.loads(client.getresponse().read())['synced'], 1)
            finally:
                client.close()
                server.shutdown()
                worker.join()
        self.assertFalse(self.store('a').list_notes())

    def test_inventory_hash_avoids_unnecessary_downloads(self):
        item = self.sync.list_remote_notes()[0]
        item['raw'] = {'content_hash': self.a.base_hash(self.path)}
        with patch.object(self.sync, 'fetch_remote_markdown', side_effect=AssertionError):
            self.assertEqual(self.sync._reconcile(self.a, self.path, item), 'unchanged')

    def test_mcp_errors_are_not_success(self):
        for response in [b'{"error":{}}', b'data: {"result":{"isError":true}}', b'not JSON',
                         b'{"result":{"content":[{"text":"{\\"success\\":false}"}]}}']:
            with patch('urllib.request.urlopen', return_value=io.BytesIO(response)):
                with self.assertRaises(RuntimeError):
                    HindsightNoteSyncer().sync_note('a.md', 'a', 'test')
