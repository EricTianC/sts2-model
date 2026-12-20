"""Harness-agnostic OMP + DeepSeek batch shard generator, spec validator, and divergence triager."""

from __future__ import annotations

import argparse
import json
import re
from pathlib import Path
from typing import Any

if __package__:
    from . import batch_oracle
else:
    import batch_oracle

ROOT = batch_oracle.ROOT
Record = dict[str, Any]
_QUOTED_ID_RE = re.compile(r'"([A-Z][A-Z0-9_]{2,})"')


def index_lean_content_hints(root: Path = ROOT, target_ids: set[str] | None = None) -> dict[str, list[str]]:
    """Build a fast ID -> relative Lean file list index across Sts2Model/Content/."""
    content_dir = root / "Sts2Model" / "Content"
    hints: dict[str, list[str]] = {}
    if not content_dir.exists():
        return hints
    for lean_file in sorted(content_dir.rglob("*.lean")):
        rel = str(lean_file.relative_to(root))
        if rel.endswith("/Verify.lean") or rel.endswith("/Registry.lean"):
            continue
        text = lean_file.read_text(encoding="utf-8", errors="ignore")
        seen_in_file: set[str] = set()
        for m in _QUOTED_ID_RE.finditer(text):
            ident = m.group(1)
            if target_ids is not None and ident not in target_ids:
                continue
            if ident in seen_in_file:
                continue
            seen_in_file.add(ident)
            bucket = hints.setdefault(ident, [])
            if len(bucket) < 4:
                bucket.append(rel)
    return hints


def _select_items(
    catalog: Record,
    *,
    kind: str,
    coverage_report: Record | None,
    include_multiplayer: bool = False,
) -> list[Record]:
    uncov = (coverage_report or {}).get("uncovered") if isinstance(coverage_report, dict) else None

    def pick_bucket(bucket_name: str, uncov_key: str) -> list[Record]:
        defs = catalog[bucket_name]
        if isinstance(uncov, dict) and isinstance(uncov.get(uncov_key), list):
            ids = [i for i in uncov[uncov_key] if i in defs]
        else:
            ids = sorted(defs.keys())
        out: list[Record] = []
        for item_id in ids:
            d = defs[item_id]
            if (
                bucket_name == "cards"
                and not include_multiplayer
                and batch_oracle._card_is_multiplayer_only(d)
            ):
                continue
            out.append(d)
        return out

    if kind == "cards":
        return pick_bucket("cards", "cards_played_base")
    if kind == "relics":
        return pick_bucket("relics", "relics_present")
    if kind == "potions":
        return pick_bucket("potions", "potions_used")
    if kind == "powers":
        return pick_bucket("powers", "powers_observed")
    if kind == "monsters":
        return pick_bucket("monsters", "monsters_encountered")
    if kind == "mixed":
        return (
            pick_bucket("cards", "cards_played_base")
            + pick_bucket("relics", "relics_present")
            + pick_bucket("potions", "potions_used")
            + pick_bucket("monsters", "monsters_encountered")
        )
    raise ValueError(f"Unsupported kind: {kind}")


def _render_shard_prompt(
    shard_id: str,
    kind: str,
    items: list[Record],
    spec_out_rel: str,
    sample_encounters: list[str],
) -> str:
    lines: list[str] = [
        f"# OMP DeepSeek 场景生成任务：{shard_id} (`{kind}`)",
        "",
        "## 角色与严格边界",
        "你是 `sts2-model` 的高风险边界场景设计器。你的唯一产物是**合法的 `sts2.scenario-spec.v1` JSONL 文件**。",
        "- **严禁**修改任何 Lean/C#/Python 源码。",
        "- **严禁**猜测、编造或输出预期战斗结果（预期行为完全由本地真实 `v0.115.0` `sts2.dll` HeadlessOracle 确定性产出）。",
        "- 所有卡牌/遗物/药水/遭遇 ID 必须严格来自 STS2 `v0.115.0` 目录，禁止杜撰。",
        "",
        "## 目标条目（请逐条阅读原版 C# 与 Lean 实现，找出潜在语义分歧点）",
    ]
    for it in items:
        ov_names = [o["name"] for o in it.get("overrides", [])][:8]
        lean_hints = ", ".join(f"`{p}`" for p in it.get("lean_hints", [])) or "(在 `Sts2Model/Content/` 中按 ID 检索)"
        lines.append(
            f"- **{it['id']}** (`{it['kind']}`): C# `{it['source']}` (overrides: {', '.join(ov_names) or 'none'}) | Lean: {lean_hints}"
        )

    lines.extend(
        [
            "",
            "## 输出规范（严格遵守）",
            f"将所有生成的场景以 **JSONL**（每行一个完整 JSON 对象，无尾逗号）写入 `{spec_out_rel}`（或直接仅输出纯 JSONL 代码块）。",
            "每个目标条目生成 **1–2 个高信息量 `constructed_combat` 场景**，优先覆盖：",
            "1. 基础版与升级版差异（`\"upgraded\": true`）",
            "2. 关键交互：选牌暂停/恢复（`SURVIVOR` / `HEADBUTT` / `DISCOVERY` 等）、Artifact 抵消 Debuff、多次伤害/穿甲/格挡临界、抽弃耗尽嵌套、多敌人目标、低血量/死亡回调、RNG 消费",
            "3. 务必使用 `draw_order` 将目标卡牌放到 Turn 1 牌库顶，并配 `prefer_entries` 与必要 `action_script`，确保目标机制在 Turn 1–2 **真正被执行**。",
            "4. 保留确定性收尾预算：`explore_steps` 控制探索步数，`max_steps` 是含收尾的硬上限（默认 80）。战斗脚本优先，局外选牌不占战斗步数。",
            "",
            "### `sts2.scenario-spec.v1` 示例（单行 JSONL）",
            "```jsonl",
            json.dumps(
                {
                    "schema": "sts2.scenario-spec.v1",
                    "id": f"{shard_id.lower()}_example_01",
                    "mode": "constructed_combat",
                    "character": "SILENT",
                    "seed": f"{shard_id.upper()}_01",
                    "encounter": sample_encounters[0] if sample_encounters else "SHRINKER_BEETLE_WEAK",
                    "deck": [
                        {"entry": "SURVIVOR", "upgraded": False},
                        {"entry": "BLADE_DANCE", "upgraded": True},
                        {"entry": "STRIKE_SILENT", "upgraded": False},
                        {"entry": "STRIKE_SILENT", "upgraded": False},
                        {"entry": "DEFEND_SILENT", "upgraded": False},
                    ],
                    "draw_order": [
                        {"entry": "BLADE_DANCE", "upgraded": True},
                        {"entry": "SURVIVOR", "upgraded": False},
                    ],
                    "relics": ["VAJRA"],
                    "potions": ["FIRE_POTION"],
                    "prefer_entries": ["BLADE_DANCE", "SURVIVOR", "FIRE_POTION"],
                    "action_script": [
                        {"kind": "play_card", "entry": "BLADE_DANCE"},
                        {"kind": "play_card", "entry": "SURVIVOR"},
                        {"kind": "answer_choice", "option_indices": [0]},
                    ],
                    "explore_steps": 12,
                    "tags": [shard_id.lower(), kind],
                    "rationale": "Test upgraded Blade Dance shiv generation + Survivor discard choice interaction.",
                },
                ensure_ascii=False,
            ),
            "```",
            "",
            f"可用角色：`{', '.join(batch_oracle.ALL_CHARACTERS)}`。",
            f"常用稳定遭遇参考：`{', '.join(sample_encounters)}`（也可使用任意 `Sts2Model/Content/Encounters/*.lean` 中的合法遭遇 ID）。",
            "重要：`draw_order` 中的每张卡及其 `upgraded` 标记必须在 `deck` 中存在足够份数；单人模式请勿生成带 `MultiplayerConstraint` 的纯多人卡牌。",
            "",
        ]
    )
    return "\n".join(lines)


def make_shards(
    *,
    kind: str,
    out_dir: Path,
    shard_size: int = 15,
    max_shards: int | None = None,
    coverage_path: Path | None = None,
    include_multiplayer: bool = False,
    catalog: Record | None = None,
) -> Record:
    """Shard target catalog or uncovered coverage items into OMP DeepSeek batch manifests & prompts."""
    cat = catalog or batch_oracle.load_catalog()
    cov = json.loads(coverage_path.read_text(encoding="utf-8")) if coverage_path else None
    items = _select_items(cat, kind=kind, coverage_report=cov, include_multiplayer=include_multiplayer)

    target_ids = {it["id"] for it in items}
    lean_hints = index_lean_content_hints(ROOT, target_ids=target_ids)

    shards_dir = out_dir / "shards"
    prompts_dir = out_dir / "prompts"
    specs_dir = out_dir / "specs"
    shards_dir.mkdir(parents=True, exist_ok=True)
    prompts_dir.mkdir(parents=True, exist_ok=True)
    specs_dir.mkdir(parents=True, exist_ok=True)

    sample_encounters = [
        e for e in (
            "SHRINKER_BEETLE_WEAK",
            "NIBBITS_NORMAL",
            "FUZZY_WURM_CRAWLER_WEAK",
            "BOWLBUGS_NORMAL",
            "EXOSKELETONS_NORMAL",
            "AXEBOTS_NORMAL",
        )
        if e in cat["encounters"]
    ] or sorted(cat["encounters"].keys())[:6]

    shard_entries: list[Record] = []
    for idx in range(0, len(items), shard_size):
        shard_num = (idx // shard_size) + 1
        if max_shards is not None and shard_num > max_shards:
            break
        shard_id = f"shard_{shard_num:03d}"
        batch = []
        for it in items[idx : idx + shard_size]:
            batch.append({**it, "lean_hints": lean_hints.get(it["id"], [])})

        shard_path = shards_dir / f"{shard_id}.json"
        prompt_path = prompts_dir / f"{shard_id}.md"
        spec_out_path = specs_dir / f"{shard_id}.jsonl"

        shard_payload = {
            "schema": "sts2.omp-shard.v1",
            "shard_id": shard_id,
            "kind": kind,
            "item_count": len(batch),
            "expected_spec_output": str(spec_out_path),
            "items": batch,
        }
        shard_path.write_text(json.dumps(shard_payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        prompt_path.write_text(
            _render_shard_prompt(shard_id, kind, batch, str(spec_out_path), sample_encounters),
            encoding="utf-8",
        )
        shard_entries.append(
            {
                "shard_id": shard_id,
                "item_count": len(batch),
                "item_ids": [b["id"] for b in batch],
                "shard_json": str(shard_path),
                "prompt_md": str(prompt_path),
                "expected_spec_jsonl": str(spec_out_path),
            }
        )

    manifest = {
        "schema": "sts2.omp-shard-manifest.v1",
        "kind": kind,
        "from_coverage_report": str(coverage_path) if coverage_path else None,
        "total_candidate_items": len(items),
        "shard_size": shard_size,
        "shards_created": len(shard_entries),
        "next_commands": {
            "validate_specs": f"uv run python -m tools.Sts2Replay.omp_shards --validate-specs {specs_dir} --clean-out {out_dir}/validated_specs.jsonl",
            "run_batch_oracle": f"uv run python -m tools.Sts2Replay.batch_oracle --specs {out_dir}/validated_specs.jsonl --workers 2 --keep-traces diverged_and_novel --out-dir {out_dir}/batch_out",
            "triage_divergences": f"uv run python -m tools.Sts2Replay.omp_shards --triage-divergences {out_dir}/batch_out --out-dir {out_dir}/triage",
        },
        "shards": shard_entries,
    }
    (out_dir / "manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    return manifest


def extract_json_objects_tolerant(text: str, source_name: str) -> list[tuple[str, Any]]:
    """Extract JSON specs from raw JSON, JSONL, or markdown-fenced LLM output."""
    stripped = text.strip()
    if not stripped:
        return []

    # First try pure JSON (single object, list, or {"scenarios": [...]})
    if stripped.startswith("{") or stripped.startswith("["):
        try:
            parsed = json.loads(stripped)
            if isinstance(parsed, list):
                return [(f"{source_name}[{i}]", x) for i, x in enumerate(parsed)]
            if isinstance(parsed, dict) and isinstance(parsed.get("scenarios"), list):
                return [(f"{source_name}.scenarios[{i}]", x) for i, x in enumerate(parsed["scenarios"])]
            return [(source_name, parsed)]
        except json.JSONDecodeError:
            pass

    # Fallback: line-by-line JSONL (skipping markdown fences and prose lines that don't start with '{')
    out: list[tuple[str, Any]] = []
    for lineno, raw_line in enumerate(stripped.splitlines(), 1):
        s = raw_line.strip()
        if not s or s.startswith("```") or s.startswith("#") or not s.startswith("{"):
            continue
        try:
            out.append((f"{source_name}:{lineno}", json.loads(s)))
        except json.JSONDecodeError as exc:
            out.append((f"{source_name}:{lineno}", {"_parse_error": str(exc), "_raw": s[:200]}))
    return out


def validate_specs_path(
    specs_path: Path,
    *,
    clean_out: Path | None = None,
    catalog: Record | None = None,
) -> Record:
    """Validate LLM-generated specs statically against schema + v0.115.0 catalog before running Oracle."""
    cat = catalog or batch_oracle.load_catalog()
    files: list[Path] = []
    if specs_path.is_dir():
        files = sorted(
            p for p in specs_path.rglob("*")
            if p.is_file() and p.suffix.lower() in (".json", ".jsonl", ".md", ".txt")
        )
    elif specs_path.is_file():
        files = [specs_path]
    else:
        raise FileNotFoundError(f"Specs path not found: {specs_path}")

    valid_specs: list[Record] = []
    seen_ids: set[str] = set()
    invalid_records: list[Record] = []

    for f in files:
        extracted = extract_json_objects_tolerant(f.read_text(encoding="utf-8"), f.name)
        for origin, obj in extracted:
            if isinstance(obj, dict) and "_parse_error" in obj:
                invalid_records.append({"origin": origin, "errors": [f"json_parse_error: {obj['_parse_error']}"]})
                continue
            ok, errs, norm = batch_oracle.validate_scenario_spec(obj, cat)
            if not ok or norm is None:
                invalid_records.append({"origin": origin, "id": obj.get("id") if isinstance(obj, dict) else None, "errors": errs})
                continue
            if norm["id"] in seen_ids:
                invalid_records.append({"origin": origin, "id": norm["id"], "errors": [f"duplicate id '{norm['id']}'"]})
                continue
            seen_ids.add(norm["id"])
            valid_specs.append(norm)

    if clean_out is not None:
        clean_out.parent.mkdir(parents=True, exist_ok=True)
        with open(clean_out, "w", encoding="utf-8") as fh:
            for s in valid_specs:
                fh.write(json.dumps(s, ensure_ascii=False) + "\n")

    return {
        "schema": "sts2.spec-validation-report.v1",
        "files_scanned": len(files),
        "valid_count": len(valid_specs),
        "invalid_count": len(invalid_records),
        "clean_out": str(clean_out) if clean_out else None,
        "invalid_samples": invalid_records[:50],
    }


def triage_divergences(
    batch_out_dir: Path,
    triage_out_dir: Path,
    catalog: Record | None = None,
    *,
    include_incomplete: bool = False,
) -> Record:
    """Group DIVERGED/UNSUPPORTED/ORACLE_ERROR batch outputs into deduplicated OMP DeepSeek triage bundles."""
    cat = catalog or batch_oracle.load_catalog()
    summary = json.loads((batch_out_dir / "summary.json").read_text(encoding="utf-8"))
    raw_clusters = summary.get("divergence_clusters") or []
    clusters = [
        c for c in raw_clusters
        if include_incomplete or c.get("status") != "INCOMPLETE"
    ]

    clusters_dir = triage_out_dir / "clusters"
    prompts_dir = triage_out_dir / "prompts"
    clusters_dir.mkdir(parents=True, exist_ok=True)
    prompts_dir.mkdir(parents=True, exist_ok=True)

    # Collect all referenced IDs across clusters so we scan Sts2Model/Content only once.
    diff_cache: dict[str, Record] = {}
    all_ref_ids: set[str] = set()
    for c in clusters:
        ex_diff = c.get("example_diff_json")
        if ex_diff and (batch_out_dir / ex_diff).exists():
            d_obj = json.loads((batch_out_dir / ex_diff).read_text(encoding="utf-8"))
            diff_cache[c["signature"]] = d_obj
            cov = d_obj.get("coverage") or {}
            for k in ("cards_played_base", "cards_played_upgraded", "potions_used", "relics_present", "powers_observed", "monsters_encountered"):
                all_ref_ids.update(cov.get(k) or [])

    lean_hints = index_lean_content_hints(ROOT, target_ids=all_ref_ids)
    all_defs: dict[str, Record] = {}
    for bucket in ("cards", "relics", "potions", "powers", "monsters"):
        all_defs.update(cat[bucket])

    bundles: list[Record] = []
    for idx, c in enumerate(clusters, 1):
        cid = f"cluster_{idx:03d}"
        d_obj = diff_cache.get(c["signature"]) or {}
        cov = d_obj.get("coverage") or {}
        involved_ids = sorted(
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
            for item_id in involved_ids
            if item_id in all_defs
        ]

        trace_rel = c.get("example_trace")
        repro_cmd = (
            f"uv run python -m tools.Sts2Replay.differential analyze {batch_out_dir / trace_rel} --combat 1"
            if trace_rel
            else None
        )
        bundle = {
            "schema": "sts2.divergence-triage-bundle.v1",
            "cluster_id": cid,
            "signature": c["signature"],
            "status": c["status"],
            "count": c["count"],
            "example_ids": c["example_ids"],
            "repro_command": repro_cmd,
            "representative_spec": d_obj.get("spec"),
            "error": d_obj.get("error") or c.get("sample_error"),
            "first_divergence": d_obj.get("first_divergence"),
            "source_references": source_refs,
        }
        cpath = clusters_dir / f"{cid}.json"
        ppath = prompts_dir / f"{cid}.md"
        cpath.write_text(json.dumps(bundle, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

        prompt_lines = [
            f"# OMP DeepSeek 分歧归因任务：{cid}",
            "",
            f"- **Signature**: `{c['signature']}`",
            f"- **Status**: `{c['status']}` (`count={c['count']}`, examples: `{', '.join(c['example_ids'])}`)",
            f"- **Repro**: `{repro_cmd or 'N/A'}`",
            "",
            "## 首个分歧点（Observed = 真实 v0.115.0 `sts2.dll`，Predicted = Lean 模型）",
            "```json",
            json.dumps(bundle["first_divergence"] or {"error": bundle["error"]}, indent=2, ensure_ascii=False),
            "```",
            "",
            "## 相关原版 C# 与 Lean 文件线索",
        ]
        for ref in source_refs[:25]:
            lh = ", ".join(f"`{x}`" for x in ref["lean_hints"]) or "(搜索 ID)"
            prompt_lines.append(f"- `{ref['id']}` ({ref['kind']}): C# `{ref['csharp_source']}` | Lean {lh}")
        prompt_lines.extend(
            [
                "",
                "## 请输出诊断结论（不要直接修改文件）",
                "1. **分类**：`LEAN_BUG` / `UNMODELED_FEATURE` / `PROTOCOL_EXTRACTION_BUG` / `ORACLE_ADAPTER_BUG`",
                "2. **根因与行号证据**：分别给出 `reference/sts2/.../*.cs:L...` 和 `Sts2Model/.../*.lean:L...` 的精确行号对比",
                "3. **最小修复方案**：描述需要修改的 Lean/Python 逻辑以及应补充的回归 witness",
                "",
            ]
        )
        ppath.write_text("\n".join(prompt_lines), encoding="utf-8")
        bundles.append({"cluster_id": cid, "signature": c["signature"], "count": c["count"], "bundle_json": str(cpath), "prompt_md": str(ppath)})

    index = {
        "schema": "sts2.divergence-triage-index.v1",
        "source_batch_dir": str(batch_out_dir),
        "total_clusters": len(bundles),
        "clusters": bundles,
    }
    (triage_out_dir / "triage_index.json").write_text(json.dumps(index, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    return index


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="OMP + DeepSeek batch shard generator, spec validator, and divergence triager.")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--make-shards", action="store_true", help="Generate shard manifests & prompts from inventory/coverage gaps")
    mode.add_argument("--validate-specs", type=Path, help="Statically validate LLM-generated ScenarioSpec files or directory")
    mode.add_argument("--triage-divergences", type=Path, metavar="BATCH_OUT_DIR", help="Group DIVERGED results into triage bundles")

    parser.add_argument("--kind", choices=("cards", "relics", "potions", "powers", "monsters", "mixed"), default="cards")
    parser.add_argument("--coverage", type=Path, default=None, help="coverage_report.json to filter only uncovered items")
    parser.add_argument("--shard-size", type=int, default=15, help="Items per OMP shard")
    parser.add_argument("--max-shards", type=int, default=None, help="Optional cap on number of shards")
    parser.add_argument("--include-multiplayer", action="store_true", help="Include MultiplayerConstraint cards in shards")
    parser.add_argument("--out-dir", type=Path, default=None, help="Output directory for --make-shards or --triage-divergences")
    parser.add_argument("--clean-out", type=Path, default=None, help="Merged validated JSONL output for --validate-specs")
    args = parser.parse_args(argv)

    if args.make_shards:
        if args.out_dir is None:
            parser.error("--make-shards requires --out-dir")
        rep = make_shards(
            kind=args.kind,
            out_dir=args.out_dir,
            shard_size=args.shard_size,
            max_shards=args.max_shards,
            coverage_path=args.coverage,
            include_multiplayer=args.include_multiplayer,
        )
        print(json.dumps(rep, indent=2, ensure_ascii=False))
        return 0

    if args.validate_specs is not None:
        rep = validate_specs_path(args.validate_specs, clean_out=args.clean_out)
        print(json.dumps(rep, indent=2, ensure_ascii=False))
        return 0 if rep["invalid_count"] == 0 else 1

    if args.triage_divergences is not None:
        if args.out_dir is None:
            parser.error("--triage-divergences requires --out-dir")
        rep = triage_divergences(args.triage_divergences, args.out_dir)
        print(json.dumps(rep, indent=2, ensure_ascii=False))
        return 0

    return 2


if __name__ == "__main__":
    raise SystemExit(main())
