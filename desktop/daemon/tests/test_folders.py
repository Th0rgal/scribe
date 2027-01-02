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

    def test_removed_tree_survives_restart_and_allows_reuse(self):
        old = "A_%/nested/old.md"
        sibling = "Abc/keep.md"
        for path in (old, sibling):
            self.store.write_note(path, "# Note")
            self.store.mark_synced(path, self.sync.content_hash("# Note"), path, "")
        self.store.delete_path("A_%")
        root = self.store.notes_dir
        reopened = NoteStore(root, root.parent / "state.db")
        self.addCleanup(reopened.conn.close)
        self.assertTrue(reopened.read_note(sibling)["synced"])
        self.assertTrue(reopened.removed("A_%/unseen.md"))
        reopened.create_folder("A_%")
        self.assertTrue(reopened.removed(old))
        self.assertFalse(reopened.removed("A_%/new.md"))
        reopened.write_note(old, "# Replacement")
        self.assertFalse(reopened.removed(old))
        self.assertFalse(reopened.read_note(old)["synced"])

    def test_delete_while_fetching(self):
        self.store.create_folder("Ideas")
        item = dict(rel_path="Ideas/new.md", document_id="scribe/Ideas/new.md")

        def fetch(_):
            self.store.delete_path("Ideas")
            return "# Late"

        with patch.object(self.sync, "list_remote_notes", return_value=[item]), \
             patch.object(self.sync, "fetch_remote_markdown", side_effect=fetch) as remote:
            for _ in range(2):
                self.assertEqual(self.sync.pull_notes(self.store)["pulled"], 0)
            remote.assert_called_once()
            self.assertFalse((self.store.notes_dir / "Ideas").exists())

    def test_move_and_external_delete(self):
        self.store.write_note("Notes/t.md", "# Todo")
        self.store.rename_path("Notes/t.md", "Todo.md")
        self.assertTrue(self.store.removed("Notes/t.md"))
        self.store.mark_synced("Todo.md", "hash", "scribe/Todo.md", "")
        (self.store.notes_dir / "Todo.md").unlink()
        self.assertTrue(self.store.removed("Todo.md"))
        with self.assertRaises(ValueError):
            self.store.delete_path(".")

    def test_daily_todo_history(self):
        import os
        import time

        self.store.write_note("Todo.md", "# Todo\n\n- [x] Done\n- [ ] Next")
        stamp = time.mktime((2025, 5, 17, 12, 0, 0, 0, 0, -1))
        os.utime(self.store.notes_dir / "Todo.md", (stamp, stamp))
        self.store.write_note("Todo.md", "# Todo\n\n- [ ] Next")
        self.store.write_note("Todo.md", "# Todo\n\n- [x] Next")
        self.assertEqual(self.store.history_revision, 1)
        self.assertEqual(self.store.read_note("Docs/Todo History/2025-05-17.md")["markdown"],
                         "# Todo · 2025-05-17\n\n- [x] Done\n- [ ] Next")

    def test_move_keeps_remote_identity_and_deletion_retires_it(self):
        old = "Notes/a.md"
        doc = self.sync.document_id_for(old)
        self.store.write_note(old, "# A")
        self.store.mark_synced(old, self.sync.content_hash("# A"), doc, "")
        self.store.rename_path("Notes", "Ideas")
        self.assertEqual(self.store.moved_documents("scribe"), {doc: "Ideas/a.md"})
        self.assertFalse(self.sync.push_saved(self.store, old, "# A"))
        listing = [dict(rel_path=old, document_id=doc)]
        with patch.object(self.sync, "list_remote_notes", return_value=listing), \
             patch.object(self.sync, "fetch_remote_markdown", return_value="# B"):
            self.assertEqual(self.sync.pull_notes(self.store)["pulled"], 1)
            self.assertEqual(self.store.read_note("Ideas/a.md")["markdown"], "# B")
            self.store.delete_path("Ideas")
            self.store.create_folder("Notes")
            self.assertEqual(self.sync.pull_notes(self.store)["pulled"], 0)

    def test_moved_todo_push(self):
        doc = "scribe/Notes/a.md"
        self.store.write_note("Todo.md", "# Todo")
        self.store.mark_synced("Todo.md", self.sync.content_hash("# Todo"), doc, "")
        self.store.write_note("Todo.md", "# Todo revised")
        with patch.object(self.sync, "_retain", return_value={"status": "synced",
                "content_hash": self.sync.content_hash("# Todo revised"), "synced_at": ""}) as retain:
            self.assertTrue(self.sync.push_saved(self.store, "Todo.md", "# Todo revised"))
            self.assertEqual(retain.call_args.args[1], doc)
            self.assertTrue(self.store.read_note("Todo.md")["synced"])
