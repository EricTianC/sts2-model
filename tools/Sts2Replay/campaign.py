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
import datetime as dt
import hashlib
import json
import random
import shutil
import sys
from collections import Counter
from contextlib import ExitStack
from pathlib import Path
from typing import Any

if __package__:
    from . import batch_oracle, differential, headless, omp_shards, plugin_loader, repair
else:
    import batch_oracle
    import differential
    import headless
    import omp_shards
    import plugin_loader
    import repair

ROOT = batch_oracle.ROOT
Record = dict[str, Any]

OBSERVED_BUCKETS: tuple[str, ...] = (
    "cards_played_base",
    "cards_played_upgraded",
    "potions_used",
    "relics_present",
    "relics_counter_changed",
    "powers_observed",
    "monsters_encountered",
    "monster_moves_executed",
    "encounters_seen",
    "rng_streams_consumed",
    "boundary_flags",
)

NOVELTY_BUCKETS: tuple[str, ...] = (
    "cards_played_base",
    "cards_played_upgraded",
    "potions_used",
    "relics_counter_changed",
    "powers_observed",
    "monsters_encountered",
    "monster_moves_executed",
    "encounters_seen",
    "boundary_flags",
)

HIGH_RISK_HOOKS: tuple[str, ...] = (
    "ModifyDamageAdditive",
    "ModifyDamageMultiplicative",
    "ModifyHpLostAfterOsty",
    "ModifyBlockAdditive",
    "ModifyBlockMultiplicative",
    "ModifyCardPlayCount",
    "ModifyEnergyCostInCombat",
    "AfterCardDiscarded",
    "AfterCardExhausted",
    "AfterCardPlayed",
    "AfterDeath",
    "ShouldDie",
    "BeforeDamageReceived",
    "AfterDamageReceived",
    "BeforeSideTurnStart",
    "AfterSideTurnStart",
    "BeforeTurnEnd",
)

RED_TEAM_TARGETS: tuple[dict[str, Any], ...] = (
    {
        "slug": "damage_and_death_pipeline",
        "title": "Damage, Block, Lethal & Death Prevention",
        "csharp": [
            "reference/sts2/MegaCrit.Sts2.Core.Commands/CreatureCmd.cs",
            "reference/sts2/MegaCrit.Sts2.Core.Commands.Builders/AttackCommand.cs",
        ],
        "lean": [
            "Sts2Model/Command/CreatureCmd.lean",
            "Sts2Model/Command/AttackCommand.lean",
        ],
        "focus": "0/negative damage, multi-hit lethal mid-sequence, block_broken boundary, Osty interception & player-death Osty cleanup, Fairy/Lizard Tail ShouldDie death prevention, unblockable/unpowered ValueProp isolation.",
    },
    {
        "slug": "power_stacking_and_ticks",
        "title": "Power Application, Negative Amounts, Artifact & Duration Ticks",
        "csharp": [
            "reference/sts2/MegaCrit.Sts2.Core.Commands/PowerCmd.cs",
            "reference/sts2/MegaCrit.Sts2.Core.Models/PowerModel.cs",
        ],
        "lean": [
            "Sts2Model/Command/PowerCmd.lean",
            "Sts2Model/Model/Power.lean",
        ],
        "focus": "Artifact vs multi-debuff / zero-amount / negative Strength/Dexterity/Focus, SkipNextDurationTick on freshly applied vs stacked powers, Poison tick order vs death, power removal at 0 vs AllowNegative.",
    },
    {
        "slug": "card_piles_choices_and_costs",
        "title": "Card Piles, 10-Card Hand Overflow, Choices & Cost Modifiers",
        "csharp": [
            "reference/sts2/MegaCrit.Sts2.Core.Commands/CardCmd.cs",
            "reference/sts2/MegaCrit.Sts2.Core.Entities.Cards/CardEnergyCost.cs",
            "reference/sts2/MegaCrit.Sts2.Core.Hooks/Hook.cs",
        ],
        "lean": [
            "Sts2Model/Command/CardCmd.lean",
            "Sts2Model/Model/Cost.lean",
            "Sts2Model/Combat/CardExec.lean",
        ],
        "focus": "10-card hand overflow on draw/generation, empty draw+discard reshuffle, X-cost / negative cost early return, temporary cost modifiers, mid-action choice pause/resume & skip (min_select=0), exhaust/discard triggers.",
    },
    {
        "slug": "turn_loop_and_hook_order",
        "title": "Turn Transitions, Extra Turns, Retain/Ethereal & Hook Snapshot Order",
        "csharp": [
            "reference/sts2/MegaCrit.Sts2.Core.Combat/CombatManager.cs",
            "reference/sts2/MegaCrit.Sts2.Core.Hooks/Hook.cs",
        ],
        "lean": [
            "Sts2Model/Combat/TurnLoop.lean",
            "Sts2Model/Hook/Pipeline.lean",
            "Sts2Model/Combat/EffectM.lean",
        ],
        "focus": "Turn-end discard vs Retain/Ethereal/Burn/Regret, listener removal/addition mid-hook snapshot, multi-relic trigger ordering, monster spawn-this-turn skip, multi-turn 5+ escalation.",
    },
    {
        "slug": "character_mechanics_edge_cases",
        "title": "Orbs, Osty/Doom, Stars/Forge & Fool Arrows",
        "csharp": [
            "reference/sts2/MegaCrit.Sts2.Core.Commands/OrbCmd.cs",
            "reference/sts2/MegaCrit.Sts2.Core.Commands/OstyCmd.cs",
            "reference/sts2/MegaCrit.Sts2.Core.Commands/PlayerCmd.cs",
        ],
        "lean": [
            "Sts2Model/Mechanics/Orbs.lean",
            "Sts2Model/Mechanics/Necrobinder.lean",
            "Sts2Model/Mechanics/Regent.lean",
            "Sts2Model/Mechanics/Fool.lean",
        ],
        "focus": "0 orb slots channel/evoke, Dark orb passive accumulation + evoke, Osty summon/death/revive + Doom lethal execution, Star cost X / Forge / Sovereign Blade, Arrow reload/shot exhaustion.",
    },
)


def _utc_now() -> str:
    return dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def _write_json(path: Path, obj: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(obj, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    tmp.replace(path)


def _read_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def _finish_ingest(root: Path) -> None:
    """Single-writer journal: finish a partially published round before consuming it."""
    journal = root / "state" / "pending_ingest.json"
    if journal.is_file():
        for name, data in _read_json(journal).items():
            _write_json(root / name, data)
        journal.unlink()


def _digest(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def _merge_coverage(buckets: Record, coverage: Record) -> bool:
    novel = False
    for key in OBSERVED_BUCKETS:
        counts = buckets.setdefault(key, {})
        for item in coverage.get(key, ()):
            if key in NOVELTY_BUCKETS and item not in counts:
                novel = True
            counts[item] = counts.get(item, 0) + 1
    return novel


def sig_id_for(signature: str) -> str:
    return "sig_" + hashlib.sha256(signature.encode("utf-8")).hexdigest()[:10]


def _spec_digest(spec: Record) -> str:
    return hashlib.sha256(json.dumps(spec, sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest()


def _empty_observed() -> Record:
    return {
        "schema": "sts2.campaign-observed.v1",
        "totals": {
            "scenarios": 0,
            "match": 0,
            "diverged": 0,
            "unsupported": 0,
            "incomplete": 0,
            "oracle_error": 0,
            "invalid": 0,
            "frames_matched": 0,
            "frames_total": 0,
            "choice_steps": 0,
        },
        "buckets": {k: {} for k in OBSERVED_BUCKETS},
        "unplayed_targets": {},
    }


def _extract_oracle_identity(caps: Record) -> Record:
    rt = caps.get("runtime") or {}
    pl = caps.get("patch_ledger") or {}
    return {
        "oracle_kind": caps.get("oracle_kind"),
        "oracle_version": caps.get("oracle_version"),
        "game_version": rt.get("game_version") or caps.get("game_version"),
        "game_commit": rt.get("game_commit") or caps.get("game_commit"),
        "assembly_sha256": rt.get("assembly_sha256") or caps.get("assembly_sha256"),
        "patch_ledger_hash": pl.get("hash") or caps.get("patch_ledger_hash"),
    }


def init_campaign(
    campaign_dir: Path,
    *,
    data_dir: str | None = None,
    offline_identity: Record | None = None,
    exist_ok: bool = False,
) -> Record:
    """Initialize a persistent version-locked campaign directory."""
    _finish_ingest(campaign_dir)
    meta_path = campaign_dir / "campaign.json"
    if offline_identity is not None:
        identity = _extract_oracle_identity(offline_identity)
    else:
        with headless.HeadlessOracleClient(data_dir=data_dir) as client:
            identity = _extract_oracle_identity(client.describe_capabilities())

    if meta_path.exists():
        existing = _read_json(meta_path)
        if not exist_ok:
            raise FileExistsError(f"Campaign already exists at {campaign_dir} (pass --exist-ok to verify)")
        _assert_identity_match(existing["oracle"], identity)
        return existing

    for sub in ("state", "generators", "corpus/traces", "triage/clusters", "triage/prompts", "triage/reports", "tasks", "rounds"):
        (campaign_dir / sub).mkdir(parents=True, exist_ok=True)

    meta: Record = {
        "schema": "sts2.campaign.v1",
        "name": campaign_dir.name,
        "created_at_utc": _utc_now(),
        "oracle": identity,
        "round_count": 0,
        "rounds": [],
    }
    _write_json(meta_path, meta)
    _write_json(campaign_dir / "state" / "observed.json", _empty_observed())
    _write_json(campaign_dir / "state" / "signatures.json", {"schema": "sts2.campaign-signatures.v1", "signatures": {}})
    _write_json(campaign_dir / "state" / "generators.json", {"schema": "sts2.campaign-generators.v1", "generators": {}})
    (campaign_dir / "corpus" / "specs.jsonl").touch()
    return meta


def _assert_identity_match(expected: Record, actual: Record | None) -> None:
    for key in ("assembly_sha256", "patch_ledger_hash", "game_version"):
        exp_val = expected.get(key)
        act_val = (actual or {}).get(key)
        if not exp_val or exp_val != act_val:
            raise ValueError(
                f"Campaign version lock mismatch on '{key}': campaign={exp_val!r} vs batch={act_val!r}"
            )


def _sync_triage_report_status(campaign_dir: Path, sigs: dict[str, Record]) -> int:
    return sum(repair.sync_report(campaign_dir, rec) for rec in sigs.values())


def check_and_register_generator(
    campaign_dir: Path,
    plugin_path: Path,
    *,
    install: bool = False,
    sample_n: int = 5,
    catalog: Record | None = None,
) -> Record:
    """Verify a plugin via plugin_loader and optionally install + register it in state/generators.json."""
    cat = catalog or batch_oracle.load_catalog()
    report = plugin_loader.verify_plugin(plugin_path, cat, sample_n=sample_n)
    if not report["ok"]:
        return report

    if install:
        gens_dir = campaign_dir / "generators"
        gens_dir.mkdir(parents=True, exist_ok=True)
        src = plugin_path.resolve()
        dst = (gens_dir / src.name).resolve()
        if src != dst:
            shutil.copy2(src, dst)
        gen_state_path = campaign_dir / "state" / "generators.json"
        gen_doc = _read_json(gen_state_path)
        gens = gen_doc.setdefault("generators", {})
        name = report["name"]
        prev = gens.get(name) or {}
        gens[name] = {
            "name": name,
            "path": str(dst.relative_to(campaign_dir.resolve())),
            "sha256": report["sha256"],
            "rationale": report["rationale"],
            "has_choose_action": report["has_choose_action"],
            "enabled": prev.get("enabled", True),
            "runs": int(prev.get("runs", 0)),
            "valid": int(prev.get("valid", 0)),
            "novel_hits": int(prev.get("novel_hits", 0)),
            "diverged_hits": int(prev.get("diverged_hits", 0)),
            "new_signatures": int(prev.get("new_signatures", 0)),
            "verified_hits": int(prev.get("verified_hits", 0)),
            "last_round": prev.get("last_round"),
        }
        _write_json(gen_state_path, gen_doc)
        report["installed_path"] = str(dst)
        report["registered"] = True
    return report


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


def _write_cluster_bundle(
    campaign_dir: Path,
    sig_rec: Record,
    diff_obj: Record | None,
    catalog: Record,
    lean_hints: dict[str, list[str]],
) -> None:
    all_defs: dict[str, Record] = {}
    for b in ("cards", "relics", "potions", "powers", "monsters"):
        all_defs.update(catalog[b])

    cov = (diff_obj or {}).get("coverage") or {}
    involved = sorted(
        set(cov.get("cards_played_base") or [])
        | set(cov.get("cards_played_upgraded") or [])
        | set(cov.get("potions_used") or [])
        | set(cov.get("relics_present") or [])
        | set(cov.get("powers_observed") or [])
        | set(cov.get("monsters_encountered") or [])
    )
    source_refs = [
        {
            "id": item_id,
            "kind": all_defs[item_id]["kind"],
            "csharp_source": all_defs[item_id]["source"],
            "lean_hints": lean_hints.get(item_id, []),
        }
        for item_id in involved
        if item_id in all_defs
    ]
    trace_rel = sig_rec.get("trace_path")
    repro_cmd = repair.repro(campaign_dir / trace_rel) if trace_rel else None
    bundle = {
        "schema": "sts2.campaign-cluster.v1",
        "sig_id": sig_rec["sig_id"],
        "signature": sig_rec["signature"],
        "status": sig_rec["status"],
        "hit_count": sig_rec["hit_count"],
        "example_ids": sig_rec["example_ids"],
        "trace_path": trace_rel,
        "repro_command": repro_cmd,
        "representative_spec": (diff_obj or {}).get("spec"),
        "error": sig_rec.get("sample_error"),
        "first_divergence": sig_rec.get("first_divergence"),
        "source_references": source_refs,
    }
    _write_json(campaign_dir / "triage" / "clusters" / f"{sig_rec['sig_id']}.json", bundle)


def ingest_batch(
    campaign_dir: Path,
    batch_out_dir: Path,
    *,
    round_label: str | None = None,
    skip_version_check: bool = False,
    catalog: Record | None = None,
) -> Record:
    """Ingest a batch_oracle output directory into persistent campaign state with real-time trace filtering."""
    _finish_ingest(campaign_dir)
    cat = catalog or batch_oracle.load_catalog()
    meta_path = campaign_dir / "campaign.json"
    obs_path = campaign_dir / "state" / "observed.json"
    sig_path = campaign_dir / "state" / "signatures.json"
    gen_path = campaign_dir / "state" / "generators.json"
    specs_jsonl = campaign_dir / "corpus" / "specs.jsonl"

    meta = _read_json(meta_path)
    obs = _read_json(obs_path)
    sig_doc = _read_json(sig_path)
    sigs: dict[str, Record] = sig_doc.setdefault("signatures", {})
    gen_doc = _read_json(gen_path)
    gens: dict[str, Record] = gen_doc.setdefault("generators", {})

    summary = _read_json(batch_out_dir / "summary.json")
    if not skip_version_check:
        _assert_identity_match(meta["oracle"], summary.get("oracle"))

    results_path = batch_out_dir / "results.jsonl"
    batch_id = _digest(results_path)
    for prior in meta["rounds"]:
        previous_id = prior.get("batch_id")
        if not previous_id:
            previous_id = prior["batch_id"] = _digest(repair.historical_results(campaign_dir, prior))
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
    if Path(rlabel).name != rlabel or rlabel == ".." or any(prior["round_label"] == rlabel for prior in meta["rounds"]):
        raise ValueError(f"Invalid or reused round label: {rlabel}")
    _sync_triage_report_status(campaign_dir, sigs)
    samples = []
    verified_novel = 0

    buckets: dict[str, dict[str, int]] = obs["buckets"]
    for b in OBSERVED_BUCKETS:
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
        trusted = batch_oracle.trusted(r)
        if trusted:
            totals["trusted"] = totals.get("trusted", 0) + 1
            if st == "MATCH":
                totals["trusted_match"] = totals.get("trusted_match", 0) + 1
        totals["frames_matched"] = totals.get("frames_matched", 0) + int(r.get("frames_matched") or 0)
        totals["frames_total"] = totals.get("frames_total", 0) + int(r.get("frames_total") or 0)

        cov = r.get("coverage") if isinstance(r.get("coverage"), dict) else {}
        totals["choice_steps"] = totals.get("choice_steps", 0) + int(cov.get("choice_steps_executed") or 0)

        oracle_new = _merge_coverage(buckets, cov)
        reached_new = _merge_coverage(obs.setdefault("reached", {}), r.get("reached_coverage") or {})
        _merge_coverage(obs.setdefault("verified", {}), r.get("verified_coverage") or {})
        verified_new = trusted and _merge_coverage(obs.setdefault("trusted", {}), r.get("verified_coverage") or {})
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
            if trusted and st == "DIVERGED" and sig_id_for(r["signature"]) not in sigs:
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
                sample["trace_sha256"] = _digest(campaign_dir / kept_rel_trace)
            samples.append(sample)
        sig = r.get("signature")
        if sig and ((trusted and st in repair.FAILURES) or st == "ORACLE_ERROR"):
            sid = sig_id_for(sig)
            diff_obj: Record | None = None
            src_diff_rel = r.get("diff_json_path")
            if src_diff_rel and (batch_out_dir / src_diff_rel).is_file():
                diff_obj = _read_json(batch_out_dir / src_diff_rel)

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
        lean_hints = omp_shards.index_lean_content_hints(ROOT, target_ids=ref_ids) if ref_ids else {}
        for sid, d_obj in updated_clusters.items():
            _write_cluster_bundle(campaign_dir, sigs[sid], d_obj, cat, lean_hints)

    index = f"state/samples/{rlabel}.json"
    _write_json(campaign_dir / index, samples)
    round_summary = {
        "round_label": rlabel,
        "batch_id": batch_id,
        "sample_index": index,
        "verifier": summary.get("verifier"),
        "oracle": summary.get("oracle"),
        "novel_verified_scenarios": verified_novel,
        "ingested_at_utc": _utc_now(),
        "source_batch_dir": str(batch_out_dir),
        "scenarios": len(rows),
        "novel_scenarios": novel_scenarios,
        "traces_kept": traces_kept,
        "new_specs_added": len(new_specs),
        "new_open_signatures": new_open_sigs,
        "reopened_signatures": reopened_sigs,
        "status_counts": summary.get("status_counts") or {},
        "stop_reason_counts": dict(stops),
        "evidence_counts": dict(Counter(batch_oracle.evidence_label(r) for r in rows)),
    }
    meta["round_count"] = round_num
    meta.setdefault("rounds", []).append(round_summary)

    _write_json(campaign_dir / "state" / "pending_ingest.json", {
        "state/observed.json": obs, "state/signatures.json": sig_doc,
        "state/generators.json": gen_doc, "campaign.json": meta,
    })
    _finish_ingest(campaign_dir)
    return round_summary


def _allocate_counts(enabled_gens: list[Record], total_count: int) -> dict[str, int]:
    if not enabled_gens or total_count <= 0:
        return {}
    scores: list[tuple[str, float]] = []
    for g in enabled_gens:
        runs = int(g.get("runs", 0))
        novel = int(g.get("novel_hits", 0))
        score = (1.0 + novel + 2 * g.get("verified_hits", 0) + 3 * g.get("new_signatures", 0)) / (1.0 + runs)
        scores.append((g["name"], max(0.05, score)))

    alloc: dict[str, int] = {name: 0 for name, _ in scores}
    remaining = total_count
    if remaining >= len(scores):
        for name, _ in scores:
            alloc[name] = 1
            remaining -= 1
    if remaining > 0:
        total_w = sum(w for _, w in scores)
        raw = [(name, (w / total_w) * remaining) for name, w in scores]
        for name, val in raw:
            alloc[name] += int(val)
        leftover = total_count - sum(alloc.values())
        for name, _ in sorted(raw, key=lambda kv: (-(kv[1] - int(kv[1])), kv[0]))[:leftover]:
            alloc[name] += 1
    return {k: v for k, v in alloc.items() if v > 0}


def run_generators(
    campaign_dir: Path,
    *,
    count: int = 30,
    seed: int = 20260401,
    gen_name: str | None = None,
    workers: int = 2,
    scenario_timeout_sec: float = 30.0,
    keep_traces: str = "diverged_and_novel",
    data_dir: str | None = None,
    round_label: str | None = None,
    catalog: Record | None = None,
) -> Record:
    """Execute registered generator plugins through batch_oracle and automatically ingest results."""
    cat = catalog or batch_oracle.load_catalog()
    meta = _read_json(campaign_dir / "campaign.json")
    gen_doc = _read_json(campaign_dir / "state" / "generators.json")
    gens: dict[str, Record] = gen_doc.get("generators") or {}

    if gen_name is not None:
        if gen_name not in gens:
            raise KeyError(f"Generator '{gen_name}' is not registered in {campaign_dir / 'state/generators.json'}")
        alloc = {gen_name: count}
    else:
        enabled = [g for g in gens.values() if g.get("enabled", True)]
        if not enabled:
            raise RuntimeError(f"No enabled generators registered in {campaign_dir / 'state/generators.json'}")
        alloc = _allocate_counts(sorted(enabled, key=lambda x: x["name"]), count)

    rnum = int(meta.get("round_count", 0)) + 1
    rlabel = round_label or f"round_{rnum:04d}_gen"
    if Path(rlabel).name != rlabel or rlabel == ".." or any(r["round_label"] == rlabel for r in meta["rounds"]):
        raise ValueError(f"Invalid or reused round label: {rlabel}")
    batch_out = campaign_dir / "rounds" / rlabel / "batch_out"
    batch_out.mkdir(parents=True, exist_ok=True)

    raw_specs: list[tuple[str, Any]] = []
    seen_ids: set[str] = set()
    gen_errors: list[str] = []

    for gname, gcount in alloc.items():
        grec = gens[gname]
        gpath = (campaign_dir / grec["path"]).resolve()
        try:
            if _digest(gpath) != grec["sha256"]:
                raise ValueError("Plugin changed after registration; run check-generator --install")
            loaded = plugin_loader.load_plugin(gpath)
            g_seed = int.from_bytes(hashlib.sha256(f"{seed}|{gname}".encode("utf-8")).digest()[:8], "big")
            produced = loaded.generate(random.Random(g_seed), plugin_loader.make_catalog_view(cat), gcount)
        except Exception as exc:
            gen_errors.append(f"{gname}: {type(exc).__name__}: {exc}")
            continue
        if not isinstance(produced, list):
            gen_errors.append(f"{gname}: generate() returned non-list ({type(produced).__name__})")
            continue

        for idx, item in enumerate(produced):
            if not isinstance(item, dict):
                raw_specs.append((f"{gname}[{idx}]", item))
                continue
            spec = dict(item)
            spec["generator"] = gname
            if loaded.choose_action is not None and "policy" not in spec:
                spec["policy"] = {"mode": "plugin", "plugin": str(gpath)}
            sid = str(spec.get("id") or f"{gname}_{seed}_{idx:03d}")
            if sid in seen_ids:
                sid = f"{sid}_{rlabel}_{idx:02d}"
                spec["id"] = sid
            seen_ids.add(sid)
            raw_specs.append((f"gen:{gname}[{idx}]", spec))

    summary, _ = batch_oracle.run_batch(
        raw_specs,
        out_dir=batch_out,
        workers=workers,
        keep_traces=keep_traces,
        data_dir=data_dir,
        catalog=cat,
        scenario_timeout_sec=scenario_timeout_sec,
    )
    ingested = ingest_batch(campaign_dir, batch_out, round_label=rlabel, catalog=cat)
    return {
        "schema": "sts2.campaign-run-generators.v1",
        "round_label": rlabel,
        "allocation": alloc,
        "generator_errors": gen_errors,
        "batch_summary": summary,
        "ingested": ingested,
    }


def _build_hook_contention_groups(catalog: Record, observed_buckets: dict[str, dict[str, int]]) -> list[Record]:
    """Compute high-risk shared-hook item groups directly from model_behavior_inventory.json overrides."""
    groups: list[Record] = []
    for hook in HIGH_RISK_HOOKS:
        relics: list[str] = []
        powers: list[str] = []
        cards: list[str] = []
        for rid, d in sorted(catalog["relics"].items()):
            if any(o.get("name") == hook for o in d.get("overrides") or []):
                relics.append(rid)
        for pid, d in sorted(catalog["powers"].items()):
            if any(o.get("name") == hook for o in d.get("overrides") or []):
                powers.append(pid)
        for cid, d in sorted(catalog["cards"].items()):
            if not batch_oracle._card_is_multiplayer_only(d) and any(o.get("name") == hook for o in d.get("overrides") or []):
                cards.append(cid)
        if len(relics) + len(powers) + len(cards) < 2:
            continue
        uncov_r = [r for r in relics if r not in observed_buckets.get("relics_present", {})]
        uncov_p = [p for p in powers if p not in observed_buckets.get("powers_observed", {})]
        uncov_c = [c for c in cards if c not in observed_buckets.get("cards_played_base", {})]
        groups.append(
            {
                "hook": hook,
                "uncovered_score": len(uncov_r) + len(uncov_p) + len(uncov_c),
                "relics": (uncov_r or relics)[:8],
                "powers": (uncov_p or powers)[:8],
                "cards": (uncov_c or cards)[:8],
            }
        )
    groups.sort(key=lambda g: (-g["uncovered_score"], g["hook"]))
    return groups


def generate_next_tasks(
    campaign_dir: Path,
    *,
    mode: str,
    max_tasks: int = 4,
    out_dir: Path | None = None,
    catalog: Record | None = None,
) -> Record:
    """Generate focused OMP DeepSeek exploration or triage prompts."""
    cat = catalog or batch_oracle.load_catalog()
    obs = _read_json(campaign_dir / "state" / "observed.json")
    sig_doc = _read_json(campaign_dir / "state" / "signatures.json")
    sigs: dict[str, Record] = sig_doc.setdefault("signatures", {})
    flipped = _sync_triage_report_status(campaign_dir, sigs)
    if flipped:
        _write_json(campaign_dir / "state" / "signatures.json", sig_doc)

    buckets: dict[str, dict[str, int]] = obs["buckets"]
    unplayed: dict[str, Record] = obs.get("unplayed_targets") or {}

    if mode == "triage":
        target_dir = out_dir or (campaign_dir / "triage" / "prompts")
        target_dir.mkdir(parents=True, exist_ok=True)
        groups = repair.samples(campaign_dir, _read_json(campaign_dir / "campaign.json"), sigs)
        open_sigs = sorted(
            (r for r in sigs.values() if r.get("status") == "OPEN"),
            key=lambda r: (-int(r.get("hit_count", 0)), r["sig_id"]),
        )[:max_tasks]

        tasks: list[Record] = []
        for srec in open_sigs:
            sid = srec["sig_id"]
            cpath = campaign_dir / "triage" / "clusters" / f"{sid}.json"
            bundle = _read_json(cpath) if cpath.exists() else {}
            report_out = campaign_dir / "triage" / "reports" / f"{sid}.json"
            prompt_path = target_dir / f"{sid}.md"
            lines = [
                f"# 分歧归因任务：{sid}",
                "",
                f"- **Signature**: `{srec['signature']}`",
                f"- **Status**: `OPEN` (`hit_count={srec['hit_count']}`, examples: `{', '.join(srec.get('example_ids') or [])}`)",
                f"- **Repro**: `{repair.repro(campaign_dir / srec['trace_path']) if srec.get('trace_path') else 'N/A'}`",
                f"- **请将诊断报告写入**: `{report_out}`",
                "",
                "## 首个分歧（Observed = 真实 v0.115.0 `sts2.dll`，Predicted = Lean 模型）",
                "```json",
                json.dumps(srec.get("first_divergence") or {"error": srec.get("sample_error")}, indent=2, ensure_ascii=False),
                "```",
                "",
                "## 相关 C# 与 Lean 文件线索",
            ]
            for ref in (bundle.get("source_references") or [])[:20]:
                lh = ", ".join(f"`{p}`" for p in ref.get("lean_hints") or []) or "(按 ID 搜索)"
                lines.append(f"- `{ref['id']}` ({ref['kind']}): C# `{ref['csharp_source']}` | Lean {lh}")
            lines.extend(["", "## 全组样本：逐一核对，录像与报告只作证据"])
            for case in groups[srec["signature"]]:
                lines.append(f"- {case['id']} seq={case['seq']} {case['trace_path']}")
            if srec.get("report_error") and srec["report_error"] != "missing report":
                lines.append(f"上次报告被拒：{srec['report_error']}")
            lines.extend(repair.diagnosis_prompt(sid, srec["hit_count"], srec.get("revision", 0)))
            prompt_path.write_text("\n".join(lines), encoding="utf-8")
            tasks.append({"task_id": sid, "prompt_md": str(prompt_path), "expected_output": str(report_out), "hit_count": srec["hit_count"]})
        return {"schema": "sts2.campaign-tasks.v1", "mode": "triage", "tasks_created": len(tasks), "tasks": tasks}

    if mode == "red-team":
        target_dir = out_dir or (campaign_dir / "tasks" / "red_team")
        specs_out_dir = target_dir / "specs"
        target_dir.mkdir(parents=True, exist_ok=True)
        specs_out_dir.mkdir(parents=True, exist_ok=True)
        pending_rt = [
            (idx, tgt)
            for idx, tgt in enumerate(RED_TEAM_TARGETS, 1)
            if not (specs_out_dir / f"redteam_{idx:02d}_{tgt['slug']}.jsonl").exists()
        ]
        selected_pairs = (pending_rt or list(enumerate(RED_TEAM_TARGETS, 1)))[:max_tasks]
        tasks = []
        for idx, tgt in selected_pairs:
            tid = f"redteam_{idx:02d}_{tgt['slug']}"
            prompt_path = target_dir / f"{tid}.md"
            spec_out = specs_out_dir / f"{tid}.jsonl"
            lines = [
                f"# 红队语义审计任务：{tgt['title']} (`{tid}`)",
                "",
                "## 核心指令（请暂时忘掉覆盖率指标！）",
                "请像对抗性形式化验证审稿人一样，逐行对照下面的原版 C# 与 Lean 实现，寻找最容易出现细微语义偏差的极端边界条件。",
                "- **严禁**修改任何仓库源码（`Sts2Model/`、`Sts2Proofs/`、`tools/`）。",
                "- **严禁**猜测预期输出；预期结果由本地真实 `v0.115.0` `sts2.dll` 确定性产出。",
                "",
                "## 对照文件",
                "- 原版 C#：" + ", ".join(f"`{p}`" for p in tgt["csharp"]),
                "- Lean 模型：" + ", ".join(f"`{p}`" for p in tgt["lean"]),
                f"- 重点怀疑方向：{tgt['focus']}",
                "",
                "## 交付物",
                f"输出 **6–12 条** 精准手术刀式的 `sts2.scenario-spec.v1` JSONL 场景到 `{spec_out}`：",
                "- 每条必须带 `\"red_team\": true`、清晰的 `rationale`、`draw_order`、`prefer_entries` 与必要 `action_script`。",
                "- 优先构造多条件叠加的极端边界，而不是普通出牌。",
                "",
                "完成后主控将执行：",
                f"```bash\nuv run python -m tools.Sts2Replay.omp_shards --validate-specs {spec_out} --clean-out {target_dir}/validated_{tid}.jsonl\n```",
                "",
            ]
            prompt_path.write_text("\n".join(lines), encoding="utf-8")
            tasks.append({"task_id": tid, "prompt_md": str(prompt_path), "expected_output": str(spec_out)})
        return {"schema": "sts2.campaign-tasks.v1", "mode": "red-team", "tasks_created": len(tasks), "tasks": tasks}

    if mode == "plugin":
        # Only verified prefixes of audited captures close verification gaps.
        buckets = obs.get("trusted", {})
        snapshot = campaign_dir / "state" / "replayed.json"
        if snapshot.is_file():
            _merge_coverage(buckets, _read_json(snapshot).get("trusted_coverage", {}))
        target_dir = out_dir or (campaign_dir / "tasks" / "plugins")
        target_dir.mkdir(parents=True, exist_ok=True)

        zero_flags = [f for f in batch_oracle.BOUNDARY_FLAGS if f not in buckets.get("boundary_flags", {})]
        hook_groups = _build_hook_contention_groups(cat, buckets)
        uncov_cards = [
            cid for cid, d in sorted(cat["cards"].items())
            if cid not in buckets.get("cards_played_base", {})
            and not batch_oracle._card_is_multiplayer_only(d)
            and batch_oracle._card_has_on_play(d)
        ]
        uncov_potions = [p for p in sorted(cat["potions"].keys()) if p not in buckets.get("potions_used", {})]
        uncov_encounters = [e for e in sorted(cat["encounters"].keys()) if e not in buckets.get("encounters_seen", {})]
        top_unplayed = sorted(unplayed.items(), key=lambda kv: (-int(kv[1].get("attempts", 0)), kv[0]))[:15]

        task_blueprints: list[Record] = []
        if zero_flags:
            task_blueprints.append(
                {
                    "slug": "gen_boundary_stress",
                    "title": "边界状态强触发插件（含自定义 choose_action）",
                    "goal": f"专门构造并引导触发尚未覆盖的边界标记：{', '.join(zero_flags[:8])}",
                    "details": [
                        f"零覆盖边界标记：`{', '.join(zero_flags)}`",
                        "建议使用低血量 (`hp`/`max_hp`)、多抽牌/衍生牌、`SURVIVOR`/可选跳过选牌、高伤害怪物或 Osty/Fairy/Lizard Tail 等组合，并在 `choose_action` 中主动配合触发这些边界。",
                    ],
                }
            )
        if hook_groups:
            top_h = hook_groups[:3]
            task_blueprints.append(
                {
                    "slug": f"gen_hook_{top_h[0]['hook'].lower()}",
                    "title": f"同钩子竞争交互插件（{', '.join(g['hook'] for g in top_h)}）",
                    "goal": "将覆写相同核心 Hook 的多个遗物、能力与卡牌装进同一场战斗，测试触发顺序与乘加叠加。",
                    "details": [
                        f"- `{g['hook']}`: relics={g['relics'][:5]}, powers={g['powers'][:5]}, cards={g['cards'][:5]}"
                        for g in top_h
                    ],
                }
            )
        if top_unplayed:
            task_blueprints.append(
                {
                    "slug": "gen_unlock_unplayed",
                    "title": "顽固未打出目标解锁插件（基于 unplayed_targets 反馈）",
                    "goal": "针对之前放进 draw_order 却始终没能成功打出的卡牌/药水，阅读其 C# `CanPlay`/费用/前置条件，写专门的构筑 + `choose_action` 解锁执行。",
                    "details": [
                        "近期屡次未成功打出的条目：" + ", ".join(f"`{k}` ({v['attempts']}次)" for k, v in top_unplayed[:10]),
                    ],
                }
            )
        if uncov_cards or uncov_potions or uncov_encounters:
            task_blueprints.append(
                {
                    "slug": "gen_uncovered_slice",
                    "title": "未覆盖卡牌/药水/遭遇探索插件",
                    "goal": "优先探索未进入一致比较前缀的卡牌、药水与遭遇，避免重复已知首分歧。",
                    "details": [
                        f"- 未验证卡牌样本 ({len(uncov_cards)} 剩余): `{', '.join(uncov_cards[:20])}`",
                        f"- 未验证药水样本 ({len(uncov_potions)} 剩余): `{', '.join(uncov_potions[:15])}`",
                        f"- 未覆盖遭遇样本 ({len(uncov_encounters)} 剩余): `{', '.join(uncov_encounters[:15])}`",
                    ],
                }
            )

        selected_bp = task_blueprints[:max_tasks]
        tasks = []
        for bp in selected_bp:
            slug = bp["slug"]
            prompt_path = target_dir / f"{slug}.md"
            gen_out = campaign_dir / "generators" / f"{slug}.py"
            lines = [
                f"# 可编程 Fuzzer 插件编写任务：{bp['title']} (`{slug}`)",
                "",
                "## 目标",
                bp["goal"],
                "",
                "## 当前档案库缺口与反馈",
                *bp["details"],
                "",
                "## 插件接口规范（完整 Python 标准库可用，无沙箱限制）",
                f"请将插件写入 `{gen_out}`，必须实现：",
                "```python",
                f'GENERATOR_NAME = "{slug}"',
                'RATIONALE = "简述本插件专门探索的机制与边界"',
                "",
                "def generate(rng, catalog, n):",
                "    '''",
                "    rng: random.Random (必须只用传入的 rng，不要用全局 random，也不要依赖无序 set 迭代！)",
                "    catalog: dict with keys 'cards', 'relics', 'powers', 'potions', 'monsters', 'encounters'",
                "    n: int, 返回 n 条合法的 sts2.scenario-spec.v1 dict 列表",
                "    '''",
                "    ...",
                "",
                "# 可选：探索阶段的确定性策略（返回动作 dict 或 None 回退到 basic_combat）",
                "def choose_action(rng, obs, legal_actions, mem):",
                "    '''",
                "    legal_actions 元素示例:",
                "      {'kind': 'play_card', 'combat_card_index': ..., 'entry': ..., 'valid_targets': [...]}",
                "      {'kind': 'use_potion', 'slot': ..., 'entry': ..., 'valid_targets': [...]}",
                "      {'kind': 'answer_choice', 'choice': {'min_select': ..., 'max_select': ..., 'options': [...], 'is_combat_pile_choice': ...}}",
                "      {'kind': 'end_turn', 'turn_number': ...}",
                "    返回值示例: {'kind': 'play_card', 'combat_card_index': ..., 'target_id': ...} / {'kind': 'end_turn'} / {'kind': 'answer_choice', 'skip': True}",
                "    '''",
                "    return None",
                "```",
                "",
                "## 严格约束",
                "- **严禁**修改仓库源码；只写插件文件。",
                "- 保证 2× 确定性（只用传入 `rng`，对集合先 `sorted(...)`）。",
                "- `draw_order` 里的卡牌及 `upgraded` 必须在 `deck` 中存在足够份数；单人模式跳过带 `MultiplayerConstraint` 的卡。",
                "- `max_steps` 是战斗总硬上限（默认 80），不是探索步数。普通插件默认探索前 12 步或总步数一半（向上取整），取较小值；可显式设置 `explore_steps`。脚本优先，剩余步数由确定性策略争取终局。",
                "",
                "写完后校验并注册：",
                f"```bash\nuv run python -m tools.Sts2Replay.campaign check-generator --dir {campaign_dir} {gen_out} --install\n```",
                "",
            ]
            prompt_path.write_text("\n".join(lines), encoding="utf-8")
            tasks.append({"task_id": slug, "prompt_md": str(prompt_path), "expected_output": str(gen_out)})
        return {"schema": "sts2.campaign-tasks.v1", "mode": "plugin", "tasks_created": len(tasks), "tasks": tasks}

    raise ValueError(f"Unsupported task mode: {mode}")


def audit_campaign(root: Path) -> Record:
    """Read original requests and recordings; never edit the campaign or invoke Lean."""
    results = []
    for entry in _read_json(root / "campaign.json")["rounds"]:
        source = repair.historical_results(root, entry)
        with source.open(encoding="utf-8") as stream:
            for line in stream:
                if not line.strip():
                    continue
                row = json.loads(line)
                trace = root / "corpus/traces" / f"{entry['round_label']}__{row['id']}.sts2rec"
                if not trace.is_file() and row.get("trace_path"):
                    trace = source.parent / row["trace_path"]
                audit = (batch_oracle.oracle_audit.audit_trace(trace, row.get("spec"))
                         if trace.is_file() else None)
                results.append({"round": entry["round_label"], "id": row["id"], "status": row["status"],
                                "evidence": batch_oracle.evidence_label({"audit": audit, "stop_reason": row.get("stop_reason")}),
                                "audit": audit})
    return {"schema": "sts2.campaign-audit.v1", "evidence_counts": dict(Counter(r["evidence"] for r in results)),
            "trusted_status_counts": dict(Counter(r["status"] for r in results if r["evidence"] == "TRUSTED")),
            "results": results}


def _replay_one(path: Path, run_lean: Any, layers: Record | None, *, trusted: bool = False) -> Record:
    report, _ = differential._analyze(path, 1, run_lean)
    status = batch_oracle._classify_status(report)
    frames = report["frames"]
    if layers is not None:
        coverage = batch_oracle.trace_coverage_layers(path, report)
        for name in ("reached_coverage", "verified_coverage"):
            _merge_coverage(layers[name], coverage[name])
        if trusted:
            _merge_coverage(layers["trusted_coverage"], coverage["verified_coverage"])
    first = report.get("first_divergence")
    return {
        "status": status, "error": report.get("error"),
        "signature": batch_oracle.divergence_signature(status, report, report.get("error")),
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
    meta = _read_json(campaign_dir / "campaign.json")
    sig_path = campaign_dir / "state" / "signatures.json"
    sig_doc = _read_json(sig_path)
    sigs = sig_doc["signatures"]
    _sync_triage_report_status(campaign_dir, sigs)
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
                    run_lean = stack.enter_context(differential._driver(timeout_sec=timeout_sec))
                try:
                    trusted = all(repair.has_evidence(campaign_dir, c) for _, c in witnesses)
                    result = _replay_one(campaign_dir / rel, run_lean, layers, trusted=trusted)
                except (OSError, ValueError, RuntimeError, EOFError) as exc:
                    stack.close()
                    run_lean = None
                    result = {"status": "LEAN_TIMEOUT" if isinstance(exc, TimeoutError) else "READ_ERROR",
                              "signature": None, "error": str(exc)}
            signature = result["signature"]
            new_sid = sig_id_for(signature) if signature and result["status"] in repair.FAILURES else None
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
                                                       (batch_oracle.trusted(case) and not trusted)))):
                    regressions.append(rel)
                results.append({"sig_id": sid or None, "id": case["id"], "trace_path": rel,
                                "trusted": trusted,
                                "was": case["status"], "now": result["status"], "verdict": verdict,
                                "old_seq": case["seq"], "new_seq": (result.get("first_divergence") or {}).get("seq"),
                                "new_signature": signature, "error": result["error"]})

    stamp = _utc_now()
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
            catalog = batch_oracle.load_catalog()
        _write_cluster_bundle(campaign_dir, rec, None, catalog, {})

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
        _write_json(campaign_dir / "state" / "replayed.json", snapshot)
    _write_json(campaign_dir / "state" / "last_recheck.json", out)
    _write_json(sig_path, sig_doc)
    return out


def accept_repair(root: Path, review: Record) -> Record:
    meta = _read_json(root / "campaign.json")
    replay = _read_json(root / "state/last_recheck.json")
    if (replay.get("round_count") != meta["round_count"] or replay["oracle"] != meta["oracle"]
            or replay["verifier"] != differential.verifier_identity()):
        raise ValueError("Campaign or verifier changed; rerun recheck --all-traces")
    path = root / "state/signatures.json"
    doc = _read_json(path)
    sigs = doc["signatures"]
    _sync_triage_report_status(root, sigs)
    groups = repair.samples(root, meta, sigs)
    selected = repair.validate_review(root, sigs, groups, review, replay)
    stamp = _utc_now()
    for sid in selected:
        sigs[sid].update(status="FIXED", fixed_at_utc=stamp, review=review)
    _write_json(path, doc)
    return {"fixed": selected, "task_id": review["task_id"], "at": stamp}


def repair_status(campaign_dir: Path) -> Record:
    sigs = _read_json(campaign_dir / "state" / "signatures.json")["signatures"]
    _sync_triage_report_status(campaign_dir, sigs)
    groups = repair.samples(campaign_dir, _read_json(campaign_dir / "campaign.json"), sigs)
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
    cat = catalog or batch_oracle.load_catalog()
    meta = _read_json(campaign_dir / "campaign.json")
    obs = _read_json(campaign_dir / "state" / "observed.json")
    sig_doc = _read_json(campaign_dir / "state" / "signatures.json")
    sigs: dict[str, Record] = sig_doc.get("signatures") or {}
    if _sync_triage_report_status(campaign_dir, sigs):
        _write_json(campaign_dir / "state" / "signatures.json", sig_doc)
    gen_doc = _read_json(campaign_dir / "state" / "generators.json")
    gens: dict[str, Record] = gen_doc.get("generators") or {}

    buckets = obs.get("buckets") or {}
    replay_path = campaign_dir / "state" / "replayed.json"
    replayed = _read_json(replay_path) if replay_path.is_file() else None

    def sizes(layer: Record) -> Record:
        return {**{k: len(layer.get(k, {})) for k in OBSERVED_BUCKETS},
                "cards_played_any": len(set(layer.get("cards_played_base", {})) | set(layer.get("cards_played_upgraded", {})))}
    cards_any = set(buckets.get("cards_played_base", {})) | set(buckets.get("cards_played_upgraded", {}))

    def cov_stat(done: int, total: int) -> Record:
        return {"covered": done, "total": total, "pct": round((done / total) * 100.0, 2) if total else 0.0}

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
        "coverage_counts": {"oracle": sizes(buckets), "reached": sizes(obs.get("reached", {})),
                            "verified": sizes(obs.get("verified", {})), "trusted": sizes(obs.get("trusted", {}))},
        "replayed": ({**replayed, "reached_coverage": sizes(replayed["reached_coverage"]),
                      "verified_coverage": sizes(replayed["verified_coverage"]),
                      "trusted_coverage": sizes(replayed.get("trusted_coverage", {}))} if replayed else None),
        "coverage": {
            "cards_played_any": cov_stat(len(cards_any), len(cat["cards"])),
            "cards_played_base": cov_stat(len(buckets.get("cards_played_base", {})), len(cat["cards"])),
            "cards_played_upgraded": cov_stat(len(buckets.get("cards_played_upgraded", {})), len(cat["cards"])),
            "potions_used": cov_stat(len(buckets.get("potions_used", {})), len(cat["potions"])),
            "relics_present": cov_stat(len(buckets.get("relics_present", {})), len(cat["relics"])),
            "relics_counter_changed": len(buckets.get("relics_counter_changed", {})),
            "powers_observed": cov_stat(len(buckets.get("powers_observed", {})), len(cat["powers"])),
            "monsters_encountered": cov_stat(len(buckets.get("monsters_encountered", {})), len(cat["monsters"])),
            "monster_moves_executed": len(buckets.get("monster_moves_executed", {})),
            "encounters_seen": cov_stat(len(buckets.get("encounters_seen", {})), len(cat["encounters"])),
            "boundary_flags": cov_stat(len(buckets.get("boundary_flags", {})), len(batch_oracle.BOUNDARY_FLAGS)),
            "missing_boundary_flags": [f for f in batch_oracle.BOUNDARY_FLAGS if f not in buckets.get("boundary_flags", {})],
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
        print(json.dumps(audit_campaign(args.dir), ensure_ascii=False))
        return 0
    _finish_ingest(args.dir)

    if args.cmd == "init":
        ident = _read_json(args.offline_identity) if args.offline_identity else None
        out = init_campaign(args.dir, data_dir=args.data_dir, offline_identity=ident, exist_ok=args.exist_ok)
        print(json.dumps(out, indent=2, ensure_ascii=False))
        return 0

    if args.cmd == "check-generator":
        out = check_and_register_generator(args.dir, args.plugin, install=args.install, sample_n=args.sample_n)
        print(json.dumps(out, indent=2, ensure_ascii=False))
        return 0 if out["ok"] else 1

    if args.cmd == "run-generators":
        out = run_generators(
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
        out = ingest_batch(args.dir, args.batch_out, round_label=args.round_label, skip_version_check=args.skip_version_check)
        print(json.dumps(out, indent=2, ensure_ascii=False))
        return 0

    if args.cmd == "next-tasks":
        if args.mode == "repair":
            if args.out_dir:
                parser.error("repair writes only under tasks/repair")
            ledger = args.dir / "state/signatures.json"
            doc = _read_json(ledger)
            sigs = doc["signatures"]
            _sync_triage_report_status(args.dir, sigs)
            groups = repair.samples(args.dir, _read_json(args.dir / "campaign.json"), sigs)
            try:
                out = repair.make_task(args.dir, sigs, groups, args.sig, args.allow_file,
                                       approve_structure=args.approve_structure)
                _write_json(ledger, doc)
            except (OSError, ValueError) as exc:
                parser.error(str(exc))
        else:
            if args.sig or args.allow_file or args.approve_structure:
                parser.error("--sig, --allow-file and --approve-structure require --mode repair")
            out = generate_next_tasks(args.dir, mode=args.mode, max_tasks=args.max_tasks, out_dir=args.out_dir)
        print(json.dumps(out, indent=2, ensure_ascii=False))
        return 0

    if args.cmd == "recheck":
        out = recheck_signatures(args.dir, sig_filter=args.sig, all_traces=args.all_traces, timeout_sec=args.timeout)
        print(json.dumps(out, indent=2, ensure_ascii=False))
        return int(bool(out["still_failing"] or out["regressions"] or out["missing_traces"]
                        or any(r["verdict"] in ("CHANGED", "BLOCKED") for r in out["results"])))

    if args.cmd == "accept-repair":
        try:
            out = accept_repair(args.dir, _read_json(args.review))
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
