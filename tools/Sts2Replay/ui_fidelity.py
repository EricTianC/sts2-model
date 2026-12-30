"""Calibrate original solo RecorderMod files directly against a fresh native worker."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path

from . import calibration, headless


def _digest(path: Path) -> dict:
    with path.open("rb") as source:
        return {"path": str(path), "sha256": hashlib.file_digest(source, "sha256").hexdigest()}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True, help="New directory for traces, frame ledgers and reports")
    parser.add_argument("--data-dir", help="Target STS2 data directory")
    parser.add_argument("recordings", type=Path, nargs="*", help="Short solo recordings, including unfinished runs")
    parser.add_argument("--route", type=Path, nargs="+", action="append", default=[], metavar="PATH",
                        help="Complete UI route: opening file and optional continuation; repeat for more routes")
    args = parser.parse_args()
    if any(len(route) > 2 for route in args.route) or not (args.route or args.recordings):
        parser.error("supply recordings or --route START [RESUME]")
    output = args.output.resolve()
    output.mkdir(parents=True)
    failed = False
    cases = [(False, [p]) for p in args.recordings] + [(True, route) for route in args.route]
    for index, (route, sources) in enumerate(cases, 1):
        path = sources[0]
        directory = output / f"{index:02}-{path.stem}"
        directory.mkdir()
        inputs = [_digest(source) for source in sources]
        with (directory / "frames.jsonl").open("x", encoding="utf-8") as frames:
            report = calibration._one(
                path, lambda: headless.HeadlessOracleClient(args.data_dir, stderr_path=directory / "worker.log"),
                output=directory, emit=lambda frame: print(json.dumps(frame, ensure_ascii=False), file=frames),
                route=route, resume=sources[1] if len(sources) == 2 else None)
        trace = directory / "oracle.ndjson"
        report.update(schema="sts2.ui-fidelity.v1", sources=inputs, route=route,
                      trace=_digest(trace) if trace.exists() else None, ledger=_digest(directory / "frames.jsonl"))
        with (directory / "report.json").open("x", encoding="utf-8") as stream:
            json.dump(report, stream, indent=2, ensure_ascii=False)
        failed |= report["status"] != "match"
        print(json.dumps({key: report[key] for key in ("file", "status", "error", "terminal", "frames_total",
                          "frames_matched", "presentation_only_frames", "unexplained_frames", "missing_ui_frames",
                          "missing_oracle_frames") if key in report}), flush=True)
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
