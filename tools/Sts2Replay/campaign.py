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
from pathlib import Path
from typing import Any

if __package__:
    from . import batch_oracle, differential, headless, omp_shards, plugin_loader
else:
    import batch_oracle
    import differential
    import headless
    import omp_shards
    import plugin_loader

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
    if not actual:
        return
    for key in ("assembly_sha256", "patch_ledger_hash", "game_version"):
        exp_val = expected.get(key)
        act_val = actual.get(key)
        if exp_val and act_val and exp_val != act_val:
            raise ValueError(
                f"Campaign version lock mismatch on '{key}': campaign={exp_val!r} vs batch={act_val!r}"
            )


def _sync_triage_report_status(campaign_dir: Path, sigs: dict[str, Record]) -> int:
    """Flip OPEN signatures to TRIAGED whenever triage/reports/<sig_id>.md exists and is non-empty."""
    reports_dir = campaign_dir / "triage" / "reports"
    flipped = 0
    if not reports_dir.exists():
        return 0
    for sid, rec in sigs.items():
        rp = reports_dir / f"{sid}.md"
        if rp.is_file() and rp.stat().st_size > 0:
            rec["report_path"] = str(rp.relative_to(campaign_dir))
            if rec.get("status") == "OPEN":
                rec["status"] = "TRIAGED"
                flipped += 1
    return flipped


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
    repro_cmd = (
        f"uv run python -m tools.Sts2Replay.differential analyze {campaign_dir / trace_rel} --combat 1"
        if trace_rel
        else None
    )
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

    _sync_triage_report_status(campaign_dir, sigs)

    results_path = batch_out_dir / "results.jsonl"
    rows: list[Record] = []
    if results_path.exists():
        for line in results_path.read_text(encoding="utf-8").splitlines():
            s = line.strip()
            if s:
                rows.append(json.loads(s))

    round_num = int(meta.get("round_count", 0)) + 1
    rlabel = round_label or f"round_{round_num:04d}"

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
        "INVALID_SCENARIO": "invalid",
    }

    for r in rows:
        st = r.get("status", "ORACLE_ERROR")
        totals["scenarios"] = totals.get("scenarios", 0) + 1
        tk = status_to_total_key.get(st, "oracle_error")
        totals[tk] = totals.get(tk, 0) + 1
        totals["frames_matched"] = totals.get("frames_matched", 0) + int(r.get("frames_matched") or 0)
        totals["frames_total"] = totals.get("frames_total", 0) + int(r.get("frames_total") or 0)

        cov = r.get("coverage") if isinstance(r.get("coverage"), dict) else {}
        totals["choice_steps"] = totals.get("choice_steps", 0) + int(cov.get("choice_steps_executed") or 0)

        is_novel = False
        for b in NOVELTY_BUCKETS:
            bmap = buckets[b]
            for item in cov.get(b) or []:
                if item not in bmap:
                    is_novel = True
        if is_novel:
            novel_scenarios += 1

        for b in OBSERVED_BUCKETS:
            bmap = buckets[b]
            for item in cov.get(b) or []:
                bmap[item] = int(bmap.get(item, 0)) + 1

        # Update unplayed_targets feedback (prune entries once actually executed).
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
            if st != "INVALID_SCENARIO":
                g["valid"] = int(g.get("valid", 0)) + 1
            if is_novel:
                g["novel_hits"] = int(g.get("novel_hits", 0)) + 1
            if st in ("DIVERGED", "UNSUPPORTED"):
                g["diverged_hits"] = int(g.get("diverged_hits", 0)) + 1
            g["last_round"] = rlabel

        spec_obj = r.get("spec")
        if isinstance(spec_obj, dict):
            d = _spec_digest(spec_obj)
            if d not in existing_digests:
                existing_digests.add(d)
                new_specs.append(spec_obj)

        # Real-time trace retention filter: keep ONLY diverged / unsupported / incomplete / novel / red_team.
        kept_rel_trace: str | None = None
        src_trace_rel = r.get("trace_path")
        should_keep = st in ("DIVERGED", "UNSUPPORTED", "INCOMPLETE") or is_novel or bool(r.get("red_team"))
        if should_keep and src_trace_rel:
            src_trace = batch_out_dir / src_trace_rel
            if src_trace.is_file():
                dst_name = f"{rlabel}__{r['id']}.sts2rec"
                dst_trace = traces_dst_dir / dst_name
                shutil.copy2(src_trace, dst_trace)
                kept_rel_trace = str(dst_trace.relative_to(campaign_dir))
                traces_kept += 1

        sig = r.get("signature")
        if sig and st in ("DIVERGED", "UNSUPPORTED", "ORACLE_ERROR"):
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
                    rec["status"] = "OPEN"
                    if kept_rel_trace:
                        rec["trace_path"] = kept_rel_trace
                    reopened_sigs.append(sid)
                    updated_clusters[sid] = diff_obj
                elif sid not in updated_clusters and diff_obj is not None and not (campaign_dir / "triage" / "clusters" / f"{sid}.json").exists():
                    updated_clusters[sid] = diff_obj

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

    round_summary = {
        "round_label": rlabel,
        "ingested_at_utc": _utc_now(),
        "source_batch_dir": str(batch_out_dir),
        "scenarios": len(rows),
        "novel_scenarios": novel_scenarios,
        "traces_kept": traces_kept,
        "new_specs_added": len(new_specs),
        "new_open_signatures": new_open_sigs,
        "reopened_signatures": reopened_sigs,
        "status_counts": summary.get("status_counts") or {},
    }
    meta["round_count"] = round_num
    meta.setdefault("rounds", []).append(round_summary)

    _write_json(meta_path, meta)
    _write_json(obs_path, obs)
    _write_json(sig_path, sig_doc)
    _write_json(gen_path, gen_doc)
    return round_summary


def _allocate_counts(enabled_gens: list[Record], total_count: int) -> dict[str, int]:
    if not enabled_gens or total_count <= 0:
        return {}
    scores: list[tuple[str, float]] = []
    for g in enabled_gens:
        runs = int(g.get("runs", 0))
        novel = int(g.get("novel_hits", 0))
        div = int(g.get("diverged_hits", 0))
        score = (1.0 + novel + 3.0 * div) / (1.0 + runs)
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
    batch_out = campaign_dir / "rounds" / rlabel / "batch_out"
    batch_out.mkdir(parents=True, exist_ok=True)

    raw_specs: list[tuple[str, Any]] = []
    seen_ids: set[str] = set()
    gen_errors: list[str] = []

    for gname, gcount in alloc.items():
        grec = gens[gname]
        gpath = (campaign_dir / grec["path"]).resolve()
        try:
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
    """Generate focused OMP DeepSeek task prompts in plugin, red-team, or triage mode."""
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
        open_sigs = sorted(
            (r for r in sigs.values() if r.get("status") == "OPEN"),
            key=lambda r: (-int(r.get("hit_count", 0)), r["sig_id"]),
        )[:max_tasks]

        tasks: list[Record] = []
        for srec in open_sigs:
            sid = srec["sig_id"]
            cpath = campaign_dir / "triage" / "clusters" / f"{sid}.json"
            bundle = _read_json(cpath) if cpath.exists() else {}
            report_out = campaign_dir / "triage" / "reports" / f"{sid}.md"
            prompt_path = target_dir / f"{sid}.md"
            lines = [
                f"# 分歧归因任务：{sid}",
                "",
                f"- **Signature**: `{srec['signature']}`",
                f"- **Status**: `OPEN` (`hit_count={srec['hit_count']}`, examples: `{', '.join(srec.get('example_ids') or [])}`)",
                f"- **Repro**: `{bundle.get('repro_command') or 'N/A'}`",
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
            lines.extend(
                [
                    "",
                    "## 诊断报告要求（严禁修改仓库源码）",
                    "1. **分类**：`LEAN_BUG` / `UNMODELED_FEATURE` / `PROTOCOL_EXTRACTION_BUG` / `ORACLE_ADAPTER_BUG`",
                    "2. **精确行号证据**：给出 `reference/sts2/.../*.cs:L...` 与 `Sts2Model/.../*.lean:L...` 的对照",
                    "3. **最小修复方案与回归 witness 建议**",
                    "",
                ]
            )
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
                    "goal": "系统推进尚未在实机 Oracle 中实际执行过的卡牌、药水与高幕遭遇。",
                    "details": [
                        f"- 未执行卡牌样本 ({len(uncov_cards)} 剩余): `{', '.join(uncov_cards[:20])}`",
                        f"- 未执行药水样本 ({len(uncov_potions)} 剩余): `{', '.join(uncov_potions[:15])}`",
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
                "# 可选：自定义确定性战斗续玩策略（返回动作 dict 或 None 回退到 basic_combat）",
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
                "",
                "写完后校验并注册：",
                f"```bash\nuv run python -m tools.Sts2Replay.campaign check-generator --dir {campaign_dir} {gen_out} --install\n```",
                "",
            ]
            prompt_path.write_text("\n".join(lines), encoding="utf-8")
            tasks.append({"task_id": slug, "prompt_md": str(prompt_path), "expected_output": str(gen_out)})
        return {"schema": "sts2.campaign-tasks.v1", "mode": "plugin", "tasks_created": len(tasks), "tasks": tasks}

    raise ValueError(f"Unsupported task mode: {mode}")


def recheck_signatures(
    campaign_dir: Path,
    *,
    sig_filter: str | None = None,
    catalog: Record | None = None,
) -> Record:
    """Replay cached .sts2rec traces of OPEN/TRIAGED signatures directly against Lean sts2sim (zero .NET Oracle cost)."""
    cat = catalog or batch_oracle.load_catalog()
    sig_path = campaign_dir / "state" / "signatures.json"
    sig_doc = _read_json(sig_path)
    sigs: dict[str, Record] = sig_doc.setdefault("signatures", {})

    targets = [
        rec for sid, rec in sorted(sigs.items())
        if (sig_filter is None or sid == sig_filter)
        and rec.get("status") in ("OPEN", "TRIAGED")
        and rec.get("trace_path")
    ]

    checked = 0
    fixed: list[str] = []
    still_failing: list[str] = []
    unmasked: list[Record] = []
    missing_traces: list[str] = []

    if targets:
        with differential._driver() as run_lean:
            for rec in targets:
                sid = rec["sig_id"]
                tpath = campaign_dir / rec["trace_path"]
                if not tpath.is_file():
                    missing_traces.append(sid)
                    continue
                checked += 1
                diff_report, _ = differential._analyze(tpath, 1, run_lean)
                st = batch_oracle._classify_status(diff_report)
                new_sig = batch_oracle.divergence_signature(st, diff_report, diff_report.get("error"))
                if st == "MATCH" or new_sig is None:
                    rec["status"] = "FIXED"
                    rec["fixed_at_utc"] = _utc_now()
                    fixed.append(sid)
                elif new_sig == rec["signature"]:
                    still_failing.append(sid)
                else:
                    # Fixing old bug unmasked a downstream divergence on the same trace!
                    rec["status"] = "FIXED"
                    rec["fixed_at_utc"] = _utc_now()
                    fixed.append(sid)
                    new_sid = sig_id_for(new_sig)
                    unmasked.append({"old_sig_id": sid, "new_sig_id": new_sid, "new_signature": new_sig})
                    if new_sid not in sigs:
                        fd = diff_report.get("first_divergence")
                        fd_summary = (
                            {"seq": fd["seq"], "label": fd["label"], "differences": (fd.get("differences") or [])[:12]}
                            if fd
                            else None
                        )
                        sigs[new_sid] = {
                            "sig_id": new_sid,
                            "signature": new_sig,
                            "status": "OPEN",
                            "kind": st,
                            "hit_count": 1,
                            "first_round": "recheck",
                            "last_round": "recheck",
                            "example_ids": list(rec.get("example_ids") or [])[:4],
                            "trace_path": rec["trace_path"],
                            "report_path": None,
                            "sample_error": diff_report.get("error"),
                            "first_divergence": fd_summary,
                        }
                        _write_cluster_bundle(campaign_dir, sigs[new_sid], None, cat, {})

    _write_json(sig_path, sig_doc)
    return {
        "schema": "sts2.campaign-recheck.v1",
        "checked": checked,
        "fixed": fixed,
        "still_failing": still_failing,
        "unmasked": unmasked,
        "missing_traces": missing_traces,
    }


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

    return {
        "schema": "sts2.campaign-status.v1",
        "name": meta.get("name"),
        "oracle": meta.get("oracle"),
        "rounds": meta.get("round_count", 0),
        "totals": obs.get("totals"),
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
        f"Scenarios: {t['scenarios']} (MATCH={t['match']}, DIVERGED={t['diverged']}, UNSUPPORTED={t['unsupported']}, ORACLE_ERROR={t['oracle_error']}) | Frames: {t['frames_matched']}/{t['frames_total']}",
        f"Coverage: cards={c['cards_played_any']['covered']}/{c['cards_played_any']['total']} ({c['cards_played_any']['pct']}%) | potions={c['potions_used']['covered']}/{c['potions_used']['total']} | powers={c['powers_observed']['covered']}/{c['powers_observed']['total']} | monsters={c['monsters_encountered']['covered']}/{c['monsters_encountered']['total']} (moves={c['monster_moves_executed']}) | relics_changed={c['relics_counter_changed']}",
        f"Boundaries: {c['boundary_flags']['covered']}/{c['boundary_flags']['total']} | Missing: {', '.join(c['missing_boundary_flags']) or 'none'} | Unplayed targets: {c['unplayed_targets_count']}",
        f"Signatures: OPEN={st['signatures']['counts']['OPEN']} TRIAGED={st['signatures']['counts']['TRIAGED']} FIXED={st['signatures']['counts']['FIXED']} | Traces: {st['corpus']['traces_count']} ({st['corpus']['traces_mb']} MB)",
        f"Generators ({len(st['generators'])}): " + (
            ", ".join(f"{k}(runs={v['runs']},novel={v['novel_hits']},div={v['diverged_hits']})" for k, v in st["generators"].items())
            or "none"
        ),
    ]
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

    p_nxt = sub.add_parser("next-tasks", help="Emit next OMP DeepSeek prompts (plugin, red-team, or triage)")
    p_nxt.add_argument("--dir", type=Path, required=True)
    p_nxt.add_argument("--mode", choices=("plugin", "red-team", "triage"), required=True)
    p_nxt.add_argument("--max-tasks", type=int, default=4)
    p_nxt.add_argument("--out-dir", type=Path, default=None)

    p_rec = sub.add_parser("recheck", help="Replay cached failing traces against rebuilt sts2sim (zero .NET cost)")
    p_rec.add_argument("--dir", type=Path, required=True)
    p_rec.add_argument("--sig", default=None, help="Optional single sig_id to recheck")

    p_st = sub.add_parser("status", help="Show campaign progress dashboard")
    p_st.add_argument("--dir", type=Path, required=True)
    p_st.add_argument("--pretty", action="store_true")

    args = parser.parse_args(argv)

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
        return 0 if out["batch_summary"]["status_counts"].get("ORACLE_ERROR", 0) == 0 and not out["generator_errors"] else 1

    if args.cmd == "ingest":
        out = ingest_batch(args.dir, args.batch_out, round_label=args.round_label, skip_version_check=args.skip_version_check)
        print(json.dumps(out, indent=2, ensure_ascii=False))
        return 0

    if args.cmd == "next-tasks":
        out = generate_next_tasks(args.dir, mode=args.mode, max_tasks=args.max_tasks, out_dir=args.out_dir)
        print(json.dumps(out, indent=2, ensure_ascii=False))
        return 0

    if args.cmd == "recheck":
        out = recheck_signatures(args.dir, sig_filter=args.sig)
        print(json.dumps(out, indent=2, ensure_ascii=False))
        return 0

    if args.cmd == "status":
        out = get_status(args.dir)
        print(_format_pretty_status(out) if args.pretty else json.dumps(out, indent=2, ensure_ascii=False))
        return 0

    return 2


if __name__ == "__main__":
    raise SystemExit(main())
