"""Calibrate original solo RecorderMod files directly against a fresh native worker."""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path

from . import calibration, headless


def _digest(path: Path) -> dict:
    with path.open("rb") as source:
        return {"path": str(path), "sha256": hashlib.file_digest(source, "sha256").hexdigest()}


def _totals(reports: list[dict]) -> dict:
    strict = Counter()
    shared = Counter()
    state_fields = Counter()
    by_event = defaultdict(Counter)
    episodes = defaultdict(Counter)
    for report in reports:
        # Invalid and unsupported captures can have diagnostic prefixes; never
        # enlarge the measured frame population with them.
        if report["status"] not in ("match", "diverged"):
            continue
        for field in ("frames_total", "frames_matched", "presentation_only_frames", "unexplained_frames",
                      "missing_ui_frames", "missing_oracle_frames"):
            strict[field] += report[field]
        for key, histogram in report["unexplained_episodes"].items():
            episodes[key].update(histogram)
        measured = report["ignoring_presentation"]
        shared.update(measured["all"])
        state_fields.update(measured["same_position_state_fields"])
        for event, counts in measured["by_ui_event"].items():
            by_event[event].update(counts)
    return dict(statuses=Counter(r["status"] for r in reports), strict=strict,
                unexplained_episodes=episodes,
                ignoring_presentation=dict(all=shared, by_ui_event=by_event,
                                           same_position_state_fields=state_fields))


def _summary(reports: list[dict]) -> dict:
    identity = None
    sources = set()
    cases = []
    for report in reports:
        hashes = [item["sha256"] for item in report["sources"]]
        for sha in hashes:
            if sha in sources:
                raise ValueError(f"duplicate UI input {sha}")
            sources.add(sha)
        if report["status"] in ("match", "diverged"):
            pair = {key: report[key] for key in ("oracle_version", "patch_ledger_hash")}
            pair.update({key: report["runtime"][key] for key in ("game_version", "game_commit", "assembly_sha256")})
            if identity is not None and pair != identity:
                raise ValueError("cannot pool different native runtimes or patches")
            identity = pair
        cases.append(dict(route=report["route"], status=report["status"], inputs=hashes,
                          trace=report["trace"]["sha256"] if report["trace"] else None,
                          ledger=report["ledger"]["sha256"]))
    return dict(schema="sts2.ui-fidelity-summary.v1", identity=identity, captures=cases, total=_totals(reports),
                routes=_totals([r for r in reports if r["route"]]),
                short=_totals([r for r in reports if not r["route"]]))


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
    reports = []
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
        reports.append(report)
        print(json.dumps({key: report[key] for key in ("file", "status", "error", "terminal", "frames_total",
                          "frames_matched", "presentation_only_frames", "unexplained_frames", "missing_ui_frames",
                          "missing_oracle_frames") if key in report}), flush=True)
    summary = _summary(reports)
    with (output / "summary.json").open("x", encoding="utf-8") as stream:
        json.dump(summary, stream, indent=2, ensure_ascii=False)
    return int(any(r["status"] != "match" for r in reports))


if __name__ == "__main__":
    raise SystemExit(main())
