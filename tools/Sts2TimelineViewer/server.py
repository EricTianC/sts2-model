#!/usr/bin/env python3
"""
Local HTTP Server for the STS2 Timeline-Style History Viewer & Lean-4 Compression Explorer.
Uses only Python standard library (`http.server`) and caches compiled slim bundles under
`.agent_works/timeline_viewer_cache/` so mainline files remain untouched.
"""

from __future__ import annotations

import argparse
import gzip
import json
import os
import sys
import urllib.parse
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

VIEWER_DIR = Path(__file__).resolve().parent
ROOT_DIR = VIEWER_DIR.parents[1]
sys.path.insert(0, str(ROOT_DIR))

from tools.Sts2TimelineViewer.lean_compressor import LeanCatalog, build_slim_doc, compress_recording

CACHE_DIR = ROOT_DIR / ".agent_works" / "timeline_viewer_cache"
DEFAULT_RECORDING_DIRS = [
    ROOT_DIR / "reference" / "state_recordings",
    Path.home() / ".local/share/Steam/steamapps/common/Slay the Spire 2/state_recordings",
]


class ViewerState:
    def __init__(self, extra_dirs: list[Path] | None = None) -> None:
        self.catalog = LeanCatalog()
        self.recording_dirs: list[Path] = []
        for d in (extra_dirs or []) + DEFAULT_RECORDING_DIRS:
            if d.exists() and d not in self.recording_dirs:
                self.recording_dirs.append(d)
        self.memory_cache: dict[str, dict[str, Any]] = {}
        CACHE_DIR.mkdir(parents=True, exist_ok=True)

    def list_recordings(self) -> list[dict[str, Any]]:
        items: list[dict[str, Any]] = []
        seen_paths: set[Path] = set()
        for d in self.recording_dirs:
            if not d.exists():
                continue
            for p in sorted(d.glob("*.ndjson"), key=lambda x: x.name, reverse=True):
                rp = p.resolve()
                if rp in seen_paths:
                    continue
                seen_paths.add(rp)
                size_bytes = p.stat().st_size
                # Quick first-line peek for characters & timestamp
                chars: list[str] = []
                try:
                    with p.open("r", encoding="utf-8") as f:
                        first = f.readline().strip()
                        if first:
                            d0 = json.loads(first)
                            rs = (d0.get("state_snapshot") or {}).get("run_state") or {}
                            for pl in rs.get("players") or []:
                                cid = pl.get("character_id")
                                if cid:
                                    chars.append(cid.replace("CHARACTER.", ""))
                except Exception:
                    pass
                items.append({
                    "id": p.name,
                    "path": str(p),
                    "dir_label": d.parent.name + "/" + d.name,
                    "size_bytes": size_bytes,
                    "size_mb": round(size_bytes / 1024 / 1024, 2),
                    "characters": chars,
                    "is_cached": (CACHE_DIR / f"{p.name}.cache.json").exists() or p.name in self.memory_cache,
                })
        return items

    def find_recording_path(self, file_id: str) -> Path | None:
        for d in self.recording_dirs:
            candidate = d / file_id
            if candidate.exists():
                return candidate
        return None

    def get_compiled_recording(self, file_id: str) -> dict[str, Any]:
        if file_id in self.memory_cache:
            data = self.memory_cache[file_id]
            self._ensure_slim_artifacts(file_id, data)
            return data

        path = self.find_recording_path(file_id)
        if path is None:
            raise FileNotFoundError(f"Recording not found: {file_id}")

        cache_file = CACHE_DIR / f"{path.name}.cache.json"
        comp_mtime = (VIEWER_DIR / "lean_compressor.py").stat().st_mtime
        if (
            cache_file.exists()
            and cache_file.stat().st_mtime >= path.stat().st_mtime
            and cache_file.stat().st_mtime >= comp_mtime
        ):
            data = json.loads(cache_file.read_text(encoding="utf-8"))
            self._ensure_slim_artifacts(path.name, data)
            self.memory_cache[file_id] = data
            return data

        data = compress_recording(path, self.catalog)
        try:
            cache_file.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
            self._ensure_slim_artifacts(path.name, data)
        except Exception:
            pass
        # Keep up to 3 large recordings in memory
        if len(self.memory_cache) >= 3:
            oldest = next(iter(self.memory_cache))
            self.memory_cache.pop(oldest, None)
        self.memory_cache[file_id] = data
        return data

    def _ensure_slim_artifacts(self, file_name: str, data: dict[str, Any]) -> tuple[Path, Path]:
        base_name = file_name.replace(".full.ndjson", "").replace(".ndjson", "")
        slim_path = CACHE_DIR / f"{base_name}.slim.json"
        gz_path = CACHE_DIR / f"{base_name}.slim.json.gz"
        if not slim_path.exists() or not gz_path.exists():
            slim_doc = build_slim_doc(data["source_file"], data["run_snapshots"], data["steps"])
            slim_bytes = json.dumps(slim_doc, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
            slim_path.write_bytes(slim_bytes)
            gz_path.write_bytes(gzip.compress(slim_bytes))
        return slim_path, gz_path


def create_handler(state: ViewerState):
    class ViewerHTTPHandler(BaseHTTPRequestHandler):
        def do_GET(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            route = parsed.path
            query = urllib.parse.parse_qs(parsed.query)

            if route in ("/", "/index.html"):
                html_path = VIEWER_DIR / "index.html"
                content = html_path.read_bytes()
                self.send_response(HTTPStatus.OK)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(content)))
                self.end_headers()
                self.wfile.write(content)
                return

            if route == "/api/recordings":
                self._send_json({
                    "catalog_summary": {
                        "cards": len(state.catalog.cards),
                        "relics": len(state.catalog.relics),
                        "powers": len(state.catalog.powers),
                        "temporary_powers": len(state.catalog.temporary_powers),
                        "modeled_cards": len(state.catalog.modeled_cards),
                        "behavior_inventory": len(state.catalog.behavior_inventory),
                    },
                    "recordings": state.list_recordings(),
                })
                return

            if route == "/api/recording":
                file_id = (query.get("id") or [""])[0]
                if not file_id:
                    self._send_json({"error": "Missing id parameter"}, HTTPStatus.BAD_REQUEST)
                    return
                try:
                    bundle = state.get_compiled_recording(file_id)
                    # Return metadata, metrics, combats index, run_snapshots, and lightweight step headers
                    light_steps = [
                        {
                            "idx": idx,
                            "seq": s["seq"],
                            "combat_index": s["combat_index"],
                            "combat_step_idx": s["combat_step_idx"],
                            "active_action_id": s["active_action_id"],
                            "active_action_class": s["active_action_class"],
                            "event_kind": s["event_kind"],
                            "category": s["category"],
                            "label": s["label"],
                            "card_entry": s.get("card_entry"),
                            "is_tier2_modeled": s.get("is_tier2_modeled"),
                            "compression_mode": s["compression_mode"],
                            "lean_rule": s["lean_rule"],
                            "stored_state_bytes": s["stored_state_bytes"],
                            "fnv1a_hex": s["fnv1a_hex"],
                            "round_number": (s["combat_state_full"] or {}).get("round_number"),
                            "current_side": (s["combat_state_full"] or {}).get("current_side"),
                        }
                        for idx, s in enumerate(bundle["steps"])
                    ]
                    self._send_json({
                        "source_file": bundle["source_file"],
                        "metrics": bundle["metrics"],
                        "combats": bundle["combats"],
                        "run_snapshots": bundle["run_snapshots"],
                        "steps": light_steps,
                    })
                except Exception as ex:
                    self._send_json({"error": str(ex)}, HTTPStatus.INTERNAL_SERVER_ERROR)
                return

            if route == "/api/step":
                file_id = (query.get("id") or [""])[0]
                idx_str = (query.get("idx") or ["0"])[0]
                try:
                    bundle = state.get_compiled_recording(file_id)
                    idx = max(0, min(int(idx_str), len(bundle["steps"]) - 1))
                    step = bundle["steps"][idx]
                    prev_step = bundle["steps"][idx - 1] if idx > 0 else None

                    # Resolve active run_snapshot up to idx
                    run_snap = None
                    for i in range(idx, -1, -1):
                        r_ref = bundle["steps"][i].get("run_snapshot_ref")
                        if r_ref is not None and 0 <= r_ref < len(bundle["run_snapshots"]):
                            run_snap = bundle["run_snapshots"][r_ref]
                            break

                    self._send_json({
                        "idx": idx,
                        "step": step,
                        "prev_combat_state": prev_step.get("combat_state_full") if prev_step else None,
                        "run_snapshot": run_snap,
                    })
                except Exception as ex:
                    self._send_json({"error": str(ex)}, HTTPStatus.INTERNAL_SERVER_ERROR)
                return

            if route in ("/api/slim", "/api/slim_gz"):
                file_id = (query.get("id") or [""])[0]
                try:
                    bundle = state.get_compiled_recording(file_id)
                    slim_path, gz_path = state._ensure_slim_artifacts(bundle["source_file"], bundle)
                    if route == "/api/slim":
                        raw = slim_path.read_bytes()
                        self.send_response(HTTPStatus.OK)
                        self.send_header("Content-Type", "application/json; charset=utf-8")
                        self.send_header("Content-Disposition", f'inline; filename="{slim_path.name}"')
                        self.send_header("Content-Length", str(len(raw)))
                        self.end_headers()
                        self.wfile.write(raw)
                    else:
                        raw = gz_path.read_bytes()
                        self.send_response(HTTPStatus.OK)
                        self.send_header("Content-Type", "application/gzip")
                        self.send_header("Content-Disposition", f'attachment; filename="{gz_path.name}"')
                        self.send_header("Content-Length", str(len(raw)))
                        self.end_headers()
                        self.wfile.write(raw)
                except Exception as ex:
                    self._send_json({"error": str(ex)}, HTTPStatus.INTERNAL_SERVER_ERROR)
                return

            self.send_error(HTTPStatus.NOT_FOUND, "Not Found")

        def _send_json(self, obj: Any, status: HTTPStatus = HTTPStatus.OK) -> None:
            raw = json.dumps(obj, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def log_message(self, fmt: str, *args: Any) -> None:
            pass

    return ViewerHTTPHandler


def main() -> None:
    parser = argparse.ArgumentParser(description="STS2 Timeline History Viewer & Lean-4 Compression Explorer")
    parser.add_argument("--host", default="127.0.0.1", help="Bind host (default: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=8765, help="Bind port (default: 8765)")
    parser.add_argument("--dir", action="append", default=[], help="Additional recording directory")
    args = parser.parse_args()

    extra_dirs = [Path(d) for d in args.dir]
    state = ViewerState(extra_dirs)
    server = ThreadingHTTPServer((args.host, args.port), create_handler(state))
    print(f"[Sts2TimelineViewer] Serving on http://{args.host}:{args.port}")
    print(f"[Sts2TimelineViewer] Found {len(state.list_recordings())} recordings across {len(state.recording_dirs)} folder(s)")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\n[Sts2TimelineViewer] Shutting down.")


if __name__ == "__main__":
    main()
