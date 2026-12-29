#!/usr/bin/env python3
"""Local STS2 recording browser and native Lean differential server."""

from __future__ import annotations

import argparse
import hashlib
import json
import threading
import urllib.parse
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

if __package__:
    from . import differential, display, recording, replay_worker
else:
    import differential
    import display
    import recording
    import replay_worker

VIEWER_DIR = Path(__file__).resolve().parent
ROOT_DIR = VIEWER_DIR.parents[1]
DEFAULT_RECORDING_DIRS = [
    ROOT_DIR / "reference" / "state_recordings",
    Path.home() / ".local/share/Steam/steamapps/common/Slay the Spire 2/state_recordings",
]


def _revision(path: Path) -> str:
    stat = path.stat()
    identity = f"{path.resolve()}:{stat.st_size}:{stat.st_mtime_ns}"
    return hashlib.sha256(identity.encode()).hexdigest()


class WorkerClient:
    """One thread-safe persistent native worker with restart on failure."""

    def __init__(self) -> None:
        self._lock = threading.RLock()
        self._ctx = None
        self._run = None

    def _close(self) -> None:
        if self._ctx is not None:
            try:
                self._ctx.__exit__(None, None, None)
            except Exception:
                pass
        self._ctx = None
        self._run = None

    def call(self, fn):
        with self._lock:
            for attempt in range(2):
                try:
                    if self._run is None:
                        self._ctx = replay_worker.driver()
                        self._run = self._ctx.__enter__()
                    return fn(self._run)
                except (RuntimeError, BrokenPipeError, OSError):
                    self._close()
                    if attempt:
                        raise
        raise RuntimeError("worker unavailable")


class ViewerState:
    def __init__(self, extra_dirs: list[Path] | None = None) -> None:
        self.recording_dirs: list[Path] = []
        for d in (extra_dirs or []) + DEFAULT_RECORDING_DIRS:
            if d.exists() and d not in self.recording_dirs:
                self.recording_dirs.append(d)
        self._meta_lock = threading.RLock()
        self._meta_cache: dict[tuple[str, int, int], dict[str, Any]] = {}
        self._index_cache: dict[tuple[str, int, int], dict[str, Any]] = {}
        self.workers = WorkerClient()

    def _cached_header(self, path: Path) -> dict[str, Any]:
        stat = path.stat()
        key = (str(path.resolve()), stat.st_size, stat.st_mtime_ns)
        with self._meta_lock:
            cached = self._meta_cache.get(key)
        if cached is not None:
            return cached
        raw = next(recording.recording_lines(path), b"{}")
        event = json.loads(raw)
        header = recording._header_from_event(event)
        data = {"header": header, "revision": _revision(path), "size_bytes": stat.st_size}
        with self._meta_lock:
            self._meta_cache[key] = data
        return data

    def _cached_index_header(self, path: Path) -> dict[str, Any]:
        stat = path.stat()
        key = (str(path.resolve()), stat.st_size, stat.st_mtime_ns)
        with self._meta_lock:
            cached = self._index_cache.get(key)
        if cached is not None:
            return cached
        index = recording.recording_index(path)
        data = {"header": index.header, "revision": _revision(path), "size_bytes": stat.st_size}
        with self._meta_lock:
            self._index_cache[key] = data
        return data

    def list_recordings(self) -> list[dict[str, Any]]:
        items: list[dict[str, Any]] = []
        seen: set[Path] = set()
        for d in self.recording_dirs:
            if not d.exists():
                continue
            files = [p for p in d.iterdir() if p.name.endswith(recording.ARCHIVE_SUFFIXES) and p.is_file()]
            files += list(d.glob("*/*" + recording.XZ_SUFFIX))
            files += list(d.glob("*/*" + recording.STS2REC_SUFFIX))
            for p in sorted(files, key=lambda x: x.name, reverse=True):
                rp = p.resolve()
                if rp in seen:
                    continue
                seen.add(rp)
                try:
                    info = self._cached_header(p)
                    header = info["header"]
                    items.append({
                        "id": p.name, "path": str(p), "dir_label": d.parent.name + "/" + d.name,
                        "size_bytes": info["size_bytes"],
                        "size_mb": round(info["size_bytes"] / 1024 / 1024, 2),
                        "characters": header.get("players") or [],
                        "ascension_level": header.get("ascension_level"),
                        "game_mode": header.get("game_mode"),
                        "version_metadata": header.get("version_metadata"),
                    })
                except Exception as exc:
                    items.append({"id": p.name, "path": str(p), "error": str(exc)})
        return items

    def find_recording_path(self, file_id: str) -> Path | None:
        if Path(file_id).name != file_id or not file_id.endswith(recording.ARCHIVE_SUFFIXES):
            return None
        for d in self.recording_dirs:
            for candidate in (d / file_id, *d.glob("*/" + file_id)):
                if candidate.is_file():
                    return candidate
        return None

    def recording_info(self, file_id: str) -> dict[str, Any]:
        path = self.find_recording_path(file_id)
        if path is None:
            raise FileNotFoundError(file_id)
        info = self._cached_index_header(path)
        header = info["header"]
        return {
            "id": file_id, "source_file": path.name, "revision": info["revision"],
            "size_bytes": info["size_bytes"], "version_metadata": header.get("version_metadata"),
            "players": header.get("players") or [], "ascension_level": header.get("ascension_level"),
            "game_mode": header.get("game_mode"),
            "combats": header.get("combats_meta") or [],
        }

    def combat_view(self, file_id: str, combat_index: int) -> dict[str, Any]:
        path = self.find_recording_path(file_id)
        if path is None:
            raise FileNotFoundError(file_id)
        start, end = recording.combat_bounds(path, combat_index)
        events = []
        base_run_state: dict[str, Any] | None = None
        for raw in recording.recording_range(path, start, end):
            event = json.loads(raw)
            snap = event.get("state_snapshot")
            if isinstance(snap, dict):
                run = snap.get("run_state")
                if isinstance(run, dict) and run.get("run_state_mode") in (None, "full"):
                    base_run_state = run
            events.append(display.frame_view(event, base_run_state))
        info = self.recording_info(file_id)
        meta = next((c for c in info["combats"] if c.get("combat_index") == combat_index), None)
        return {"id": file_id, "combat_index": combat_index, "start_seq": start, "end_seq": end,
                "encounter_id": meta.get("encounter_id") if meta else None, "steps": events}

    def step_view(self, file_id: str, seq: int) -> dict[str, Any]:
        path = self.find_recording_path(file_id)
        if path is None:
            raise FileNotFoundError(file_id)
        raw = next(recording.recording_range(path, seq, seq), None)
        if raw is None:
            raise ValueError(f"event #{seq} not found")
        event = json.loads(raw)
        base_run_state: dict[str, Any] | None = None
        snap = event.get("state_snapshot")
        if isinstance(snap, dict):
            run = snap.get("run_state")
            if isinstance(run, dict) and run.get("run_state_mode") == "combat_dynamic":
                combat_index = event.get("combat_index")
                if isinstance(combat_index, int) and combat_index > 0:
                    setup_snap = recording.combat_setup_snapshot(path, combat_index)
                    base_run_state = setup_snap.get("run_state")
        return display.frame_view(event, base_run_state)

    def raw_event(self, file_id: str, seq: int) -> Any:
        path = self.find_recording_path(file_id)
        if path is None:
            raise FileNotFoundError(file_id)
        raw = next(recording.recording_range(path, seq, seq), None)
        if raw is None:
            raise ValueError(f"event #{seq} not found")
        return json.loads(raw)

    def analyze(self, file_id: str, combat_index: int) -> dict[str, Any]:
        path = self.find_recording_path(file_id)
        if path is None:
            raise FileNotFoundError(file_id)
        return self.workers.call(lambda run: differential.analyze_with_worker(path, combat_index, run)[0])

    def witness(self, file_id: str, combat_index: int) -> dict[str, Any]:
        path = self.find_recording_path(file_id)
        if path is None:
            raise FileNotFoundError(file_id)
        return self.workers.call(lambda run: differential.witness_with_worker(path, combat_index, run))


def create_handler(state: ViewerState):
    class ViewerHTTPHandler(BaseHTTPRequestHandler):
        def do_GET(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            route = parsed.path
            query = urllib.parse.parse_qs(parsed.query)
            if route in ("/", "/index.html"):
                content = (VIEWER_DIR / "index.html").read_bytes()
                self.send_response(HTTPStatus.OK)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(content)))
                self.end_headers()
                self.wfile.write(content)
                return
            try:
                if route == "/api/recordings":
                    self._json({"recordings": state.list_recordings()})
                    return
                file_id = query.get("id", [""])[0]
                if route == "/api/recording":
                    self._json(state.recording_info(file_id)); return
                if route in ("/api/combat", "/api/analyze", "/api/witness"):
                    raw_index = query.get("combat", ["1"])[0]
                    try:
                        combat = int(raw_index)
                        if combat < 1:
                            raise ValueError
                    except ValueError:
                        self._json({"error": "combat must be a positive integer"}, HTTPStatus.BAD_REQUEST); return
                    if route == "/api/combat":
                        self._json(state.combat_view(file_id, combat)); return
                    if route == "/api/analyze":
                        self._json(state.analyze(file_id, combat)); return
                    raw = json.dumps(state.witness(file_id, combat), ensure_ascii=False, indent=2).encode()
                    self._bytes(raw, download=f"combat-{combat}.witness.json"); return
                if route in ("/api/step", "/api/raw"):
                    raw_seq = query.get("seq", [""])[0]
                    try:
                        seq = int(raw_seq)
                        if seq < 1:
                            raise ValueError
                    except ValueError:
                        self._json({"error": "seq must be a positive integer"}, HTTPStatus.BAD_REQUEST); return
                    if route == "/api/step":
                        self._json(state.step_view(file_id, seq))
                    else:
                        self._json(state.raw_event(file_id, seq))
                    return
                self.send_error(HTTPStatus.NOT_FOUND, "Not Found")
            except FileNotFoundError:
                self._json({"error": "recording not found"}, HTTPStatus.NOT_FOUND)
            except (ValueError, KeyError, EOFError) as exc:
                self._json({"error": str(exc)}, HTTPStatus.UNPROCESSABLE_ENTITY)
            except Exception as exc:
                self._json({"error": str(exc)}, HTTPStatus.INTERNAL_SERVER_ERROR)

        def _json(self, obj: Any, status: HTTPStatus = HTTPStatus.OK) -> None:
            self._bytes(json.dumps(obj, ensure_ascii=False).encode(), status)

        def _bytes(self, raw: bytes, status: HTTPStatus = HTTPStatus.OK,
                   download: str | None = None) -> None:
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            if download:
                self.send_header("Content-Disposition", f'attachment; filename="{download}"')
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def log_message(self, fmt: str, *args: Any) -> None:
            pass

    return ViewerHTTPHandler


def main() -> None:
    parser = argparse.ArgumentParser(description="STS2 Replay Viewer & Lean Differential Server")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--dir", action="append", default=[])
    args = parser.parse_args()
    state = ViewerState([Path(d) for d in args.dir])
    server = ThreadingHTTPServer((args.host, args.port), create_handler(state))
    print(f"[Sts2Replay] Serving on http://{args.host}:{args.port}")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\n[Sts2Replay] Shutting down.")


if __name__ == "__main__":
    main()
