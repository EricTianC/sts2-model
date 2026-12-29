"""Select coverage gaps, hook contention groups and open signatures for focused OMP tasks."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

if __package__:
    from . import batch_coverage, campaign_store, repair, scenario_spec
else:
    import batch_coverage
    import campaign_store
    import repair
    import scenario_spec

Record = dict[str, Any]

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
            if not scenario_spec.card_is_multiplayer_only(d) and any(o.get("name") == hook for o in d.get("overrides") or []):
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
    cat = catalog or scenario_spec.load_catalog()
    obs = campaign_store.read_json(campaign_dir / "state" / "observed.json")
    sig_doc = campaign_store.read_json(campaign_dir / "state" / "signatures.json")
    sigs: dict[str, Record] = sig_doc.setdefault("signatures", {})
    flipped = campaign_store.sync_triage_report_status(campaign_dir, sigs)
    if flipped:
        campaign_store.write_json(campaign_dir / "state" / "signatures.json", sig_doc)

    buckets: dict[str, dict[str, int]] = obs["buckets"]
    unplayed: dict[str, Record] = obs.get("unplayed_targets") or {}

    if mode == "triage":
        target_dir = out_dir or (campaign_dir / "triage" / "prompts")
        target_dir.mkdir(parents=True, exist_ok=True)
        groups = repair.samples(campaign_dir, campaign_store.read_json(campaign_dir / "campaign.json"), sigs)
        open_sigs = sorted(
            (r for r in sigs.values() if r.get("status") == "OPEN"),
            key=lambda r: (-int(r.get("hit_count", 0)), r["sig_id"]),
        )[:max_tasks]

        tasks: list[Record] = []
        for srec in open_sigs:
            sid = srec["sig_id"]
            cpath = campaign_dir / "triage" / "clusters" / f"{sid}.json"
            bundle = campaign_store.read_json(cpath) if cpath.exists() else {}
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
            campaign_store.merge_coverage(buckets, campaign_store.read_json(snapshot).get("trusted_coverage", {}))
        target_dir = out_dir or (campaign_dir / "tasks" / "plugins")
        target_dir.mkdir(parents=True, exist_ok=True)

        zero_flags = [f for f in batch_coverage.BOUNDARY_FLAGS if f not in buckets.get("boundary_flags", {})]
        hook_groups = _build_hook_contention_groups(cat, buckets)
        uncov_cards = [
            cid for cid, d in sorted(cat["cards"].items())
            if cid not in buckets.get("cards_played_base", {})
            and not scenario_spec.card_is_multiplayer_only(d)
            and scenario_spec.card_has_on_play(d)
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
