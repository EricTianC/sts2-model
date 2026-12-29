"""Campaign version lock, state files, single-writer ingest journal and signature bundles."""

from __future__ import annotations

import datetime as dt
import hashlib
import json
from pathlib import Path
from typing import Any

if __package__:
    from . import batch_coverage, headless, repair
else:
    import batch_coverage
    import headless
    import repair

Record = dict[str, Any]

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


def utc_now() -> str:
    return dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def write_json(path: Path, obj: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(obj, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    tmp.replace(path)


def read_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def finish_ingest(root: Path) -> None:
    """Single-writer journal: finish a partially published round before consuming it."""
    journal = root / "state" / "pending_ingest.json"
    if journal.is_file():
        for name, data in read_json(journal).items():
            write_json(root / name, data)
        journal.unlink()


def publish_ingest(
    root: Path, *, observed: Record, signatures: Record, generators: Record, meta: Record,
) -> None:
    """Journal the entire round before publishing any of the four state files."""
    write_json(root / "state" / "pending_ingest.json", {
        "state/observed.json": observed, "state/signatures.json": signatures,
        "state/generators.json": generators, "campaign.json": meta,
    })
    finish_ingest(root)


def validate_round_label(meta: Record, rlabel: str) -> None:
    if Path(rlabel).name != rlabel or rlabel == ".." or any(prior["round_label"] == rlabel for prior in meta["rounds"]):
        raise ValueError(f"Invalid or reused round label: {rlabel}")


def digest(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def merge_coverage(buckets: Record, coverage: Record) -> bool:
    novel = False
    for key in batch_coverage.OBSERVED_BUCKETS:
        counts = buckets.setdefault(key, {})
        for item in coverage.get(key, ()):
            if key in NOVELTY_BUCKETS and item not in counts:
                novel = True
            counts[item] = counts.get(item, 0) + 1
    return novel


def sig_id_for(signature: str) -> str:
    return "sig_" + hashlib.sha256(signature.encode("utf-8")).hexdigest()[:10]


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
        "buckets": {k: {} for k in batch_coverage.OBSERVED_BUCKETS},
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
    finish_ingest(campaign_dir)
    meta_path = campaign_dir / "campaign.json"
    if offline_identity is not None:
        identity = _extract_oracle_identity(offline_identity)
    else:
        with headless.HeadlessOracleClient(data_dir=data_dir) as client:
            identity = _extract_oracle_identity(client.describe_capabilities())

    if meta_path.exists():
        existing = read_json(meta_path)
        if not exist_ok:
            raise FileExistsError(f"Campaign already exists at {campaign_dir} (pass --exist-ok to verify)")
        assert_identity_match(existing["oracle"], identity)
        return existing

    for sub in ("state", "generators", "corpus/traces", "triage/clusters", "triage/prompts", "triage/reports", "tasks", "rounds"):
        (campaign_dir / sub).mkdir(parents=True, exist_ok=True)

    meta: Record = {
        "schema": "sts2.campaign.v1",
        "name": campaign_dir.name,
        "created_at_utc": utc_now(),
        "oracle": identity,
        "round_count": 0,
        "rounds": [],
    }
    write_json(meta_path, meta)
    write_json(campaign_dir / "state" / "observed.json", _empty_observed())
    write_json(campaign_dir / "state" / "signatures.json", {"schema": "sts2.campaign-signatures.v1", "signatures": {}})
    write_json(campaign_dir / "state" / "generators.json", {"schema": "sts2.campaign-generators.v1", "generators": {}})
    (campaign_dir / "corpus" / "specs.jsonl").touch()
    return meta


def assert_identity_match(expected: Record, actual: Record | None) -> None:
    for key in ("assembly_sha256", "patch_ledger_hash", "game_version"):
        exp_val = expected.get(key)
        act_val = (actual or {}).get(key)
        if not exp_val or exp_val != act_val:
            raise ValueError(
                f"Campaign version lock mismatch on '{key}': campaign={exp_val!r} vs batch={act_val!r}"
            )


def sync_triage_report_status(campaign_dir: Path, sigs: dict[str, Record]) -> int:
    return sum(repair.sync_report(campaign_dir, rec) for rec in sigs.values())


def write_cluster_bundle(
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
    write_json(campaign_dir / "triage" / "clusters" / f"{sig_rec['sig_id']}.json", bundle)
