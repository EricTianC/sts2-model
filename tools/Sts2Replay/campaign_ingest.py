"""Ingest one batch into campaign coverage, corpus, generator scores and triage state."""

from __future__ import annotations

import hashlib
import json
import shutil
from collections import Counter
from pathlib import Path
from typing import Any

if __package__:
    from . import batch_coverage, batch_evidence, campaign_store, omp_shards, repair, scenario_spec
else:
    import batch_coverage
    import batch_evidence
    import campaign_store
    import omp_shards
    import repair
    import scenario_spec

Record = dict[str, Any]


def _spec_digest(spec: Record) -> str:
    return hashlib.sha256(json.dumps(spec, sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest()


def _load_existing_spec_digests(specs_jsonl: Path) -> set[str]:
    digests: set[str] = set()
    if not specs_jsonl.exists():
        return digests
    for line in specs_jsonl.read_text(encoding="utf-8").splitlines():
        s = line.strip()
        if not s:
            continue
        try:
            digests.add(_spec_digest(json.loads(s)))
        except json.JSONDecodeError:
            continue
    return digests


def ingest_batch(
    campaign_dir: Path,
    batch_out_dir: Path,
    *,
    round_label: str | None = None,
    skip_version_check: bool = False,
    catalog: Record | None = None,
) -> Record:
    """Ingest a batch_oracle output directory into persistent campaign state with real-time trace filtering."""
    campaign_store.finish_ingest(campaign_dir)
    cat = catalog or scenario_spec.load_catalog()
    meta_path = campaign_dir / "campaign.json"
    obs_path = campaign_dir / "state" / "observed.json"
    sig_path = campaign_dir / "state" / "signatures.json"
    gen_path = campaign_dir / "state" / "generators.json"
    specs_jsonl = campaign_dir / "corpus" / "specs.jsonl"

    meta = campaign_store.read_json(meta_path)
    obs = campaign_store.read_json(obs_path)
    sig_doc = campaign_store.read_json(sig_path)
    sigs: dict[str, Record] = sig_doc.setdefault("signatures", {})
    gen_doc = campaign_store.read_json(gen_path)
    gens: dict[str, Record] = gen_doc.setdefault("generators", {})

    summary = campaign_store.read_json(batch_out_dir / "summary.json")
    if not skip_version_check:
        campaign_store.assert_identity_match(meta["oracle"], summary.get("oracle"))

    results_path = batch_out_dir / "results.jsonl"
    batch_id = campaign_store.digest(results_path)
    for prior in meta["rounds"]:
        previous_id = prior.get("batch_id")
        if not previous_id:
            previous_id = prior["batch_id"] = campaign_store.digest(repair.historical_results(campaign_dir, prior))
        if previous_id == batch_id:
            return {**prior, "already_ingested": True}
        if prior["round_label"] == round_label:
            raise ValueError(f"Round label already used: {round_label}")

    rows = [json.loads(line) for line in results_path.read_text(encoding="utf-8").splitlines() if line.strip()]
    if not rows or Counter(r["status"] for r in rows) != summary["status_counts"]:
        raise ValueError("Missing or inconsistent batch results")
    stops = Counter(r.get("stop_reason", "unknown") for r in rows)
    if "stop_reason_counts" in summary and stops != summary["stop_reason_counts"]:
        raise ValueError("Inconsistent batch stop reasons")
    round_num = int(meta["round_count"]) + 1
    rlabel = round_label or f"round_{round_num:04d}"
    campaign_store.validate_round_label(meta, rlabel)
    campaign_store.sync_triage_report_status(campaign_dir, sigs)
    samples = []
    verified_novel = 0

    buckets: dict[str, dict[str, int]] = obs["buckets"]
    for b in batch_coverage.OBSERVED_BUCKETS:
        buckets.setdefault(b, {})
    totals: dict[str, int] = obs["totals"]
    unplayed: dict[str, Record] = obs.setdefault("unplayed_targets", {})

    existing_digests = _load_existing_spec_digests(specs_jsonl)
    new_specs: list[Record] = []
    traces_dst_dir = campaign_dir / "corpus" / "traces"
    traces_dst_dir.mkdir(parents=True, exist_ok=True)

    novel_scenarios = 0
    traces_kept = 0
    new_open_sigs: list[str] = []
    reopened_sigs: list[str] = []
    updated_clusters: dict[str, Record | None] = {}

    status_to_total_key = {
        "MATCH": "match",
        "DIVERGED": "diverged",
        "UNSUPPORTED": "unsupported",
        "INCOMPLETE": "incomplete",
        "ORACLE_ERROR": "oracle_error",
        "LEAN_TIMEOUT": "lean_timeout",
        "INVALID_SCENARIO": "invalid",
    }

    for r in rows:
        st = r.get("status", "ORACLE_ERROR")
        totals["scenarios"] = totals.get("scenarios", 0) + 1
        tk = status_to_total_key.get(st, "oracle_error")
        totals[tk] = totals.get(tk, 0) + 1
        trusted = batch_evidence.trusted(r)
        if trusted:
            totals["trusted"] = totals.get("trusted", 0) + 1
            if st == "MATCH":
                totals["trusted_match"] = totals.get("trusted_match", 0) + 1
        totals["frames_matched"] = totals.get("frames_matched", 0) + int(r.get("frames_matched") or 0)
        totals["frames_total"] = totals.get("frames_total", 0) + int(r.get("frames_total") or 0)

        cov = r.get("coverage") if isinstance(r.get("coverage"), dict) else {}
        totals["choice_steps"] = totals.get("choice_steps", 0) + int(cov.get("choice_steps_executed") or 0)

        oracle_new = campaign_store.merge_coverage(buckets, cov)
        reached_new = campaign_store.merge_coverage(obs.setdefault("reached", {}), r.get("reached_coverage") or {})
        campaign_store.merge_coverage(obs.setdefault("verified", {}), r.get("verified_coverage") or {})
        verified_new = trusted and campaign_store.merge_coverage(obs.setdefault("trusted", {}), r.get("verified_coverage") or {})
        verified_novel += int(verified_new)
        is_novel = trusted and (oracle_new or reached_new or verified_new)
        novel_scenarios += int(is_novel)

        # A quarantined capture cannot remove an outstanding exploration target.
        if not trusted:
            cov = {}
        for executed_item in (
            set(cov.get("cards_played_base") or [])
            | set(cov.get("cards_played_upgraded") or [])
            | set(cov.get("potions_used") or [])
        ):
            unplayed.pop(executed_item, None)
        for ut in cov.get("unplayed_targets") or []:
            if (
                ut not in buckets["cards_played_base"]
                and ut not in buckets["cards_played_upgraded"]
                and ut not in buckets["potions_used"]
            ):
                rec_u = unplayed.get(ut)
                if rec_u is None:
                    unplayed[ut] = {"attempts": 1, "example_spec": r.get("id")}
                else:
                    rec_u["attempts"] = int(rec_u.get("attempts", 0)) + 1

        # Update generator scoreboard if spec came from a registered plugin.
        gname = r.get("generator")
        if isinstance(gname, str) and gname in gens:
            g = gens[gname]
            g["runs"] = int(g.get("runs", 0)) + 1
            if trusted:
                g["valid"] = int(g.get("valid", 0)) + 1
            if is_novel:
                g["novel_hits"] = int(g.get("novel_hits", 0)) + 1
            if trusted and st in ("DIVERGED", "UNSUPPORTED"):
                g["diverged_hits"] = int(g.get("diverged_hits", 0)) + 1
            if verified_new:
                g["verified_hits"] = g.get("verified_hits", 0) + 1
            if trusted and st == "DIVERGED" and campaign_store.sig_id_for(r["signature"]) not in sigs:
                g["new_signatures"] = g.get("new_signatures", 0) + 1
            g["last_round"] = rlabel

        spec_obj = r.get("spec")
        if isinstance(spec_obj, dict):
            d = _spec_digest(spec_obj)
            if d not in existing_digests:
                existing_digests.add(d)
                new_specs.append(spec_obj)

        # Keep quarantined recordings even when the differential matched.
        kept_rel_trace: str | None = None
        src_trace_rel = r.get("trace_path")
        should_keep = not trusted or st in repair.FAILURES or st == "INCOMPLETE" or is_novel or bool(r.get("red_team"))
        if should_keep and src_trace_rel:
            src_trace = batch_out_dir / src_trace_rel
            if src_trace.is_file():
                dst_name = f"{rlabel}__{r['id']}.sts2rec"
                dst_trace = traces_dst_dir / dst_name
                shutil.copy2(src_trace, dst_trace)
                kept_rel_trace = str(dst_trace.relative_to(campaign_dir))
                traces_kept += 1

        if kept_rel_trace or st in repair.FAILURES:
            sample = repair.sample(r, kept_rel_trace)
            if trusted and kept_rel_trace:
                sample["trace_sha256"] = campaign_store.digest(campaign_dir / kept_rel_trace)
            samples.append(sample)
        sig = r.get("signature")
        if sig and ((trusted and st in repair.FAILURES) or st == "ORACLE_ERROR"):
            sid = campaign_store.sig_id_for(sig)
            diff_obj: Record | None = None
            src_diff_rel = r.get("diff_json_path")
            if src_diff_rel and (batch_out_dir / src_diff_rel).is_file():
                diff_obj = campaign_store.read_json(batch_out_dir / src_diff_rel)

            rec = sigs.get(sid)
            if rec is None:
                rec = {
                    "sig_id": sid,
                    "signature": sig,
                    "status": "OPEN",
                    "kind": st,
                    "hit_count": 1,
                    "first_round": rlabel,
                    "last_round": rlabel,
                    "example_ids": [r["id"]],
                    "trace_path": kept_rel_trace,
                    "report_path": None,
                    "sample_error": r.get("error"),
                    "first_divergence": r.get("first_divergence"),
                }
                sigs[sid] = rec
                new_open_sigs.append(sid)
                updated_clusters[sid] = diff_obj
            else:
                rec["hit_count"] = int(rec.get("hit_count", 0)) + 1
                rec["last_round"] = rlabel
                if r["id"] not in rec["example_ids"] and len(rec["example_ids"]) < 8:
                    rec["example_ids"].append(r["id"])
                if not rec.get("trace_path") and kept_rel_trace:
                    rec["trace_path"] = kept_rel_trace
                if rec.get("status") == "FIXED":
                    repair.reopen(rec)
                    if kept_rel_trace:
                        rec["trace_path"] = kept_rel_trace
                    reopened_sigs.append(sid)
                    updated_clusters[sid] = diff_obj
                elif sid not in updated_clusters and diff_obj is not None and not (campaign_dir / "triage" / "clusters" / f"{sid}.json").exists():
                    updated_clusters[sid] = diff_obj
                if rec["status"] == "TRIAGED":
                    repair.reopen(rec)
                repair.sync_report(campaign_dir, rec)

    if new_specs:
        with open(specs_jsonl, "a", encoding="utf-8") as fh:
            for s in new_specs:
                fh.write(json.dumps(s, ensure_ascii=False) + "\n")

    if updated_clusters:
        ref_ids: set[str] = set()
        for d_obj in updated_clusters.values():
            cov = (d_obj or {}).get("coverage") or {}
            for k in ("cards_played_base", "cards_played_upgraded", "potions_used", "relics_present", "powers_observed", "monsters_encountered"):
                ref_ids.update(cov.get(k) or [])
        lean_hints = omp_shards.index_lean_content_hints(scenario_spec.ROOT, target_ids=ref_ids) if ref_ids else {}
        for sid, d_obj in updated_clusters.items():
            campaign_store.write_cluster_bundle(campaign_dir, sigs[sid], d_obj, cat, lean_hints)

    index = f"state/samples/{rlabel}.json"
    campaign_store.write_json(campaign_dir / index, samples)
    round_summary = {
        "round_label": rlabel,
        "batch_id": batch_id,
        "sample_index": index,
        "verifier": summary.get("verifier"),
        "oracle": summary.get("oracle"),
        "novel_verified_scenarios": verified_novel,
        "ingested_at_utc": campaign_store.utc_now(),
        "source_batch_dir": str(batch_out_dir),
        "scenarios": len(rows),
        "novel_scenarios": novel_scenarios,
        "traces_kept": traces_kept,
        "new_specs_added": len(new_specs),
        "new_open_signatures": new_open_sigs,
        "reopened_signatures": reopened_sigs,
        "status_counts": summary.get("status_counts") or {},
        "stop_reason_counts": dict(stops),
        "evidence_counts": dict(Counter(batch_evidence.evidence_label(r) for r in rows)),
    }
    meta["round_count"] = round_num
    meta.setdefault("rounds", []).append(round_summary)

    campaign_store.publish_ingest(
        campaign_dir, observed=obs, signatures=sig_doc, generators=gen_doc, meta=meta,
    )
    return round_summary
