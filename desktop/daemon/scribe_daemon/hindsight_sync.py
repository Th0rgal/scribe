"""Automatic two-way (push + pull) sync of Scribe notes with Thomas's Hindsight `thomas` bank under `scribe/`."""
from __future__ import annotations

import hashlib
import json
import os
import re
import sys
import threading
import urllib.parse
import urllib.request
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Optional


def resolve_hindsight_token() -> Optional[str]:
    for env_key in ("HINDSIGHT_API_KEY", "SPARK_MEMORY_API_TOKEN"):
        val = os.environ.get(env_key, "").strip()
        if val:
            return val
    for file_key in ("HINDSIGHT_API_KEY_FILE", "SPARK_MEMORY_API_TOKEN_FILE"):
        p = os.environ.get(file_key, "").strip()
        if p and Path(p).is_file():
            tok = Path(p).read_text(encoding="utf-8").strip()
            if tok:
                return tok
    for candidate in (
        Path.home() / ".config" / "scribe" / "hindsight_api_key",
        Path.home() / ".config" / "orb" / "hindsight_api_key",
    ):
        if candidate.is_file():
            tok = candidate.read_text(encoding="utf-8").strip()
            if tok:
                return tok
    return None


class HindsightNoteSyncer:
    """Two-way sync of local Markdown + voice notes with Hindsight `thomas` bank under `scribe/`."""

    def __init__(
        self,
        api_url: Optional[str] = None,
        bank_id: Optional[str] = None,
        folder_prefix: Optional[str] = None,
    ) -> None:
        self.api_url = (api_url or os.environ.get("HINDSIGHT_API_URL") or "https://memory.thomas.md").rstrip("/")
        self.bank_id = (bank_id or os.environ.get("HINDSIGHT_BANK_ID") or "thomas").strip()
        self.folder_prefix = (folder_prefix or os.environ.get("SCRIBE_HINDSIGHT_FOLDER") or "scribe").strip().strip("/")
        self.tree_revision = 0
        self._folder_snapshot = None
        self._move_snapshot = None
        self._sync_lock = threading.Lock()
        self.last_sync_status: dict[str, Any] = {}

    @staticmethod
    def content_hash(markdown: str) -> str:
        return hashlib.sha256(markdown.encode("utf-8")).hexdigest()

    @staticmethod
    def is_private(markdown: str) -> bool:
        lower = markdown.lower()
        return "#private" in lower or "#nosync" in lower or "sync: false" in lower

    def document_id_for(self, rel_path: str) -> str:
        clean = rel_path.replace("\\", "/").lstrip("/")
        return f"{self.folder_prefix}/{clean}"

    def rel_path_from_doc_id(self, doc_id: str) -> Optional[str]:
        prefix = f"{self.folder_prefix}/"
        if not doc_id.startswith(prefix):
            return None
        rel = doc_id[len(prefix):].lstrip("/")
        if not rel or ".." in Path(rel).parts:
            return None
        return rel if rel.endswith(".md") else f"{rel}.md"

    def _headers(self, token: str) -> dict[str, str]:
        return {
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
            "Authorization": f"Bearer {token}",
            "User-Agent": "Scribe/0.2.0",
        }

    @staticmethod
    def _parse_mcp_response(raw: str) -> dict[str, Any]:
        text = raw.strip()
        if text.startswith("{"):
            return json.loads(text)
        for line in text.splitlines():
            if line.startswith("data:"):
                payload = line[len("data:"):].strip()
                if payload.startswith("{"):
                    return json.loads(payload)
        return {"raw": text}

    def sync_note(self, rel_path: str, title: str, markdown: str, is_voice: bool = False, *, document_id: Optional[str] = None) -> dict[str, Any]:
        if not markdown.strip():
            return {"status": "skipped", "reason": "empty"}
        if self.is_private(markdown):
            return {"status": "skipped", "reason": "private"}

        token = resolve_hindsight_token()
        if not token:
            return {"status": "unconfigured", "reason": "missing HINDSIGHT_API_KEY"}

        return self._retain(token, document_id or self.document_id_for(rel_path), rel_path, title, markdown, is_voice)

    def push_saved(self, store: Any, rel: str, markdown: str) -> bool:
        with store.mutation_lock:
            try:
                current = store.read_note(rel)
            except FileNotFoundError:
                return False
            if current["markdown"] != markdown or current["synced"]:
                return False
            doc_id = store.document_for(rel) or self.document_id_for(rel)
            if store.retired(doc_id) or store.path_for(doc_id, rel) != rel:
                # The user reused an old filename. Never overwrite the moved document.
                doc_id = self.document_id_for(f"{uuid.uuid4().hex}.md")
        res = self.sync_note(rel, current["title"], markdown, current["is_voice"], document_id=doc_id)
        if res.get("status") != "synced":
            return False
        with store.mutation_lock:
            target = store.path_for(doc_id, rel)
            if store.removed(target) or store.retired(doc_id):
                return False
            store.mark_synced(target, res["content_hash"], doc_id, res["synced_at"])
        return True

    def publish_moves(self, store: Any) -> None:
        moves = store.moved_documents(self.folder_prefix)
        snapshot = json.dumps(moves, sort_keys=True, ensure_ascii=False)
        if snapshot == self._move_snapshot or (not moves and self._move_snapshot is None):
            return
        token = resolve_hindsight_token()
        if token and not self.is_private(snapshot):
            self._retain(token, f"{self.folder_prefix}-moves-v1", "", "Scribe paths", snapshot, False)
            self._move_snapshot = snapshot

    def publish_empty_folders(self, root: Path) -> None:
        # Nonempty note folders travel with document IDs. Never publish private note names.
        folders = []
        for directory, dirs, files in os.walk(root):
            dirs[:] = [d for d in dirs if not d.startswith(".") and not d.endswith(".tmp")
                       and not (Path(directory) / d).is_symlink()]
            if Path(directory) != root and not dirs and not any(
                f.lower().endswith(".md") and not f.startswith(".") for f in files
            ):
                folders.append(Path(directory).relative_to(root).as_posix())
        snapshot = json.dumps(sorted(folders), ensure_ascii=False)
        if snapshot == self._folder_snapshot or self.is_private(snapshot):
            return
        token = resolve_hindsight_token()
        if token:
            # Sibling ID keeps the index out of old clients' note lists.
            self._retain(token, f"{self.folder_prefix}-folders-v1", "", "Scribe folders", snapshot, False)
            self._folder_snapshot = snapshot

    def _retain(self, token: str, doc_id: str, rel_path: str, title: str, markdown: str, is_voice: bool) -> dict[str, Any]:
        now_iso = datetime.now(timezone.utc).isoformat()
        tags = ["source:scribe", f"folder:{self.folder_prefix}"]
        if is_voice:
            tags.append("type:voice_note")

        payload = {
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": {
                "name": "sync_retain",
                "arguments": {
                    "content": markdown,
                    "context": f"Scribe note ({doc_id}): {title}",
                    "timestamp": now_iso,
                    "tags": tags,
                    "document_id": doc_id,
                    "metadata": {
                        "title": title,
                        "doc_name": title,
                        "auteur": "thomas",
                        "type_de_source": "scribe_voice_note" if is_voice else "scribe_note",
                        "folder_path": f"{self.folder_prefix}/{Path(rel_path).parent.as_posix()}".rstrip("/."),
                        "scribe_rel_path": rel_path,
                        "content_hash": self.content_hash(markdown),
                    },
                },
            },
        }
        url = f"{self.api_url}/mcp/{self.bank_id}/"
        req = urllib.request.Request(
            url,
            data=json.dumps(payload).encode("utf-8"),
            headers=self._headers(token),
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=180) as resp:
            body = self._parse_mcp_response(resp.read().decode("utf-8"))
        if body.get("error") or (body.get("result") or {}).get("isError"):
            raise ValueError("Hindsight rejected sync")
        return {
            "status": "synced",
            "bank_id": self.bank_id,
            "document_id": doc_id,
            "content_hash": self.content_hash(markdown),
            "synced_at": now_iso,
            "remote": body,
        }

    @staticmethod
    def _quote_doc_path(doc_id: str) -> str:
        # Preserve literal '/' separators because spark-memory's /v1 proxy forbids %2F.
        return "/".join(urllib.parse.quote(seg, safe="") for seg in doc_id.split("/"))

    def list_remote_notes(self, page_size: int = 200) -> list[dict[str, Any]]:
        token = resolve_hindsight_token()
        if not token:
            return []
        prefix = f"{self.folder_prefix}/"
        q_param = urllib.parse.quote(prefix, safe="")
        out: list[dict[str, Any]] = []
        seen: set[str] = set()
        offset = 0
        while True:
            url = (
                f"{self.api_url}/v1/default/banks/{urllib.parse.quote(self.bank_id)}/documents"
                f"?q={q_param}&limit={page_size}&offset={offset}"
            )
            req = urllib.request.Request(url, headers=self._headers(token), method="GET")
            try:
                with urllib.request.urlopen(req, timeout=20) as resp:
                    data = json.loads(resp.read().decode("utf-8"))
            except Exception as exc:
                print(f"[scribe-sync] list_remote_notes failed at offset={offset}: {exc}", file=sys.stderr, flush=True)
                break
            items = data.get("items") or data.get("documents") or (data if isinstance(data, list) else [])
            if not items:
                break
            for item in items:
                doc_id = str(item.get("id") or item.get("document_id") or "")
                if not doc_id or doc_id in seen:
                    continue
                seen.add(doc_id)
                rel = self.rel_path_from_doc_id(doc_id)
                if rel:
                    out.append({"document_id": doc_id, "rel_path": rel, "raw": item})
            total = data.get("total") if isinstance(data, dict) else None
            offset += len(items)
            if len(items) < page_size or (isinstance(total, int) and offset >= total):
                break
        return out

    def fetch_remote_markdown(self, doc_id: str) -> Optional[str]:
        token = resolve_hindsight_token()
        if not token:
            return None
        encoded_doc = self._quote_doc_path(doc_id)
        url = f"{self.api_url}/v1/default/banks/{urllib.parse.quote(self.bank_id)}/documents/{encoded_doc}"
        req = urllib.request.Request(url, headers=self._headers(token), method="GET")
        try:
            with urllib.request.urlopen(req, timeout=20) as resp:
                data = json.loads(resp.read().decode("utf-8"))
        except Exception as exc:
            print(f"[scribe-sync] fetch_remote_markdown({doc_id}) failed: {exc}", file=sys.stderr, flush=True)
            return None
        return data.get("original_text") or data.get("content") or data.get("text")

    def pull_notes(self, store: Any) -> dict[str, Any]:
        """Pull newer or missing `scribe/*` notes from Hindsight `thomas` bank into local store."""
        if not resolve_hindsight_token():
            return {"pulled": 0, "bank": self.bank_id, "folder": self.folder_prefix, "status": "unconfigured"}
        pulled = 0
        now_iso = datetime.now(timezone.utc).isoformat()
        for item in self.list_remote_notes():
            doc_id = item["document_id"]
            rel = store.path_for(doc_id, item["rel_path"])
            if store.retired(doc_id) or store.document_for(rel) not in (None, doc_id):
                continue
            if store.removed(rel):
                continue
            remote_md = self.fetch_remote_markdown(doc_id)
            if not remote_md or not remote_md.strip():
                continue
            # A phone deletion marker must never overwrite local Markdown.
            if re.fullmatch(r"<!-- scribe-deleted-v1:[0-9a-f]{64} -->", remote_md.strip()):
                continue
            # A folder can be deleted while the network request is outstanding.
            with store.mutation_lock:
                if store.removed(rel) or store.retired(doc_id) or store.path_for(doc_id, rel) != rel:
                    continue
                remote_hash = self.content_hash(remote_md)
                try:
                    local = store.read_note(rel)
                    local_hash = self.content_hash(local["markdown"])
                    if local_hash == remote_hash:
                        if not local["synced"]:
                            store.mark_synced(rel, remote_hash, doc_id, now_iso)
                        continue
                    # If local has unsynced edits, keep local until pushed
                    if not local["synced"]:
                        continue
                except FileNotFoundError:
                    pass
                store.write_note(rel, remote_md)
                store.mark_synced(rel, remote_hash, doc_id, now_iso)
                self.tree_revision += 1
                pulled += 1
        return {"pulled": pulled, "bank": self.bank_id, "folder": self.folder_prefix, "status": "ok"}

    def sync_all(self, store: Any) -> dict[str, Any]:
        """Serialized two-way sync (pull missing/newer remote notes, then push unsynced local notes)."""
        if not resolve_hindsight_token():
            res = {
                "status": "unconfigured",
                "synced": 0,
                "pulled": 0,
                "bank": self.bank_id,
                "folder": self.folder_prefix,
            }
            self.last_sync_status = res
            return res
        with self._sync_lock:
            pull_res = self.pull_notes(store)
            pushed = 0
            errors = 0
            try:
                self.publish_moves(store)
                self.publish_empty_folders(store.notes_dir)
            except Exception as exc:
                errors += 1
                print(f"[scribe-sync] folders failed: {exc}", file=sys.stderr, flush=True)
            for meta in store.list_notes():
                if not meta["synced"]:
                    try:
                        note = store.read_note(meta["rel_path"])
                        if self.push_saved(store, note["rel_path"], note["markdown"]):
                            pushed += 1
                    except Exception as exc:
                        errors += 1
                        print(f"[scribe-sync] push({meta['rel_path']}) failed: {exc}", file=sys.stderr, flush=True)
            summary = {
                "status": "ok" if errors == 0 else "partial",
                "synced": pushed,
                "pulled": pull_res.get("pulled", 0),
                "errors": errors,
                "bank": self.bank_id,
                "folder": self.folder_prefix,
                "synced_at": datetime.now(timezone.utc).isoformat(),
            }
            self.last_sync_status = summary
            return summary
