"""Persistent version-locked fuzzing campaign manager for Sts2HeadlessOracle + Lean differential runs.

State footprint inside <campaign_dir>:
  - campaign.json          (game version + assembly_sha256 + patch_ledger_hash lock + round log)
  - state/observed.json    (bounded <150 KB: catalog execution counts, monster moves, 15 boundary flags, unplayed_targets)
  - state/signatures.json  (OPEN -> TRIAGED -> FIXED divergence ledger)
  - state/generators.json  (per-plugin scoreboard: runs, valid, novel_hits, diverged_hits)
  - generators/            (verified LLM-authored gen_*.py plugins)
  - corpus/specs.jsonl     (append-only deduplicated ScenarioSpecs)
  - corpus/traces/         (filtered at ingest: only DIVERGED / UNSUPPORTED / INCOMPLETE / novel / red_team traces)
  - triage/{clusters,prompts,reports}/
"""

from __future__ import annotations

import argparse
import json
from collections import Counter
from pathlib import Path
from typing import Any

if __package__:
    from . import (
        batch_coverage,
        batch_report,
        campaign_generators,
        campaign_ingest,
        campaign_recheck,
        campaign_store,
        campaign_tasks,
        repair,
        scenario_spec,
    )
else:
    import batch_coverage
    import batch_report
    import campaign_generators
    import campaign_ingest
    import campaign_recheck
    import campaign_store
    import campaign_tasks
    import repair
    import scenario_spec

Record = dict[str, Any]


def repair_status(campaign_dir: Path) -> Record:
    sigs = campaign_store.read_json(campaign_dir / "state" / "signatures.json")["signatures"]
    campaign_store.sync_triage_report_status(campaign_dir, sigs)
    groups = repair.samples(campaign_dir, campaign_store.read_json(campaign_dir / "campaign.json"), sigs)
    items = []
    for sid, rec in sorted(sigs.items(), key=lambda pair: -pair[1]["hit_count"]):
        cases = groups[rec["signature"]]
        missing = sum(not c["trace_path"] or not (campaign_dir / c["trace_path"]).is_file() for c in cases)
        quarantined = sum(not repair.has_evidence(campaign_dir, c) for c in cases
                          if c["trace_path"] and (campaign_dir / c["trace_path"]).is_file())
        layer = rec.get("layer")
        if rec["kind"] in repair.FAILURES and (missing or quarantined):
            route = "recapture"
        elif rec["status"] == "FIXED":
            route = "closed"
        elif layer in repair.MODEL_LAYERS:
            route = "design_review" if layer == "structural_gap" else "lean_review"
        else:
            route = layer or {"ORACLE_ERROR": "oracle", "LEAN_TIMEOUT": "timeout"}.get(rec["kind"], "triage")
        items.append({"sig_id": sid, "signature": rec["signature"], "status": rec["status"],
                      "route": route, "layer": layer, "cause": rec.get("cause"), "report_error": rec.get("report_error"),
                      "task_id": rec.get("assignment", {}).get("task_id"), "review": rec.get("review"),
                      "report": rec.get("report_path"), "samples": len(cases), "quarantined": quarantined,
                      "missing": missing, "last_check": rec.get("last_check")})
    return {"schema": "sts2.repair-status.v1", "signatures": items}


def get_status(campaign_dir: Path, *, catalog: Record | None = None) -> Record:
    """Return a compact machine-readable campaign progress dashboard."""
    cat = catalog or scenario_spec.load_catalog()
    meta = campaign_store.read_json(campaign_dir / "campaign.json")
    obs = campaign_store.read_json(campaign_dir / "state" / "observed.json")
    sig_doc = campaign_store.read_json(campaign_dir / "state" / "signatures.json")
    sigs: dict[str, Record] = sig_doc.get("signatures") or {}
    if campaign_store.sync_triage_report_status(campaign_dir, sigs):
        campaign_store.write_json(campaign_dir / "state" / "signatures.json", sig_doc)
    gen_doc = campaign_store.read_json(campaign_dir / "state" / "generators.json")
    gens: dict[str, Record] = gen_doc.get("generators") or {}

    buckets = obs.get("buckets") or {}
    replay_path = campaign_dir / "state" / "replayed.json"
    replayed = campaign_store.read_json(replay_path) if replay_path.is_file() else None

    oracle_sizes = batch_report.coverage_sizes(buckets)

    sig_counts = {"OPEN": 0, "TRIAGED": 0, "FIXED": 0}
    for rec in sigs.values():
        st = rec.get("status", "OPEN")
        sig_counts[st] = sig_counts.get(st, 0) + 1

    traces_dir = campaign_dir / "corpus" / "traces"
    trace_files = list(traces_dir.glob("*.sts2rec")) if traces_dir.exists() else []
    traces_mb = round(sum(p.stat().st_size for p in trace_files) / (1024 * 1024), 2)

    stops = Counter()
    evidence = Counter()
    for rnd in meta["rounds"]:
        stops.update(rnd.get("stop_reason_counts", {}))
        evidence.update(rnd.get("evidence_counts", {}))
    # Older campaigns did not record why the Oracle stopped. In particular
    # their combat_finished flag cannot establish that CombatEnded fired.
    unreported = obs["totals"]["scenarios"] - stops.total()
    if unreported:
        stops["unknown"] += unreported

    if evidence.total() < obs["totals"]["scenarios"]:
        evidence["UNKNOWN"] += obs["totals"]["scenarios"] - evidence.total()
    return {
        "schema": "sts2.campaign-status.v1",
        "name": meta.get("name"),
        "oracle": meta.get("oracle"),
        "rounds": meta.get("round_count", 0),
        "totals": obs.get("totals"),
        "stop_reason_counts": dict(stops),
        "evidence_counts": dict(evidence),
        "coverage_counts": {
            "oracle": oracle_sizes,
            "reached": batch_report.coverage_sizes(obs.get("reached", {})),
            "verified": batch_report.coverage_sizes(obs.get("verified", {})),
            "trusted": batch_report.coverage_sizes(obs.get("trusted", {})),
        },
        "replayed": ({**replayed, "reached_coverage": batch_report.coverage_sizes(replayed["reached_coverage"]),
                      "verified_coverage": batch_report.coverage_sizes(replayed["verified_coverage"]),
                      "trusted_coverage": batch_report.coverage_sizes(replayed.get("trusted_coverage", {}))} if replayed else None),
        "coverage": {
            **batch_report.coverage_metrics(oracle_sizes, cat),
            "missing_boundary_flags": [f for f in batch_coverage.BOUNDARY_FLAGS if f not in buckets.get("boundary_flags", {})],
            "unplayed_targets_count": len(obs.get("unplayed_targets") or {}),
        },
        "signatures": {
            "counts": sig_counts,
            "top_open": [
                {"sig_id": r["sig_id"], "hits": r["hit_count"], "signature": r["signature"]}
                for r in sorted((x for x in sigs.values() if x.get("status") == "OPEN"), key=lambda x: (-x["hit_count"], x["sig_id"]))[:8]
            ],
        },
        "generators": {
            name: {
                "runs": g.get("runs", 0),
                "valid": g.get("valid", 0),
                "novel_hits": g.get("novel_hits", 0),
                "diverged_hits": g.get("diverged_hits", 0),
                "verified_hits": g.get("verified_hits", 0),
                "new_signatures": g.get("new_signatures", 0),
                "has_choose_action": g.get("has_choose_action", False),
            }
            for name, g in sorted(gens.items())
        },
        "corpus": {
            "traces_count": len(trace_files),
            "traces_mb": traces_mb,
        },
    }


def _format_pretty_status(st: Record) -> str:
    t = st["totals"]
    c = st["coverage"]
    o = st["oracle"]
    lines = [
        f"Campaign: {st['name']} | Rounds: {st['rounds']} | STS2 {o.get('game_version')} ({o.get('game_commit')})",
        f"Scenarios: {t['scenarios']} (MATCH={t['match']}, DIVERGED={t['diverged']}, UNSUPPORTED={t['unsupported']}, INCOMPLETE={t['incomplete']}, ORACLE_ERROR={t['oracle_error']}, LEAN_TIMEOUT={t.get('lean_timeout', 0)}, INVALID={t['invalid']}) | Frames: {t['frames_matched']}/{t['frames_total']}",
        "Oracle stops: " + (" ".join(f"{k}={v}" for k, v in sorted(st["stop_reason_counts"].items())) or "none"),
        f"Trusted MATCH={t.get('trusted_match', 0)} | Evidence: {st['evidence_counts']}",
        "Cards at ingest: " + " ".join(f"{name}={layer['cards_played_any']}" for name, layer in st["coverage_counts"].items()),
        f"Oracle: potions={c['potions_used']['covered']}/{c['potions_used']['total']} | powers={c['powers_observed']['covered']}/{c['powers_observed']['total']} | monsters={c['monsters_encountered']['covered']}/{c['monsters_encountered']['total']} (moves={c['monster_moves_executed']}) | relics_changed={c['relics_counter_changed']}",
        f"Boundaries: {c['boundary_flags']['covered']}/{c['boundary_flags']['total']} | Missing: {', '.join(c['missing_boundary_flags']) or 'none'} | Unplayed targets: {c['unplayed_targets_count']}",
        f"Signatures: OPEN={st['signatures']['counts']['OPEN']} TRIAGED={st['signatures']['counts']['TRIAGED']} FIXED={st['signatures']['counts']['FIXED']} | Traces: {st['corpus']['traces_count']} ({st['corpus']['traces_mb']} MB)",
        f"Generators ({len(st['generators'])}): " + (
            ", ".join(f"{k}(runs={v['runs']},novel={v['novel_hits']},div={v['diverged_hits']})" for k, v in st["generators"].items())
            or "none"
        ),
    ]
    if st["replayed"]:
        s = st["replayed"]
        lines.append(f"Retained replay through round {s['round_count']}: cards reached={s['reached_coverage']['cards_played_any']} verified={s['verified_coverage']['cards_played_any']}")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Persistent STS2 fuzzing & differential campaign manager.")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_init = sub.add_parser("init", help="Initialize a version-locked campaign directory")
    p_init.add_argument("--dir", type=Path, required=True)
    p_init.add_argument("--data-dir", default=None)
    p_init.add_argument("--offline-identity", type=Path, default=None)
    p_init.add_argument("--exist-ok", action="store_true")

    p_chk = sub.add_parser("check-generator", help="Verify a plugin (interface, 2x determinism, spec validity)")
    p_chk.add_argument("--dir", type=Path, required=True)
    p_chk.add_argument("plugin", type=Path)
    p_chk.add_argument("--install", action="store_true", help="Copy into <dir>/generators/ and register")
    p_chk.add_argument("--sample-n", type=int, default=5)

    p_run = sub.add_parser("run-generators", help="Run registered generator plugins and auto-ingest")
    p_run.add_argument("--dir", type=Path, required=True)
    p_run.add_argument("--gen", default=None, help="Run only one named generator")
    p_run.add_argument("--count", type=int, default=30)
    p_run.add_argument("--seed", type=int, default=20260401)
    p_run.add_argument("--workers", type=int, default=2)
    p_run.add_argument("--scenario-timeout", type=float, default=30.0)
    p_run.add_argument("--keep-traces", choices=("diverged", "diverged_and_novel", "all"), default="diverged_and_novel")
    p_run.add_argument("--data-dir", default=None)
    p_run.add_argument("--round-label", default=None)

    p_ing = sub.add_parser("ingest", help="Ingest a batch_oracle output directory into campaign state")
    p_ing.add_argument("--dir", type=Path, required=True)
    p_ing.add_argument("--batch-out", type=Path, required=True)
    p_ing.add_argument("--round-label", default=None)
    p_ing.add_argument("--skip-version-check", action="store_true")

    p_nxt = sub.add_parser("next-tasks", help="Emit OMP exploration, diagnosis or scoped repair prompts")
    p_nxt.add_argument("--dir", type=Path, required=True)
    p_nxt.add_argument("--mode", choices=("plugin", "red-team", "triage", "repair"), required=True)
    p_nxt.add_argument("--sig", action="append", default=[])
    p_nxt.add_argument("--allow-file", action="append", default=[])
    p_nxt.add_argument("--approve-structure", action="store_true", help="Controller approved the unified primitive")
    p_nxt.add_argument("--max-tasks", type=int, default=4)
    p_nxt.add_argument("--out-dir", type=Path, default=None)

    sub.add_parser("audit", help="Audit original requests and recordings without Lean or writes").add_argument("--dir", type=Path, required=True)
    p_rec = sub.add_parser("recheck", help="Replay cached failing traces against rebuilt sts2sim (zero .NET cost)")
    p_rec.add_argument("--dir", type=Path, required=True)
    targets = p_rec.add_mutually_exclusive_group()
    targets.add_argument("--sig", help="Recheck every sample of one signature")
    targets.add_argument("--all-traces", action="store_true", help="Also replay fixed, matched and incomplete recordings")
    p_rec.add_argument("--timeout", type=float, default=30.0)
    sub.add_parser("repair-status", help="Report sample availability and last verdicts").add_argument("--dir", type=Path, required=True)
    p_accept = sub.add_parser("accept-repair", help="Close a reviewed task after a fresh all-traces replay")
    p_accept.add_argument("--dir", type=Path, required=True)
    p_accept.add_argument("--review", type=Path, required=True, help="Controller's independent JSON review")

    p_st = sub.add_parser("status", help="Show campaign progress dashboard")
    p_st.add_argument("--dir", type=Path, required=True)
    p_st.add_argument("--pretty", action="store_true")

    args = parser.parse_args(argv)
    if args.cmd == "audit":
        print(json.dumps(campaign_recheck.audit_campaign(args.dir), ensure_ascii=False))
        return 0
    campaign_store.finish_ingest(args.dir)

    if args.cmd == "init":
        ident = campaign_store.read_json(args.offline_identity) if args.offline_identity else None
        out = campaign_store.init_campaign(args.dir, data_dir=args.data_dir, offline_identity=ident, exist_ok=args.exist_ok)
        print(json.dumps(out, indent=2, ensure_ascii=False))
        return 0

    if args.cmd == "check-generator":
        out = campaign_generators.check_and_register_generator(args.dir, args.plugin, install=args.install, sample_n=args.sample_n)
        print(json.dumps(out, indent=2, ensure_ascii=False))
        return 0 if out["ok"] else 1

    if args.cmd == "run-generators":
        out = campaign_generators.run_generators(
            args.dir,
            count=args.count,
            seed=args.seed,
            gen_name=args.gen,
            workers=args.workers,
            scenario_timeout_sec=args.scenario_timeout,
            keep_traces=args.keep_traces,
            data_dir=args.data_dir,
            round_label=args.round_label,
        )
        print(json.dumps(out, indent=2, ensure_ascii=False))
        errors = out["batch_summary"]["status_counts"]
        return 1 if errors.get("ORACLE_ERROR") or errors.get("LEAN_TIMEOUT") or out["generator_errors"] else 0

    if args.cmd == "ingest":
        out = campaign_ingest.ingest_batch(args.dir, args.batch_out, round_label=args.round_label, skip_version_check=args.skip_version_check)
        print(json.dumps(out, indent=2, ensure_ascii=False))
        return 0

    if args.cmd == "next-tasks":
        if args.mode == "repair":
            if args.out_dir:
                parser.error("repair writes only under tasks/repair")
            ledger = args.dir / "state/signatures.json"
            doc = campaign_store.read_json(ledger)
            sigs = doc["signatures"]
            campaign_store.sync_triage_report_status(args.dir, sigs)
            groups = repair.samples(args.dir, campaign_store.read_json(args.dir / "campaign.json"), sigs)
            try:
                out = repair.make_task(args.dir, sigs, groups, args.sig, args.allow_file,
                                       approve_structure=args.approve_structure)
                campaign_store.write_json(ledger, doc)
            except (OSError, ValueError) as exc:
                parser.error(str(exc))
        else:
            if args.sig or args.allow_file or args.approve_structure:
                parser.error("--sig, --allow-file and --approve-structure require --mode repair")
            out = campaign_tasks.generate_next_tasks(args.dir, mode=args.mode, max_tasks=args.max_tasks, out_dir=args.out_dir)
        print(json.dumps(out, indent=2, ensure_ascii=False))
        return 0

    if args.cmd == "recheck":
        out = campaign_recheck.recheck_signatures(args.dir, sig_filter=args.sig, all_traces=args.all_traces, timeout_sec=args.timeout)
        print(json.dumps(out, indent=2, ensure_ascii=False))
        return int(bool(out["still_failing"] or out["regressions"] or out["missing_traces"]
                        or any(r["verdict"] in ("CHANGED", "BLOCKED") for r in out["results"])))

    if args.cmd == "accept-repair":
        try:
            out = campaign_recheck.accept_repair(args.dir, campaign_store.read_json(args.review))
        except (OSError, ValueError, RuntimeError) as exc:
            parser.error(str(exc))
        print(json.dumps(out, indent=2, ensure_ascii=False))
        return 0

    if args.cmd == "repair-status":
        print(json.dumps(repair_status(args.dir), indent=2, ensure_ascii=False))
        return 0

    if args.cmd == "status":
        out = get_status(args.dir)
        print(_format_pretty_status(out) if args.pretty else json.dumps(out, indent=2, ensure_ascii=False))
        return 0

    return 2


if __name__ == "__main__":
    raise SystemExit(main())
