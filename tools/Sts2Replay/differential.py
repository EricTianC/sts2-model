"""Differentially replay recorded runs, combats or single plays against the native worker."""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
import zlib
from pathlib import Path
from typing import Any

if __package__:
    from . import (
        combat_steps, protocol, protocol_projection, protocol_restore, recording,
        replay_compare, replay_step, replay_worker, run_projection, run_replay,
    )
else:
    import combat_steps
    import protocol
    import protocol_projection
    import protocol_restore
    import recording
    import replay_compare
    import replay_step
    import replay_worker
    import run_projection
    import run_replay

Record = dict[str, Any]
DIFFERENTIAL_SCHEMA = "sts2.differential.v2"
WITNESS_SCHEMA = "sts2.witness.v2"


def _request(path: Path, combat_index: int, context: Record) -> Record:
    try:
        return combat_steps.extract(path, combat_index, context)
    except (KeyError, TypeError, IndexError) as exc:
        raise ValueError(f"incomplete recorder fields: {exc}") from exc


def prepare(path: Path, combat_index: int) -> tuple[Record, Record]:
    context = combat_steps.context(path)
    request = _request(path, combat_index, context)
    if context["checkpoint_issues"]:
        raise ValueError("; ".join(context["checkpoint_issues"]))
    return request, context


def _file_sha256(path: Path, label: str) -> str:
    try:
        digest = hashlib.sha256()
        with path.open("rb") as handle:
            for chunk in iter(lambda: handle.read(1024 * 1024), b""):
                digest.update(chunk)
        return digest.hexdigest()
    except OSError as exc:
        raise RuntimeError(f"{label} unavailable at {path}: {exc}") from exc


def verifier_identity() -> Record:
    """Hashes of the native executable and verifier sources plus the wire/report schemas."""
    executable = replay_worker.executable_path()
    protocol_file = getattr(protocol, "__file__", None)
    if not protocol_file:
        raise RuntimeError("protocol.py unavailable for verifier identity")
    # Keep the original per-file hashes stable in meaning. Fingerprint every
    # processing module as well, using the loaded sources in either import mode.
    processing = {}
    for module in (combat_steps, protocol_projection, protocol_restore, recording,
                   replay_compare, replay_step, replay_worker, run_projection, run_replay):
        name = module.__name__.rsplit(".", 1)[-1] + ".py"
        source = getattr(module, "__file__", None)
        if not source:
            raise RuntimeError(f"{name} unavailable for verifier identity")
        processing[name] = _file_sha256(Path(source).resolve(), name)
    return {
        "schema": "sts2.verifier-identity.v1",
        "executable": str(executable.resolve()),
        "executable_sha256": _file_sha256(executable, "Lean replay worker"),
        "protocol_sha256": _file_sha256(Path(protocol_file).resolve(), "protocol.py"),
        "differential_sha256": _file_sha256(Path(__file__).resolve(), "differential.py"),
        "processing_sha256": processing,
        "replay_input_schema": protocol.REPLAY_INPUT_SCHEMA,
        "step_input_schema": protocol.STEP_INPUT_SCHEMA,
        "differential_schema": DIFFERENTIAL_SCHEMA,
        "witness_schema": WITNESS_SCHEMA,
    }


def predict(request: Record) -> dict[int, Record]:
    with replay_worker.driver() as run:
        response = run(request)
    if response.get("error"):
        raise ValueError(response["error"])
    return replay_compare.states(response)


def analyze_with_worker(path: Path, combat_index: int | None, run, *, resume: Path | None = None) -> tuple[Record, Record | None]:
    report = {"schema": DIFFERENTIAL_SCHEMA, "source_file": path.name, "combat_index": combat_index,
              "version_metadata": None, "inputs": [], "rng_audit": [], "frames": [],
              "first_divergence": None, "status": "unsupported", "error": None, "checkpoint_issues": []}
    context = combat_steps.context(path)
    report["version_metadata"] = context["version_metadata"]
    try:
        if combat_index is None:
            report["schema"] = "sts2.run-differential.v1"
            request, checkpoints = run_replay.prepare(path, resume)
            if resume:
                restart, = [r["restart"] for r in request["rooms"] if "restart" in r]
                report["continuation"] = {"file": resume.name, "seq_offset": restart["loadSeq"] - 1,
                                          "interrupted_setup": restart["seq"]}
            expected = list(checkpoints)
            if expected != sorted(expected):
                raise ValueError("non-monotonic run checkpoints")
            context.update(checkpoints=checkpoints, complete=True, inputs=request)
            report["combats"] = sum("steps" in room for room in request["rooms"])
            report["attempts"] = report["combats"] + sum("restart" in room for room in request["rooms"])
        else:
            request = _request(path, combat_index, context)
            expected = [seq for step in request["steps"] for seq in combat_steps.checkpoint_seqs(step)]
    except (ValueError, KeyError, TypeError, IndexError) as exc:
        report["error"] = str(exc)
        return report, None
    report["inputs"] = context["inputs"]
    report["rng_audit"] = context["rng_audit"]
    replay_compare.compare_response(report, context, expected, request, run(request))
    return report, request


def analyze(path: Path, combat_index: int) -> Record:
    with replay_worker.driver() as run:
        return analyze_with_worker(path, combat_index, run)[0]


def analyze_run(path: Path, *, resume: Path | None = None) -> Record:
    with replay_worker.driver() as run:
        return analyze_with_worker(path, None, run, resume=resume)[0]


def verify_witness(case: Record, run) -> Record:
    if case["schema"] != WITNESS_SCHEMA:
        raise ValueError("unsupported witness schema")
    result = run(case["request"])
    if result.get("error"):
        raise ValueError(result["error"])
    if type(case["seq"]) is not int:
        raise ValueError("witness seq must be an integer")
    predicted = replay_compare.states(result)[case["seq"]]
    delta = replay_compare.compare_frame(case, predicted)
    # Python's dict equality also conflates true/false with 1/0 in saved deltas.
    target = case["difference"]
    reproduced = any(field["path"] == target["path"] and next(replay_compare.differences(target, field), None) is None
                     for field in delta)
    return {"seq": case["seq"], "reproduced": reproduced, "differences": delta}


def checkpoint_witness(request: Record, combat_index: int, metadata: Record, seq: int,
                       observed: Record, difference: Record) -> Record:
    """Package the given input, without changing the commands that produced the checkpoint."""
    return {"schema": WITNESS_SCHEMA, "combat_index": combat_index, "version_metadata": metadata,
            "seq": seq, "observed": observed, "difference": difference, "request": request}


def witness_with_worker(path: Path, combat_index: int, run) -> Record:
    report, request = analyze_with_worker(path, combat_index, run)
    first = report["first_divergence"]
    if first is None:
        raise ValueError(report["error"] or "no divergent checkpoint")
    steps = request["steps"]
    cutoff = next(i for i, step in enumerate(steps) if first["seq"] in combat_steps.checkpoint_seqs(step))
    steps = steps[:cutoff + 1]
    if steps[-1].get("checkpointSeq") == first["seq"] and "afterTurnSeq" in steps[-1]:
        steps[-1] = dict(steps[-1])
        del steps[-1]["afterTurnSeq"]
    case = checkpoint_witness({**request, "steps": steps}, combat_index, report["version_metadata"],
                              first["seq"], first["observed"], first["differences"][0])
    case["source_file"] = path.name
    # A historical recording is immutable. This command minimizes only the
    # model input, never a certified two-sided run (see run_reduction).
    i = 1
    while i < len(steps) - 1:
        trial = steps[:i] + steps[i + 1:]
        case["request"]["steps"] = trial
        try:
            same = verify_witness(case, run)["reproduced"]
        except (ValueError, KeyError):
            same = False
        if same:
            steps = trial
            i = 1
        else:
            i += 1
    case["request"]["steps"] = steps
    if not verify_witness(case, run)["reproduced"]:
        raise ValueError("non-reproducible witness")
    return case


def witness(path: Path, combat_index: int) -> Record:
    """One-deletion-minimal external command sequence for the same first field failure."""
    with replay_worker.driver() as run:
        return witness_with_worker(path, combat_index, run)


def run_step_mode(path: Path, limit: int | None) -> tuple[list[Record], int]:
    reports: list[Record] = []
    with replay_worker.driver() as run:
        for count, boundaries in enumerate(replay_step.plays(recording.recording_lines(path))):
            if limit is not None and count >= limit:
                break
            reports.append(replay_step.compare_play(run, *boundaries))
    if any(r["status"] in ("mismatch", "rejected") for r in reports):
        code = 1
    elif any(r["status"] in ("unsupported", "incomplete") for r in reports):
        code = 2
    else:
        code = 0
    return reports, code


def _recording_files(directory: Path) -> list[Path]:
    files = [p for p in directory.iterdir() if p.is_file() and p.name.endswith(recording.ARCHIVE_SUFFIXES)]
    return sorted({p.resolve() for p in files}, key=lambda p: p.name, reverse=True)


def run_batch(directory: Path, max_combats: int, mode: str, limit_steps: int | None) -> tuple[Record, int]:
    files = _recording_files(directory)
    summary: Record = {"schema": "sts2.replay-batch.v1", "directory": str(directory),
                       "files": [], "by_version": {}, "top_errors": {}}
    errors: dict[str, int] = {}
    if mode == "step":
        for path in files:
            reports, _code = run_step_mode(path, limit_steps)
            summary["files"].append({"file": path.name, "step_reports": reports})
        return summary, 0
    with replay_worker.driver() as run:
        for path in files:
            item: Record = {"file": path.name, "combats": [], "status_counts": {}}
            try:
                index = recording.recording_index(path)
                combats = sorted(int(k) for k in index.combats)
            except Exception as exc:
                item["error"] = str(exc)
                summary["files"].append(item)
                continue
            for combat_index in combats[:max_combats]:
                report, _request_obj = analyze_with_worker(path, combat_index, run)
                status = report["status"]
                item["status_counts"][status] = item["status_counts"].get(status, 0) + 1
                version_match = (report.get("version_metadata") or {}).get("version_match")
                group = summary["by_version"].setdefault(str(version_match), {})
                group[status] = group.get(status, 0) + 1
                entry = {"combat_index": combat_index, "status": status}
                if report.get("error"):
                    entry["error"] = report["error"]
                    errors[report["error"]] = errors.get(report["error"], 0) + 1
                if report.get("first_divergence"):
                    first = report["first_divergence"]
                    entry["first_divergence"] = {
                        "seq": first["seq"], "label": first["label"],
                        "differences": first["differences"][:5],
                    }
                item["combats"].append(entry)
            summary["files"].append(item)
    summary["top_errors"] = dict(sorted(errors.items(), key=lambda kv: (-kv[1], kv[0]))[:20])
    return summary, 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path, nargs="?")
    parser.add_argument("--combat", type=int)
    parser.add_argument("--mode", choices=("combat", "step", "run"), default="combat")
    parser.add_argument("--resume", type=Path, help="continuation after quitting mid-combat (--mode run)")
    parser.add_argument("--limit", type=int)
    parser.add_argument("--batch", type=Path)
    parser.add_argument("--max-combats-per-file", type=int, default=3)
    parser.add_argument("--out", type=Path, help="new JSON file (default: stdout)")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--witness", action="store_true", help="minimize model input against a recorded checkpoint")
    group.add_argument("--verify-witness", action="store_true", help="replay an exported witness without the recording")
    args = parser.parse_args()
    if args.resume and args.mode != "run":
        parser.error("--resume requires --mode run")
    if args.mode == "run" and (args.batch or args.combat is not None or args.witness or args.verify_witness
                               or args.limit is not None):
        parser.error("--mode run does not take combat filters, batches or witness flags")
    if args.combat is None:
        args.combat = 1
    try:
        if args.path is None and args.batch is None:
            parser.error("path is required unless --batch is used")
        if args.batch is not None or args.mode == "step":
            if args.batch is not None:
                result, code = run_batch(args.batch, args.max_combats_per_file, args.mode, args.limit)
            else:
                result, code = run_step_mode(args.path, args.limit)
            text = json.dumps(result, ensure_ascii=False, indent=2)
            if args.out:
                with args.out.open("x", encoding="utf-8") as dest:
                    dest.write(text)
                print(f"{args.out}: {code}")
            else:
                print(text)
            return code
        if args.mode == "run":
            result = analyze_run(args.path, resume=args.resume)
            ok = result["status"] == "match"
        elif args.verify_witness:
            with replay_worker.driver() as run:
                result = verify_witness(json.loads(args.path.read_bytes()), run)
            ok = result["reproduced"]
        elif args.witness:
            result = witness(args.path, args.combat)
            ok = True
        else:
            result = analyze(args.path, args.combat)
            ok = result["status"] == "match"
        if args.out:
            with args.out.open("x", encoding="utf-8") as dest:
                json.dump(result, dest, ensure_ascii=False, indent=2)
            print(f"{args.out}: {result.get('status', 'witness')}")
        else:
            print(json.dumps(result, ensure_ascii=False))
        return 0 if ok else 1
    except (ValueError, KeyError, OSError, RuntimeError, EOFError, zlib.error) as exc:
        print(exc, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
