"""Automatic two-way (push + pull) sync of Scribe notes with Thomas's Hindsight `thomas` bank under `scribe/`."""
from __future__ import annotations

import hashlib
import json
import os
import re
import threading
import urllib.parse
import urllib.request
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

    def sync_note(self, rel_path: str, title: str, markdown: str, is_voice: bool = False) -> dict[str, Any]:
        if not markdown.strip():
            return {"status": "skipped", "reason": "empty"}
        if self.is_private(markdown):
            return {"status": "skipped", "reason": "private"}

        token = resolve_hindsight_token()
        if not token:
            return {"status": "unconfigured", "reason": "missing HINDSIGHT_API_KEY"}

        doc_id = self.document_id_for(rel_path)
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
        result = body.get('result')
        if body.get('error') or not isinstance(result, dict) or result.get('isError'):
            raise RuntimeError('Hindsight rejected sync_retain')
        for part in result.get('content', []):
            text = part.get('text', '').strip()
            if text.startswith('{'):
                value = json.loads(text)
                if value.get('error') or value.get('success') is False or value.get('status') == 'error':
                    raise RuntimeError('Hindsight failed to retain note')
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
            with urllib.request.urlopen(req, timeout=20) as resp:
                data = json.loads(resp.read().decode('utf-8'))
            items = data if isinstance(data, list) else data.get('items', data.get('documents'))
            if not isinstance(items, list):
                raise ValueError('Invalid remote inventory')
            if items and all((i.get('id') or i.get('document_id')) in seen for i in items):
                raise ValueError('Repeated inventory page')
            if not items:
                if isinstance(data, dict) and offset < (data.get('total') or 0):
                    raise ValueError('Incomplete remote inventory')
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
            if isinstance(total, int) and offset >= total:
                break
        return out

    def fetch_remote_markdown(self, doc_id: str) -> Optional[str]:
        token = resolve_hindsight_token()
        if not token:
            return None
        encoded_doc = self._quote_doc_path(doc_id)
        url = f"{self.api_url}/v1/default/banks/{urllib.parse.quote(self.bank_id)}/documents/{encoded_doc}"
        req = urllib.request.Request(url, headers=self._headers(token), method="GET")
        with urllib.request.urlopen(req, timeout=20) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        return data.get("original_text") or data.get("content") or data.get("text")

    def _reconcile(self, store: Any, rel: str, item: Optional[dict]) -> str:
        doc = self.document_id_for(rel)
        remote = None
        if item:
            if item["document_id"] != doc:
                return "conflicts"
            # The inventory carries SHA-256 of original_text. Only skip GET
            # when both replicas still match the acknowledged revision.
            indexed = item.get('raw', {}).get('content_hash')
            if indexed and store.base_hash(rel) == indexed:
                try:
                    if store.read_note(rel)['synced']:
                        return 'unchanged'
                except FileNotFoundError:
                    pass
            remote = self.fetch_remote_markdown(doc)
            if not remote or not remote.strip():
                return "errors"
        digest = self.content_hash(remote) if remote else None
        marker = re.fullmatch(r"<!-- scribe-deleted-v1:([a-f0-9]{64}) -->", (remote or "").strip())
        # Never hold the store lock over HTTP. Re-read after the fetch, then
        # compare both sides with their common ancestor before choosing a writer.
        with store.lock:
            try:
                local = store.read_note(rel)
            except FileNotFoundError:
                local = None
            deleted = store.deleted_hash(rel)
            base = store.base_hash(rel)
            if deleted is not None:
                if local:
                    return "conflicts"
                if marker or not remote:
                    return "unchanged"
                if digest != deleted:
                    return "conflicts"
                md = f"<!-- scribe-deleted-v1:{deleted} -->"
                title, voice = "Deleted note", False
            elif marker:
                if not local:
                    store.record_removed({rel: marker[1]})
                    return "unchanged"
                if not local["synced"] or marker[1] != base:
                    return "conflicts"
                store.delete_note(rel)
                return "removed"
            elif remote and (not local or local["synced"] or local["markdown"] == remote):
                changed = not local or local["markdown"] != remote
                if changed:
                    store.write_note(rel, remote)
                if changed or base != digest:
                    store.mark_synced(rel, digest, doc, datetime.now(timezone.utc).isoformat())
                return "pulled" if changed else "unchanged"
            elif not local or local["synced"]:
                return "unchanged"
            else:
                md, title, voice = local["markdown"], local["title"], local["is_voice"]
                if self.is_private(md) or not md.strip():
                    return "unchanged"
                if digest != base or md.strip().startswith("<!-- scribe-deleted-v1:"):
                    return "conflicts"

        result = self.sync_note(rel, title, md, voice)
        if result.get("status") != "synced":
            return "errors"
        if deleted is None:
            store.acknowledge(rel, result["content_hash"], doc, result["synced_at"])
        return "synced"

    def sync_all(self, store: Any, only: Optional[str] = None) -> dict[str, Any]:
        with self._sync_lock:
            summary = dict(status="ok", bank=self.bank_id, folder=self.folder_prefix,
                           synced=0, pulled=0, removed=0, conflicts=0, errors=0)
            if not resolve_hindsight_token():
                summary["status"] = "unconfigured"
            else:
                try:
                    remote = {item["rel_path"]: item for item in self.list_remote_notes()}
                    paths = {only} if only else set(remote).union(n["rel_path"] for n in store.list_notes())
                    for rel in sorted(paths):
                        try:
                            outcome = self._reconcile(store, rel, remote.get(rel))
                            if outcome != "unchanged":
                                summary[outcome] += 1
                        except Exception:
                            summary["errors"] += 1
                except Exception:
                    # No uploads if the inventory is incomplete or unavailable.
                    summary["errors"] += 1
                if summary["errors"] or summary["conflicts"]:
                    summary["status"] = "partial"
            summary["synced_at"] = datetime.now(timezone.utc).isoformat()
            self.last_sync_status = summary
            return summary
