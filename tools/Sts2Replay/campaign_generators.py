"""Register verified plugins, allocate seeded runs and ingest generated batches."""

from __future__ import annotations

import hashlib
import random
import shutil
from pathlib import Path
from typing import Any

if __package__:
    from . import batch_oracle, campaign_ingest, campaign_store, plugin_loader, scenario_spec
else:
    import batch_oracle
    import campaign_ingest
    import campaign_store
    import plugin_loader
    import scenario_spec

Record = dict[str, Any]


def check_and_register_generator(
    campaign_dir: Path,
    plugin_path: Path,
    *,
    install: bool = False,
    sample_n: int = 5,
    catalog: Record | None = None,
) -> Record:
    """Verify a plugin via plugin_loader and optionally install + register it in state/generators.json."""
    cat = catalog or scenario_spec.load_catalog()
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
        gen_doc = campaign_store.read_json(gen_state_path)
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
        campaign_store.write_json(gen_state_path, gen_doc)
        report["installed_path"] = str(dst)
        report["registered"] = True
    return report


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
    cat = catalog or scenario_spec.load_catalog()
    meta = campaign_store.read_json(campaign_dir / "campaign.json")
    gen_doc = campaign_store.read_json(campaign_dir / "state" / "generators.json")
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
    campaign_store.validate_round_label(meta, rlabel)
    batch_out = campaign_dir / "rounds" / rlabel / "batch_out"
    batch_out.mkdir(parents=True, exist_ok=True)

    raw_specs: list[tuple[str, Any]] = []
    seen_ids: set[str] = set()
    gen_errors: list[str] = []

    for gname, gcount in alloc.items():
        grec = gens[gname]
        gpath = (campaign_dir / grec["path"]).resolve()
        try:
            if campaign_store.digest(gpath) != grec["sha256"]:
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
    ingested = campaign_ingest.ingest_batch(campaign_dir, batch_out, round_label=rlabel, catalog=cat)
    return {
        "schema": "sts2.campaign-run-generators.v1",
        "round_label": rlabel,
        "allocation": alloc,
        "generator_errors": gen_errors,
        "batch_summary": summary,
        "ingested": ingested,
    }
