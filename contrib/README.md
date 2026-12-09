# `contrib/` — 归档外围工具与下游示例

本目录收录非核心主库的实验工具、离线查看器与下游参考示例，**不参与默认核心 Lake 构建与测试**（`Sts2Model`、`Sts2Proofs`、`Sts2Tests`、`sts2sim`）。

> [!NOTE]
> 以下外围示例及实验环境基于 v0.2.0 架构重构前的早期接口归档；若后续决定重新启用，请先将其引用的旧模块（如 `Sts2Model.Sim.*`、`Sts2Model.Proofs.*`、`Sts2Model.Run.Silent*`）迁移对接至当前的 `Sts2Model.Content.*`、`Sts2Model.Combat.EffectM` 与 `Sts2Proofs.*` 公共 API。

| 目录 | 来源 | 说明 |
|---|---|---|
| `timeline_viewer/` | 原 `tools/Sts2TimelineViewer/` | 基于 Web 的全量录制时间线检视器与 3 层无损压缩器 |
| `silent_rl/` | 原 `SilentRL.lean`、`SilentTraining.lean`、`check_silent_rl.py`、`silent_rl.md` | 固定课程单人猎手 JSONL 下游示例环境 |
| `observed_combat/` | 原 `ObservedCombat.lean`、`view_combat_replay.py`、`test_view_combat_replay.py`、`check_observed_survivor.py` | 实机战斗观测导出回放与离线查看脚本 |
| `examples/` | 原 `ModTemplates.lean`、`ReplayAnalyzerExample.lean` | Mod 开发者模板与局后迟打易伤/反事实求解下游参考 |
