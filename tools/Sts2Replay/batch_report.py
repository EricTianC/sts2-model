"""Aggregate batch evidence, ordered coverage gaps and divergence clusters."""

from __future__ import annotations

from collections import Counter
from collections.abc import Iterable
from typing import Any

if __package__:
    from . import batch_coverage, batch_evidence
else:
    import batch_coverage
    import batch_evidence

Record = dict[str, Any]


def coverage_sizes(layer: Record) -> Record:
    """Count distinct items in batch sets or a campaign's item -> hit count maps."""
    sizes = {k: len(layer.get(k, ())) for k in batch_coverage.OBSERVED_BUCKETS}
    cards = set(layer.get("cards_played_base", ()))
    cards.update(layer.get("cards_played_upgraded", ()))
    sizes["cards_played_any"] = len(cards)
    return sizes


def coverage_metrics(sizes: Record, catalog: Record) -> Record:
    """The catalog-relative metrics shared by batch reports and campaign dashboards."""
    def stat(done: int, total: int) -> Record:
        return {"covered": done, "total": total, "pct": round((done / total) * 100.0, 2) if total else 0.0}

    return {
        "cards_played_any": stat(sizes["cards_played_any"], len(catalog["cards"])),
        "cards_played_base": stat(sizes["cards_played_base"], len(catalog["cards"])),
        "cards_played_upgraded": stat(sizes["cards_played_upgraded"], len(catalog["cards"])),
        "potions_used": stat(sizes["potions_used"], len(catalog["potions"])),
        "relics_present": stat(sizes["relics_present"], len(catalog["relics"])),
        "relics_counter_changed": sizes["relics_counter_changed"],
        "powers_observed": stat(sizes["powers_observed"], len(catalog["powers"])),
        "monsters_encountered": stat(sizes["monsters_encountered"], len(catalog["monsters"])),
        "monster_moves_executed": sizes["monster_moves_executed"],
        "encounters_seen": stat(sizes["encounters_seen"], len(catalog["encounters"])),
        "boundary_flags": stat(sizes["boundary_flags"], len(batch_coverage.BOUNDARY_FLAGS)),
    }


def _coverage_report_section(
    results: Iterable[Record], catalog: Record, targets: Record, field: str,
) -> Record:
    agg: dict[str, set[str]] = {k: set() for k in batch_coverage.OBSERVED_BUCKETS}
    unplayed_counts: dict[str, int] = {}
    choice_total = 0
    for r in results:
        cov = r.get(field)
        if not isinstance(cov, dict):
            continue
        for k in agg:
            agg[k].update(cov.get(k) or [])
        for ut in cov.get("unplayed_targets") or []:
            unplayed_counts[ut] = unplayed_counts.get(ut, 0) + 1
        choice_total += int(cov.get("choice_steps_executed") or 0)

    return {
        "metrics": {
            **coverage_metrics(coverage_sizes(agg), catalog),
            "rng_streams_consumed": sorted(agg["rng_streams_consumed"]),
            "choice_steps_executed": choice_total,
        },
        "covered": {k: sorted(v) for k, v in agg.items()},
        "uncovered": {
            key: [item for item in items if item not in agg[key]]
            for key, items in targets.items()
        },
        "unplayed_targets": dict(sorted(unplayed_counts.items(), key=lambda kv: (-kv[1], kv[0]))),
    }


def build_coverage_report(results: list[Record], catalog: Record) -> Record:
    """Aggregate Oracle, reached-prefix, and verified-prefix semantic coverage and uncovered gaps."""
    cards = sorted(catalog["cards"])
    targets = {
        "cards_played_base": cards,
        "cards_played_upgraded": cards,
        "potions_used": sorted(catalog["potions"]),
        "relics_present": sorted(catalog["relics"]),
        "powers_observed": sorted(catalog["powers"]),
        "monsters_encountered": sorted(catalog["monsters"]),
        "encounters_seen": sorted(catalog["encounters"]),
        "boundary_flags": batch_coverage.BOUNDARY_FLAGS,
    }
    oracle = _coverage_report_section(results, catalog, targets, "coverage")
    reached = _coverage_report_section(results, catalog, targets, "reached_coverage")
    verified = _coverage_report_section(results, catalog, targets, "verified_coverage")
    accepted = _coverage_report_section(
        (r for r in results if batch_evidence.trusted(r)), catalog, targets, "verified_coverage",
    )
    return {
        "schema": "sts2.semantic-coverage.v1",
        **oracle,
        "tiers": {
            "reached": reached,
            "verified": verified,
            "trusted": accepted,
        },
    }


def build_summary(
    all_results: list[Record],
    coverage_report: Record,
    *,
    valid_count: int,
    effective_workers: int,
    keep_traces: str,
    elapsed_sec: float,
    oracle_caps: Record | None,
    verifier: Record | None,
) -> Record:
    """Count evidence once per row and cluster only trusted failures and Oracle errors."""
    evidence_counts: Counter[str] = Counter()
    trusted_counts: Counter[str] = Counter()
    status_counts: dict[str, int] = {}
    stop_reason_counts: dict[str, int] = {}
    clusters: dict[str, Record] = {}
    total_frames = 0
    matched_frames = 0
    for r in all_results:
        st = r["status"]
        status_counts[st] = status_counts.get(st, 0) + 1
        reason = r["stop_reason"]
        stop_reason_counts[reason] = stop_reason_counts.get(reason, 0) + 1
        total_frames += int(r.get("frames_total") or 0)
        matched_frames += int(r.get("frames_matched") or 0)
        sig = r.get("signature")
        label = batch_evidence.evidence_label(r)
        evidence_counts[label] += 1
        if label == "TRUSTED":
            trusted_counts[st] += 1
        if sig and (label == "TRUSTED" or st == "ORACLE_ERROR"):
            c = clusters.get(sig)
            if c is None:
                clusters[sig] = {
                    "signature": sig,
                    "status": st,
                    "count": 1,
                    "example_ids": [r["id"]],
                    "example_diff_json": r.get("diff_json_path"),
                    "example_trace": r.get("trace_path"),
                    "sample_error": r.get("error"),
                }
            else:
                c["count"] += 1
                if len(c["example_ids"]) < 8:
                    c["example_ids"].append(r["id"])

    sorted_clusters = sorted(clusters.values(), key=lambda x: (-x["count"], x["signature"]))

    oracle_summary = None
    if oracle_caps is not None:
        rt = oracle_caps.get("runtime") or {}
        pl = oracle_caps.get("patch_ledger") or {}
        oracle_summary = {
            "oracle_kind": oracle_caps.get("oracle_kind"),
            "oracle_version": oracle_caps.get("oracle_version"),
            "game_version": rt.get("game_version"),
            "game_commit": rt.get("game_commit"),
            "assembly_sha256": rt.get("assembly_sha256"),
            "patch_ledger_hash": pl.get("hash"),
            "behaviour_patch_count": pl.get("behaviour_count"),
            "failed_harmony_patches": oracle_caps.get("failed_harmony_patches"),
        }

    return {
        "schema": "sts2.batch-oracle-summary.v1",
        "oracle": oracle_summary,
        "verifier": verifier,
        "workers": effective_workers,
        "keep_traces": keep_traces,
        "total_scenarios": len(all_results),
        "valid_scenarios": valid_count,
        "elapsed_sec": elapsed_sec,
        "throughput_scenarios_per_sec": round(valid_count / elapsed_sec, 2) if elapsed_sec > 0 else 0.0,
        "status_counts": status_counts,
        "evidence_counts": dict(evidence_counts),
        "trusted_status_counts": dict(trusted_counts),
        "stop_reason_counts": stop_reason_counts,
        "frames_matched": matched_frames,
        "frames_total": total_frames,
        "checkpoint_match_pct": round((matched_frames / total_frames) * 100.0, 2) if total_frames > 0 else 0.0,
        "coverage_summary": {
            k: v for k, v in coverage_report["metrics"].items()
            if k != "rng_streams_consumed"
        },
        "divergence_clusters": sorted_clusters,
    }
