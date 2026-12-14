"""Hardened loopback HTTP server for Scribe Desktop."""
from __future__ import annotations

import json
import mimetypes
import os
import subprocess
import threading
import time
import urllib.request
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlparse

from .copilot import run_copilot_chat, run_copilot_selection, undo_last_copilot_edit
from .hindsight_sync import HindsightNoteSyncer, resolve_hindsight_token
from .recorder import DesktopRecorder
from .store import NoteStore


def make_handler(store: NoteStore, syncer: HindsightNoteSyncer, ui_dir: Path, recorder: DesktopRecorder):
    def _bg_sync(rel_path: str) -> None:
        # Never upload a snapshot captured before a delete, rename, or newer edit.
        syncer.sync_all(store, only=rel_path)

    # Editor autosaves arrive every few hundred ms while typing; push to
    # Hindsight only once the note has been quiet for a few seconds instead of
    # spawning one sync thread per keystroke burst.
    sync_debounce_s = 4.0
    pending_lock = threading.Lock()
    pending_timers: dict[str, threading.Timer] = {}

    def _schedule_sync(rel_path: str) -> None:
        def fire() -> None:
            with pending_lock:
                if pending_timers.get(rel_path) is timer:
                    del pending_timers[rel_path]
            _bg_sync(rel_path)

        timer = threading.Timer(sync_debounce_s, fire)
        timer.daemon = True
        with pending_lock:
            prev = pending_timers.get(rel_path)
            if prev is not None:
                prev.cancel()
            pending_timers[rel_path] = timer
        timer.start()

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args) -> None:  # noqa: A002
            return

        def _send_json(self, data: dict | list, status: int = 200) -> None:
            raw = json.dumps(data).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def _read_json(self) -> dict:
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length) if length > 0 else b"{}"
            return json.loads(raw.decode("utf-8"))

        def do_GET(self) -> None:
            parsed = urlparse(self.path)
            path = parsed.path
            qs = parse_qs(parsed.query)

            if path == "/api/health":
                self._send_json({
                    "ok": True,
                    "bank": syncer.bank_id,
                    "folder": syncer.folder_prefix,
                    "hindsight_configured": bool(resolve_hindsight_token()),
                    "last_sync": syncer.last_sync_status,
                })
                return
            if path == "/api/notes":
                q = (qs.get("q") or [""])[0]
                self._send_json({"notes": store.list_notes(q)})
                return
            if path == "/api/tree":
                q = (qs.get("q") or [""])[0]
                self._send_json(store.list_tree(q))
                return
            if path == "/api/note":
                rel = (qs.get("path") or [""])[0]
                try:
                    self._send_json(store.read_note(rel))
                except FileNotFoundError:
                    self._send_json({"error": "not found"}, 404)
                return
            if path == "/api/voiceprints":
                self._send_json({"voiceprints": store.list_voiceprints()})
                return
            if path == "/api/record/status":
                self._send_json(recorder.status())
                return
            if path == "/api/phone/live":
                try:
                    with urllib.request.urlopen("http://127.0.0.1:47922/api/live", timeout=1.2) as r:
                        data = json.loads(r.read().decode("utf-8"))
                    data["connected"] = True
                    self._send_json(data)
                except Exception:
                    # Try auto-forwarding over USB via adb if a phone is plugged in
                    try:
                        subprocess.run(
                            ["adb", "forward", "tcp:47922", "tcp:47922"],
                            stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL,
                            timeout=1.5,
                            check=False,
                        )
                        with urllib.request.urlopen("http://127.0.0.1:47922/api/live", timeout=1.2) as r:
                            data = json.loads(r.read().decode("utf-8"))
                        data["connected"] = True
                        self._send_json(data)
                    except Exception:
                        self._send_json({"connected": False})
                return
            if path.startswith("/api/audio/") or path.startswith("/api/file/"):
                prefix = "/api/audio/" if path.startswith("/api/audio/") else "/api/file/"
                rel = unquote(path[len(prefix):])
                try:
                    target = store.safe_any_path(rel)
                except ValueError:
                    self.send_error(HTTPStatus.NOT_FOUND)
                    return
                if not target.is_file():
                    self.send_error(HTTPStatus.NOT_FOUND)
                    return
                mime, _ = mimetypes.guess_type(str(target))
                if target.suffix.lower() == ".pdf":
                    mime = "application/pdf"
                elif target.suffix.lower() == ".svg":
                    mime = "image/svg+xml"
                elif target.suffix.lower() == ".webp":
                    mime = "image/webp"
                data = target.read_bytes()
                self.send_response(200)
                self.send_header("Content-Type", mime or "application/octet-stream")
                self.send_header("Content-Disposition", "inline")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return

            # Static UI bundle
            rel_ui = "index.html" if path in ("", "/") else path.lstrip("/")
            asset = (ui_dir / rel_ui).resolve()
            if not str(asset).startswith(str(ui_dir.resolve())) or not asset.is_file():
                if path.startswith("/assets/") or path.startswith("/api/"):
                    self.send_error(HTTPStatus.NOT_FOUND)
                    return
                asset = ui_dir / "index.html"
            if not asset.is_file():
                self.send_error(HTTPStatus.NOT_FOUND)
                return
            mime, _ = mimetypes.guess_type(str(asset))
            data = asset.read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", mime or "application/octet-stream")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_POST(self) -> None:
            parsed = urlparse(self.path)
            qs = parse_qs(parsed.query)

            if parsed.path == "/api/import":
                try:
                    length = int(self.headers.get("Content-Length", "0"))
                    raw = self.rfile.read(length) if length > 0 else b""
                    name = (qs.get("name") or ["imported_file"])[0]
                    folder = (qs.get("folder") or [""])[0]
                    item = store.import_file(name, raw, folder=folder)
                    self._send_json(item, 201)
                except Exception as exc:
                    self._send_json({"error": str(exc)}, 400)
                return

            body = self._read_json()

            if parsed.path == "/api/notes":
                note = store.create_note(
                    title=body.get("title") or "Untitled Note",
                    folder=str(body.get("folder") or ""),
                )
                threading.Thread(
                    target=_bg_sync,
                    args=(note["rel_path"],),
                    daemon=True,
                ).start()
                self._send_json(note, 201)
                return

            if parsed.path == "/api/folder":
                try:
                    folder = store.create_folder(str(body.get("rel_path") or ""))
                    self._send_json(folder, 201)
                except Exception as exc:
                    self._send_json({"error": str(exc)}, 400)
                return

            if parsed.path == "/api/rename":
                try:
                    res = store.rename_path(str(body.get("old_path") or ""), str(body.get("new_path") or ""))
                    self._send_json(res)
                except Exception as exc:
                    self._send_json({"error": str(exc)}, 400)
                return

            if parsed.path == "/api/note":
                rel = body.get("rel_path", "")
                md = body.get("markdown", "")
                try:
                    with store.lock:
                        if 'expected_markdown' in body and store.read_note(rel)['markdown'] != body['expected_markdown']:
                            self._send_json({'error': 'Note changed on disk'}, 409)
                            return
                        note = store.write_note(rel, md)
                except FileNotFoundError:
                    self._send_json({'error': 'Note was deleted or moved'}, 409)
                    return
                _schedule_sync(note["rel_path"])
                self._send_json(note)
                return

            if parsed.path == "/api/voiceprints":
                try:
                    vp = store.create_voiceprint(
                        name=str(body.get("name") or ""),
                        embedding=body.get("embedding"),
                        sample_count=int(body.get("sample_count") or 1),
                        source=str(body.get("source") or "desktop"),
                        notes=str(body.get("notes") or ""),
                    )
                    self._send_json(vp, 201)
                except ValueError as exc:
                    self._send_json({"error": str(exc)}, 400)
                return

            if parsed.path == "/api/voiceprints/merge":
                try:
                    merged = store.merge_voiceprints(
                        ids=list(body.get("ids") or []),
                        target_name=str(body.get("target_name") or ""),
                        relabel_notes=bool(body.get("relabel_notes", True)),
                    )
                    self._send_json(merged)
                except ValueError as exc:
                    self._send_json({"error": str(exc)}, 400)
                return

            if parsed.path == "/api/voiceprints/apply":
                from_label = str(body.get("from_label") or "")
                to_label = str(body.get("to_label") or "")
                rel_path = body.get("rel_path")
                count = store.relabel_speaker_in_notes(from_label, to_label, rel_path=rel_path)
                self._send_json({"updated": count, "from_label": from_label, "to_label": to_label})
                return

            if parsed.path == "/api/voiceprints/sync-spark":
                spark_url = (os.environ.get("SPARK_VOICE_URL") or "").rstrip("/")
                if not spark_url:
                    self._send_json({"synced": False, "reason": "SPARK_VOICE_URL not set"})
                    return
                try:
                    vps = store.list_voiceprints(include_embeddings=True)
                    req = urllib.request.Request(
                        f"{spark_url}/v1/voiceprints",
                        data=json.dumps({"voiceprints": vps}).encode("utf-8"),
                        headers={"Content-Type": "application/json"},
                        method="POST",
                    )
                    with urllib.request.urlopen(req, timeout=10) as resp:
                        res = json.loads(resp.read().decode("utf-8"))
                    self._send_json({"synced": True, "remote": res})
                except Exception as exc:
                    self._send_json({"synced": False, "error": str(exc)}, 502)
                return

            # A separate endpoint ensures older daemons reject this request instead
            # of ignoring a new flag on the tool-enabled chat endpoint.
            if parsed.path == "/api/copilot/selection":
                try:
                    self._send_json(run_copilot_selection(body.get("prompt"), body.get("selection")))
                except ValueError as exc:
                    self._send_json({"error": str(exc)}, 400)
                except Exception:
                    self._send_json({"error": "Could not get a text-only reply."}, 502)
                return

            if parsed.path == "/api/copilot/chat":
                try:
                    res = run_copilot_chat(
                        store=store,
                        syncer=syncer,
                        messages=list(body.get("messages") or []),
                        current_path=body.get("current_path"),
                    )
                    self._send_json(res)
                except Exception as exc:
                    self._send_json({"reply": f"Copilot error: {exc}", "tool_calls": []}, 500)
                return

            if parsed.path == "/api/copilot/undo":
                self._send_json(undo_last_copilot_edit(store, body.get("token")))
                return

            if parsed.path == "/api/phone/control":
                action = str(body.get("action") or "").strip().lower()
                def _send_ctrl() -> dict:
                    with urllib.request.urlopen(
                        f"http://127.0.0.1:47922/api/control?action={action}", timeout=2.0
                    ) as r:
                        return json.loads(r.read().decode("utf-8"))
                try:
                    self._send_json(_send_ctrl())
                except Exception:
                    # Auto-wake Scribe on USB-connected phone and retry
                    try:
                        subprocess.run(["adb", "forward", "tcp:47922", "tcp:47922"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=1.5, check=False)
                        subprocess.run(["adb", "shell", "am", "start", "-n", "md.th0rgal.orbvoice/.MainActivity"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=2.5, check=False)
                        time.sleep(1.2)
                        self._send_json(_send_ctrl())
                    except Exception as exc:
                        self._send_json({"ok": False, "error": str(exc)}, 502)
                return

            if parsed.path == "/api/record/start":
                try:
                    st = recorder.start(
                        mic=bool(body.get("mic", True)),
                        system_audio=bool(body.get("system_audio", True)),
                    )
                    self._send_json(st)
                except Exception as exc:
                    self._send_json({"error": str(exc)}, 400)
                return

            if parsed.path == "/api/record/stop":
                try:
                    folder = str(body.get("folder") or "").replace("\\", "/").strip("/")
                    slug, wav_path, duration, segments = recorder.stop()
                    title = f"Recording · {slug.replace('_', ' ')}"
                    lines = [
                        "---",
                        f"title: \"{title}\"",
                        f"recorded_at: {slug}",
                        f"duration_secs: {round(duration, 1)}",
                        "---",
                        "",
                        f"# {title}",
                        "",
                    ]
                    if segments:
                        for seg in segments:
                            lines.append(f"**{seg['speaker']}**: {seg['text']}")
                            lines.append("")
                    else:
                        lines.append("_Audio recorded. Configure `ELEVENLABS_API_KEY` for automatic transcription & diarization._")
                    md = "\n".join(lines).strip() + "\n"
                    rel = f"{folder}/{slug}.md" if folder else f"{slug}.md"
                    if folder and wav_path.is_file():
                        dest_wav = store.safe_any_path(f"{folder}/{wav_path.name}")
                        dest_wav.parent.mkdir(parents=True, exist_ok=True)
                        wav_path.replace(dest_wav)
                    note = store.write_note(rel, md)
                    threading.Thread(
                        target=_bg_sync,
                        args=(note["rel_path"],),
                        daemon=True,
                    ).start()
                    self._send_json(note)
                except Exception as exc:
                    self._send_json({"error": str(exc)}, 400)
                return

            if parsed.path == "/api/sync":
                self._send_json(syncer.sync_all(store))
                return

            self.send_error(HTTPStatus.NOT_FOUND)

        def do_PATCH(self) -> None:
            parsed = urlparse(self.path)
            body = self._read_json()
            if parsed.path == "/api/voiceprints":
                vp_id = str(body.get("id") or "")
                try:
                    updated = store.update_voiceprint(
                        vp_id=vp_id,
                        name=body.get("name"),
                        notes=body.get("notes"),
                        relabel_notes=bool(body.get("relabel_notes", True)),
                    )
                    self._send_json(updated)
                except FileNotFoundError:
                    self._send_json({"error": "not found"}, 404)
                return
            self.send_error(HTTPStatus.NOT_FOUND)

        def do_DELETE(self) -> None:
            parsed = urlparse(self.path)
            qs = parse_qs(parsed.query)
            if parsed.path == "/api/note":
                rel = (qs.get("path") or [""])[0]
                store.delete_note(rel)
                _schedule_sync(rel)
                self._send_json({"deleted": rel})
                return
            if parsed.path == "/api/path":
                rel = (qs.get("path") or [""])[0]
                try:
                    store.delete_path(rel)
                    if rel.endswith('.md'):
                        _schedule_sync(rel)
                    self._send_json({"deleted": rel})
                except Exception as exc:
                    self._send_json({"error": str(exc)}, 400)
                return
            if parsed.path == "/api/voiceprints":
                vp_id = (qs.get("id") or [""])[0]
                store.delete_voiceprint(vp_id)
                self._send_json({"deleted": vp_id})
                return
            self.send_error(HTTPStatus.NOT_FOUND)

    return Handler


def run_server(port: int = 47921) -> None:
    notes_dir = Path(os.environ.get("SCRIBE_DEFAULT_NOTES_DIR") or Path.home() / "Notes")
    state_db = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "scribe/scribe.db"
    ui_dir = Path(os.environ.get("SCRIBE_UI_DIST") or Path(__file__).resolve().parents[2] / "ui/dist")
    store = NoteStore(notes_dir, state_db)
    syncer = HindsightNoteSyncer()
    recorder = DesktopRecorder(notes_dir)

    sync_interval = int(os.environ.get("SCRIBE_SYNC_INTERVAL_SECS") or "60")
    if sync_interval > 0:
        def _bg_sync_loop() -> None:
            time.sleep(2.0)
            while True:
                try:
                    syncer.sync_all(store)
                except Exception:
                    pass
                time.sleep(sync_interval)

        threading.Thread(target=_bg_sync_loop, daemon=True, name="scribe-hindsight-sync").start()

    httpd = ThreadingHTTPServer(("127.0.0.1", port), make_handler(store, syncer, ui_dir, recorder))
    httpd.serve_forever()
