"""Coordinate validated, multi-process ScenarioSpec batches and publish their reports."""

from __future__ import annotations

import argparse
import concurrent.futures
import json
import os
import time
from pathlib import Path
from typing import Any

if __package__:
    from . import (
        batch_evidence,
        batch_report,
        batch_worker,
        differential,
        scenario_fuzz,
        scenario_spec,
    )
else:
    import batch_evidence
    import batch_report
    import batch_worker
    import differential
    import scenario_fuzz
    import scenario_spec

Record = dict[str, Any]


def _partition_specs(
    raw_specs: list[tuple[str, Any]], catalog: Record,
) -> tuple[list[Record], list[Record]]:
    valid_specs: list[Record] = []
    seen_ids: set[str] = set()
    invalid_results: list[Record] = []

    def reject(origin: str, sid: str, reason: str, error: str) -> None:
        invalid_results.append({
            "id": sid,
            "origin": origin,
            "status": "INVALID_SCENARIO",
            "signature": f"INVALID_SCENARIO:{reason}",
            "error": error,
            "stop_reason": "invalid_scenario",
        })

    for origin, obj in raw_specs:
        if isinstance(obj, dict) and "_parse_error" in obj:
            reject(origin, f"parse_error_{len(invalid_results)}", "json_parse_error", obj["_parse_error"])
            continue
        ok, errs, norm = scenario_spec.validate_scenario_spec(obj, catalog)
        if not ok or norm is None:
            sid = str(obj.get("id")) if isinstance(obj, dict) and obj.get("id") else f"invalid_{len(invalid_results)}"
            reject(origin, sid, "schema_or_catalog", "; ".join(errs))
            continue
        if norm["id"] in seen_ids:
            reject(origin, norm["id"], "duplicate_id", f"duplicate scenario id '{norm['id']}'")
            continue
        seen_ids.add(norm["id"])
        valid_specs.append(norm)
    return valid_specs, invalid_results


def _prune_redundant_matches(exec_results: list[Record], out_dir: Path) -> None:
    """Judge novelty in input order; untrusted rows neither contribute nor get pruned."""
    novelty_keys = (
        "cards_played_base",
        "cards_played_upgraded",
        "potions_used",
        "relics_counter_changed",
        "powers_observed",
        "monsters_encountered",
        "monster_moves_executed",
        "boundary_flags",
    )
    seen_cov: dict[str, dict[str, set[str]]] = {
        tier: {k: set() for k in novelty_keys}
        for tier in ("coverage", "reached_coverage", "verified_coverage")
    }
    for r in exec_results:
        if not batch_evidence.trusted(r):
            r["novel_coverage"] = False
            continue
        novel = False
        for tier, seen in seen_cov.items():
            cov = r.get(tier)
            if not isinstance(cov, dict):
                continue
            for k, bucket in seen.items():
                prior = len(bucket)
                bucket.update(cov.get(k) or ())
                if len(bucket) != prior:
                    novel = True
        r["novel_coverage"] = novel
        if r["status"] == "MATCH" and not novel and not r.get("red_team") and r.get("trace_path"):
            tp = out_dir / r["trace_path"]
            tp.unlink(missing_ok=True)
            r["trace_path"] = None


def run_batch(
    raw_specs: list[tuple[str, Any]],
    *,
    out_dir: Path,
    workers: int = 2,
    keep_traces: str = "diverged",
    data_dir: str | None = None,
    catalog: Record | None = None,
    scenario_timeout_sec: float | None = 30.0,
) -> tuple[Record, Record]:
    """Validate, execute in parallel, diff, deduplicate divergences, and emit summary + coverage reports."""
    t_start = time.monotonic()
    cat = catalog or scenario_spec.load_catalog()
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "traces").mkdir(parents=True, exist_ok=True)
    (out_dir / "divergences").mkdir(parents=True, exist_ok=True)

    valid_specs, invalid_results = _partition_specs(raw_specs, cat)
    effective_workers = max(1, min(workers, len(valid_specs))) if valid_specs else 1
    chunks: list[list[Record]] = [[] for _ in range(effective_workers)]
    for idx, spec in enumerate(valid_specs):
        chunks[idx % effective_workers].append(spec)

    tasks = [
        {
            "worker_id": wid,
            "specs": chunk,
            "out_dir": str(out_dir),
            "data_dir": data_dir,
            "keep_traces": keep_traces,
            "scenario_timeout_sec": scenario_timeout_sec,
        }
        for wid, chunk in enumerate(chunks)
        if chunk
    ]

    oracle_caps: Record | None = None
    exec_results: list[Record] = []

    if len(tasks) == 1:
        wres = batch_worker.run_chunk(tasks[0])
        oracle_caps = wres["oracle_capabilities"]
        exec_results.extend(wres["results"])
    elif len(tasks) > 1:
        with concurrent.futures.ProcessPoolExecutor(max_workers=len(tasks)) as pool:
            futs = [pool.submit(batch_worker.run_chunk, t) for t in tasks]
            for fut in concurrent.futures.as_completed(futs):
                wres = fut.result()
                if oracle_caps is None and wres["oracle_capabilities"] is not None:
                    oracle_caps = wres["oracle_capabilities"]
                exec_results.extend(wres["results"])

    # Preserve deterministic input order by spec id.
    id_order = {s["id"]: i for i, s in enumerate(valid_specs)}
    exec_results.sort(key=lambda r: id_order.get(r["id"], 10**9))

    if keep_traces == "diverged_and_novel":
        _prune_redundant_matches(exec_results, out_dir)

    all_results = exec_results + invalid_results
    elapsed_sec = round(time.monotonic() - t_start, 3)
    coverage_report = batch_report.build_coverage_report(exec_results, cat)
    summary = batch_report.build_summary(
        all_results, coverage_report, valid_count=len(valid_specs), effective_workers=effective_workers,
        keep_traces=keep_traces, elapsed_sec=elapsed_sec, oracle_caps=oracle_caps,
        verifier=differential.verifier_identity() if valid_specs else None,
    )

    with open(out_dir / "results.jsonl", "w", encoding="utf-8") as fh:
        for r in all_results:
            fh.write(json.dumps(r, ensure_ascii=False) + "\n")
    (out_dir / "summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    (out_dir / "coverage_report.json").write_text(
        json.dumps(coverage_report, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    return summary, coverage_report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Multi-process HeadlessOracle batch ScenarioSpec runner and zero-LLM structured fuzzer."
    )
    src = parser.add_mutually_exclusive_group(required=True)
    src.add_argument("--specs", type=Path, help="Path to ScenarioSpec .json, .jsonl, or directory")
    src.add_argument("--fuzz", type=int, metavar="COUNT", help="Generate and run COUNT deterministic fuzz scenarios")
    parser.add_argument("--fuzz-seed", type=int, default=20260401, help="Seed for structured fuzzer")
    parser.add_argument("--coverage-in", type=Path, default=None, help="Prior coverage_report.json to prioritize uncovered gaps")
    parser.add_argument("--natural-ratio", type=float, default=0.25, help="Fraction of natural_run scenarios in fuzz mode")
    parser.add_argument("--workers", type=int, default=min(2, os.cpu_count() or 2), help="Parallel oracle+Lean worker processes (increase on >=16GB hosts)")
    parser.add_argument(
        "--keep-traces",
        choices=("diverged", "diverged_and_novel", "all"),
        default="diverged",
        help="Trace retention policy",
    )
    parser.add_argument("--out-dir", type=Path, required=True, help="Output directory for summary, coverage, traces, divergences")
    parser.add_argument("--data-dir", default=None, help="Optional STS2 data dir containing sts2.dll")
    parser.add_argument("--scenario-timeout", type=float, default=30.0, help="Per-scenario wall-clock timeout in seconds")
    args = parser.parse_args(argv)

    catalog = scenario_spec.load_catalog()
    if args.specs is not None:
        raw_specs = scenario_spec.load_specs_from_path(args.specs)
    else:
        prior_cov = json.loads(args.coverage_in.read_text(encoding="utf-8")) if args.coverage_in else None
        specs = scenario_fuzz.generate_fuzz_specs(
            catalog,
            count=args.fuzz,
            fuzz_seed=args.fuzz_seed,
            coverage_report=prior_cov,
            natural_ratio=args.natural_ratio,
        )
        args.out_dir.mkdir(parents=True, exist_ok=True)
        with open(args.out_dir / "generated_specs.jsonl", "w", encoding="utf-8") as fh:
            for s in specs:
                fh.write(json.dumps(s, ensure_ascii=False) + "\n")
        raw_specs = [(f"fuzz:{s['id']}", s) for s in specs]

    summary, _ = run_batch(
        raw_specs,
        out_dir=args.out_dir,
        workers=args.workers,
        keep_traces=args.keep_traces,
        data_dir=args.data_dir,
        catalog=catalog,
        scenario_timeout_sec=args.scenario_timeout,
    )
    print(json.dumps(summary, indent=2, ensure_ascii=False))
    failing = ("ORACLE_ERROR", "LEAN_TIMEOUT")
    return int(bool(summary["evidence_counts"].get("INVALID") or any(summary["status_counts"].get(st, 0) for st in failing)))


if __name__ == "__main__":
    raise SystemExit(main())
