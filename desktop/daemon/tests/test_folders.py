import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from scribe_daemon.hindsight_sync import HindsightNoteSyncer
from scribe_daemon.store import NoteStore


class FolderSyncTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.store = NoteStore(root / "Notes", root / "state.db")
        self.addCleanup(self.store.conn.close)
        self.sync = HindsightNoteSyncer(folder_prefix="scribe")
        token = patch("scribe_daemon.hindsight_sync.resolve_hindsight_token", return_value="test")
        token.start()
        self.addCleanup(token.stop)

    def test_empty_folders_are_separate_from_notes(self):
        root = self.store.notes_dir
        for path in ["Ideas/Drafts", ".cache", "old.tmp", "Docs"]:
            (root / path).mkdir(parents=True)
        self.store.write_note("Docs/private.md", "#private")
        with patch.object(self.sync, "_retain") as retain:
            self.sync.publish_empty_folders(root)
            self.sync.publish_empty_folders(root)
            retain.assert_called_once()
            args = retain.call_args.args
            self.assertIsNone(self.sync.rel_path_from_doc_id(args[1]))
            self.assertEqual(json.loads(args[4]), ["Ideas/Drafts"])
            (root / "Ideas/Drafts").rmdir()
            self.sync.publish_empty_folders(root)
            self.assertEqual(json.loads(retain.call_args.args[4]), ["Ideas"])

    def test_pull_preserves_paths_and_refreshes_only_on_change(self):
        paths = ["Docs/α β/id.md", "Ideas/id.md", "root.md"]
        listing = [dict(rel_path=p, document_id=self.sync.document_id_for(p)) for p in paths]
        with patch.object(self.sync, "list_remote_notes", return_value=listing), \
             patch.object(self.sync, "fetch_remote_markdown", return_value="# Note"):
            self.assertEqual(self.sync.pull_notes(self.store)["pulled"], 3)
            self.assertEqual(self.sync.pull_notes(self.store)["pulled"], 0)
            self.assertEqual(self.sync.tree_revision, 3)
            self.assertEqual(sorted(n["rel_path"] for n in self.store.list_notes()), paths)
