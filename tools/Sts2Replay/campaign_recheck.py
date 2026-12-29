"""Audit original recordings, recheck signature evidence and accept reviewed repairs."""

from __future__ import annotations

import json
from collections import Counter
from contextlib import ExitStack
from pathlib import Path
from typing import Any

if __package__:
    from . import (
        batch_coverage,
        batch_evidence,
        campaign_store,
        differential,
        replay_worker,
        oracle_audit,
        repair,
        scenario_spec,
    )
else:
    import batch_coverage
    import batch_evidence
    import campaign_store
    import differential
    import replay_worker
    import oracle_audit
    import repair
    import scenario_spec

Record = dict[str, Any]


def audit_campaign(root: Path) -> Record:
    """Read original requests and recordings; never edit the campaign or invoke Lean."""
    results = []
    for entry in campaign_store.read_json(root / "campaign.json")["rounds"]:
        source = repair.historical_results(root, entry)
        with source.open(encoding="utf-8") as stream:
            for line in stream:
                if not line.strip():
                    continue
                row = json.loads(line)
                trace = root / "corpus/traces" / f"{entry['round_label']}__{row['id']}.sts2rec"
                if not trace.is_file() and row.get("trace_path"):
                    trace = source.parent / row["trace_path"]
                audit = (oracle_audit.audit_trace(trace, row.get("spec"))
                         if trace.is_file() else None)
                results.append({"round": entry["round_label"], "id": row["id"], "status": row["status"],
                                "evidence": batch_evidence.evidence_label({"audit": audit, "stop_reason": row.get("stop_reason")}),
                                "audit": audit})
    return {"schema": "sts2.campaign-audit.v1", "evidence_counts": dict(Counter(r["evidence"] for r in results)),
            "trusted_status_counts": dict(Counter(r["status"] for r in results if r["evidence"] == "TRUSTED")),
            "results": results}


def _replay_one(path: Path, run_lean: Any, layers: Record | None, *, trusted: bool = False) -> Record:
    report, _ = differential.analyze_with_worker(path, 1, run_lean)
    status = batch_evidence.classify_status(report)
    frames = report["frames"]
    if layers is not None:
        coverage = batch_coverage.trace_coverage_layers(path, report)
        for name in ("reached_coverage", "verified_coverage"):
            campaign_store.merge_coverage(layers[name], coverage[name])
        if trusted:
            campaign_store.merge_coverage(layers["trusted_coverage"], coverage["verified_coverage"])
    first = report.get("first_divergence")
    return {
        "status": status, "error": report.get("error"),
        "signature": batch_evidence.divergence_signature(status, report, report.get("error")),
        "matched_seqs": {f["seq"] for f in frames if not f["differences"]},
        "first_divergence": ({"seq": first["seq"], "label": first["label"],
                              "differences": first["differences"][:12]} if first else None),
    }


def recheck_signatures(
    campaign_dir: Path,
    *,
    sig_filter: str | None = None,
    all_traces: bool = False,
    timeout_sec: float = 30.0,
    catalog: Record | None = None,
) -> Record:
    """Compare each recording once, independently adjudicating every failure it witnessed."""
    meta = campaign_store.read_json(campaign_dir / "campaign.json")
    sig_path = campaign_dir / "state" / "signatures.json"
    sig_doc = campaign_store.read_json(sig_path)
    sigs = sig_doc["signatures"]
    campaign_store.sync_triage_report_status(campaign_dir, sigs)
    groups = repair.samples(campaign_dir, meta, sigs)
    if sig_filter and (all_traces or sig_filter not in sigs or sigs[sig_filter]["kind"] not in repair.FAILURES):
        raise ValueError(f"Expected one replayable signature: {sig_filter}")
    cases: dict[str, list[tuple[str, Record]]] = {}
    for sid, rec in sigs.items():
        if rec["kind"] not in repair.FAILURES or (sig_filter and sid != sig_filter):
            continue
        if rec["status"] == "FIXED" and not (all_traces or sig_filter):
            continue
        for case in groups[rec["signature"]]:
            cases.setdefault(case["trace_path"], []).append((sid, case))
    if all_traces:
        for case in groups.get("", []):
            cases.setdefault(case["trace_path"], []).append(("", case))

    verifier = differential.verifier_identity()
    layers = {k: {} for k in ("reached_coverage", "verified_coverage", "trusted_coverage")} if all_traces else None
    counts: dict[str, Counter] = {}
    results, missing, unmasked, regressions = [], [], [], []
    checked = 0
    discovered: dict[str, list[tuple[Record, Record]]] = {}
    with ExitStack() as stack:
        run_lean = None
        for rel, witnesses in cases.items():
            trusted = False
            if not rel or not (campaign_dir / rel).is_file():
                missing.extend(sid or c["id"] for sid, c in witnesses)
                result = {"status": "MISSING", "signature": None, "error": "missing recording"}
            else:
                checked += 1
                if run_lean is None:
                    run_lean = stack.enter_context(replay_worker.driver(timeout_sec=timeout_sec))
                try:
                    trusted = all(repair.has_evidence(campaign_dir, c) for _, c in witnesses)
                    result = _replay_one(campaign_dir / rel, run_lean, layers, trusted=trusted)
                except (OSError, ValueError, RuntimeError, EOFError) as exc:
                    stack.close()
                    run_lean = None
                    result = {"status": "LEAN_TIMEOUT" if isinstance(exc, TimeoutError) else "READ_ERROR",
                              "signature": None, "error": str(exc)}
            signature = result["signature"]
            new_sid = campaign_store.sig_id_for(signature) if signature and result["status"] in repair.FAILURES else None
            if trusted and new_sid and not any(sid == new_sid for sid, _ in witnesses):
                discovered.setdefault(new_sid, []).append((witnesses[0][1], result))
            for sid, case in witnesses:
                verdict = repair.verdict(case, result)
                if sid:
                    counts.setdefault(sid, Counter())[verdict if trusted else "QUARANTINED"] += 1
                if verdict == "UNMASKED":
                    unmasked.append({"old_sig_id": sid, "new_sig_id": new_sid, "new_signature": signature,
                                     "trace_path": rel})
                was_fixed = sid and sigs[sid]["status"] == "FIXED"
                if ((was_fixed and (not trusted or verdict != "VERIFIED")) or
                        (case["status"] == "MATCH" and (verdict != "VERIFIED" or
                                                       (batch_evidence.trusted(case) and not trusted)))):
                    regressions.append(rel)
                results.append({"sig_id": sid or None, "id": case["id"], "trace_path": rel,
                                "trusted": trusted,
                                "was": case["status"], "now": result["status"], "verdict": verdict,
                                "old_seq": case["seq"], "new_seq": (result.get("first_divergence") or {}).get("seq"),
                                "new_signature": signature, "error": result["error"]})

    stamp = campaign_store.utc_now()
    for sid, findings in discovered.items():
        case, result = findings[0]
        rec = sigs.setdefault(sid, {
            "sig_id": sid, "signature": result["signature"], "kind": result["status"], "status": "OPEN",
            "first_round": "recheck", "last_round": "recheck", "hit_count": 0, "example_ids": [],
            "trace_path": case["trace_path"], "report_path": None, "sample_error": result["error"],
            "first_divergence": result["first_divergence"],
        })
        known = {c["trace_path"] for c in groups.get(rec["signature"], [])}
        for case, result in findings:
            if case["trace_path"] in known:
                continue
            updated = {**case, "signature": rec["signature"], "status": rec["kind"],
                       "seq": (result["first_divergence"] or {}).get("seq")}
            rec.setdefault("discovered_samples", []).append(updated)
            rec["hit_count"] += 1
            if len(rec["example_ids"]) < 8:
                rec["example_ids"].append(case["id"])
        if rec["status"] == "FIXED":
            regressions.extend(case["trace_path"] for case, _ in findings)
        if rec["status"] == "FIXED" or rec["hit_count"] != len(known):
            repair.reopen(rec)
            repair.sync_report(campaign_dir, rec)
        if catalog is None:
            catalog = scenario_spec.load_catalog()
        campaign_store.write_cluster_bundle(campaign_dir, rec, None, catalog, {})

    verified = []
    for sid, verdicts in counts.items():
        rec = sigs[sid]
        if verdicts == {"VERIFIED": rec["hit_count"]} and sid not in discovered:
            verified.append(sid)
        elif rec["status"] == "FIXED":
            repair.reopen(rec)
            repair.sync_report(campaign_dir, rec)
        rec["last_check"] = {"at": stamp, "verifier": verifier, "counts": dict(verdicts)}
    out = {
        "schema": "sts2.campaign-recheck.v3", "at": stamp, "verifier": verifier, "oracle": meta["oracle"],
        "checked": checked, "all_traces": all_traces, "round_count": meta["round_count"],
        "trusted_matches": sum(r["trusted"] and r["now"] == "MATCH" for r in results),
        "verified": verified, "still_failing": sorted(counts.keys() - set(verified)),
        "unmasked": unmasked, "missing_traces": missing, "regressions": list(dict.fromkeys(regressions)),
        "verdicts": dict(Counter(r["verdict"] for r in results)), "results": results,
    }
    if layers is not None:
        snapshot = {"at": stamp, "verifier": verifier, "round_count": meta["round_count"], **layers}
        campaign_store.write_json(campaign_dir / "state" / "replayed.json", snapshot)
    campaign_store.write_json(campaign_dir / "state" / "last_recheck.json", out)
    campaign_store.write_json(sig_path, sig_doc)
    return out


def accept_repair(root: Path, review: Record) -> Record:
    meta = campaign_store.read_json(root / "campaign.json")
    replay = campaign_store.read_json(root / "state/last_recheck.json")
    if (replay.get("round_count") != meta["round_count"] or replay["oracle"] != meta["oracle"]
            or replay["verifier"] != differential.verifier_identity()):
        raise ValueError("Campaign or verifier changed; rerun recheck --all-traces")
    path = root / "state/signatures.json"
    doc = campaign_store.read_json(path)
    sigs = doc["signatures"]
    campaign_store.sync_triage_report_status(root, sigs)
    groups = repair.samples(root, meta, sigs)
    selected = repair.validate_review(root, sigs, groups, review, replay)
    stamp = campaign_store.utc_now()
    for sid in selected:
        sigs[sid].update(status="FIXED", fixed_at_utc=stamp, review=review)
    campaign_store.write_json(path, doc)
    return {"fixed": selected, "task_id": review["task_id"], "at": stamp}
