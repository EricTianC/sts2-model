# 黄金语料重构与无头差分验证体系路线图（Phases A–F）

本文档记录 `sts2_ideal` 升级至 STS2 **`v0.115.0`（`5b7e59a8`）** 后的下一阶段验证基础设施架构、已锁定技术决策及分阶段交付边界。

## 1. 核心分层与依赖边界

| 层级 | 组件 | 外部依赖 |
|---|---|---|
| **Tier 0** | `Sts2Model`、`Sts2Proofs`、`lake build` | 纯 Lean `v4.36.0`（`Std`，零 `Mathlib`、零 `sorry`/`axiom`/`native_decide`） |
| **Tier 1** | `Sts2Tests` 单元与见证（851 项） | 纯 Lean，离线确定性执行 |
| **Tier 2** | 离线语料重放（`InternalContract` 196 + `Micro` 685 + 未来 `VerifiedCorpus` / `Witnesses`）；`Legacy v0.113.1`（1,580 条，经 `--legacy` 独立诊断）；`Sts2CoreExtractor` / `Sts2StateRecorderMod` / `Sts2VersionAudit` | 纯 Lean / 零第三方 NuGet `.NET 9` / Python 标准库 |
| **Tier 3** | `tools/Sts2HeadlessOracle`（复用 MIT `YuuLuo/spirenet` `SpireHost` 的 `NullGodot` / `PatchLedger` / `Fidelity` / `Scheduling` / `NetworkGuard` / `HostSaveStore` / `VeteranProfile` 架构，内置 `MicroProbe` 与 `--worker`）、`tools/Sts2Replay/headless.py` | 本机合法 `sts2.dll` + 真实 `GodotSharp.dll` 及同目录运行库（只读引用，零磁盘改写、零 `Mono.Cecil`、零手写 GodotStubs、零提交游戏 DLL） |
| **Tier 4** | `tools/Sts2Fuzzer`（结构化枚举、覆盖度引导变异、双端反例缩减） | 本机 Tier 3 + Python 标准库 |
| **Tier 5** | Harness-Agnostic LLM 探索（只产 `ScenarioSpec` 与诊断，不裁决预期输出） | CLI / JSON 接口，不绑定特定供应商或框架 |

## 2. 已锁定的关键技术决策

1. **无头宿主路线（与 SpireAdvisor / SpireNet 主流一致）**：直接复用 MIT [YuuLuo/spirenet](https://github.com/YuuLuo/spirenet) `SpireHost` 的核心底层方案（见 `tools/Sts2HeadlessOracle/LICENSE.upstream-spirenet`）——只读加载本机真实 `sts2.dll` + 真实 `GodotSharp.dll`，通过 `NullGodot` 225 项计数 no-op thunk 表屏蔽原生引擎调用（零手写 `GodotStubs`、零 `Mono.Cecil`、零改写磁盘 DLL），并以 `PatchLedger` 强制保证 `Behaviour = 0` 与排序 SHA-256 指纹。
2. **共享状态提取**：从 `tools/Sts2StateRecorderMod/` 抽离零 Godot 依赖的 `tools/Sts2CoreExtractor/`，供实机 UI Mod、无头宿主与 `MicroProbe` 共用同一份 `sts2_ideal.recorder.v2` 状态与 RNG 提取契约。
3. **`TestMode.IsOn` 保真与长跑防护**：保留 `TestMode.IsOn = true` 跳过 UI 节点，同时采用 fail-closed 单指令 Harmony Transpiler（`GatePatch`）恢复 9 处受 `TestMode` 影响的真实原版分支（`MerchantPotionEntry.CalcCost` 商店 RNG 滚轮、`CallingBell`、`Cauldron`、`MerchantRoom.Exit`、`UpdatePlayerStatsInMapPointHistory`、`ActModel.GetRandomList`、`TryGetRoomTypeForTutorial`、`RollingBoulderPower` 逐目标伤害、`CreatureCmd.Kill` 自然战败 `OnEnded(false)`），并补齐 `HostSaveStore`、`VeteranProfile`、`NetLoadingHandle.Release`、`SaveManager.SaveRun` 泵步边界、`ActionExecutor.WaitForUnpause` 即时唤醒、`ActionQueueSynchronizer` 内联延续、`NetworkGuard` 与 `LivelockGuard`。
4. **语料治理原则**：严禁以 Lean 当前输出覆盖原版黄金预期。旧 `Sts2Tests/Data/*.tsv` 按 `InternalContract`（196）、`Micro`（685，由 `Sts2OracleProbe` 直调真 `sts2.dll` 自动复核）与 `Legacy v0.113.1`（1,580，保留原文、独立 `--legacy` 运行）分层管理；新正式语料带完整 provenance（版本、程序集 SHA-256、Oracle/补丁指纹、投影协议版本）。

## 3. 分阶段交付计划

- **Phase A（已完成）**：`v0.115.0` 核心建模/证明迁移零警告通过，`851/851` 单测全绿，旧 TSV 按层级隔离（默认 `lake test` 跑 851 单测 + 881 活跃语料，`--legacy` 透明报告 1,580 旧向量），文档基线对齐。
- **Phase B（MVP 已完成并升级至 SpireHost 主流底层架构）**：
  - 抽离零 Godot / 零 Harmony 的共享 `tools/Sts2CoreExtractor/`（`Sts2StateRecorderMod` 通过 `Sts2CoreExtractor.props` 保持单 DLL 部署，`27/27` 测试通过）。
  - 建成 `tools/Sts2HeadlessOracle/`（复用 MIT `YuuLuo/spirenet` `SpireHost` 的 `NullGodot` 225-thunk + `PatchLedger` + `GatePatch` 9 项 `Fidelity` 恢复 + 7 项 `Scheduling` 修复 + `HostSaveStore` + `VeteranProfile` + `NetworkGuard` + `LivelockGuard`，退役 `Sts2GodotStubs`；零 `Mono.Cecil`、零磁盘改写、`Behaviour = 0`、`failed_harmony_patches = []`、`network_attempts = 0`、`schema_health.ok = true`）：
    - **`--probe-micro`** 直调真 `v0.115.0` `sts2.dll` 重验 625 条活跃 Micro Tests（跳过 60 条含非引擎合成组合的 `QUEUE_SET`）：`595/625` 精确一致（`RNG_SEQ` 60/60、`RNG_SHUFFLE` 65/65、`RARITY_ODDS` 80/80 位精确、`DMG_PIPE` 100/100、`BLK_PIPE` 60/60、`CARD_COST` 80/80），其余 `30/30` 差异全部定位为旧 `Sts2Oracle` 与 `Sts2Model` 的 3 项共同语义误解（`CREATURE_DMG` 9 条：`CreatureCmd.cs:784-787` 玩家死亡同步击杀 Osty；`POWER_STACK` 21 条：`PowerStackType.Single` 仅影响 UI/属性方向且 `PowerCmd.Apply` 首次施加负层不自动移除）。
    - **`--worker`** + `tools/Sts2Replay/headless.py` 跑通单人全 6 角色（`IRONCLAD`、`SILENT`、`DEFECT`、`NECROBINDER`、`REGENT`、`FOOL`）Natural Run 与 Constructed Scenario（含 `CardSelectorStack.UseLocalSelector` + `PlayerChoiceSynchronizer.SyncLocalChoice` 选牌暂停/恢复），导出原生 `sts2_ideal.recorder.v2`（`.sts2rec`）直连 `tools/Sts2Replay/differential.py` + `lake exe sts2sim --worker`。
    - **Phase B 门禁结果**：6 角色 × 3 次进程内 `reset()` 隔离确定性 `18/18` 通过 + 跨进程原始字节确定性通过（`0 NONDETERMINISTIC`）；全战斗差分 `6/7 match`（`IRONCLAD` 14/14、`SILENT` 20/20 含选牌、`DEFECT` 15/15、`REGENT` 17/17、`FOOL` 11/11、`constructed:SILENT_SURVIVOR_CHOICE` 19/19）+ `1/7 diverged` 主动捕获真实 Lean 模型缺陷（`NECROBINDER` Osty 的 `combat_id` 原版按顺序分配 `2`，Lean 模型分配 `10`）；并与 `reference/state_recordings/` 中 9 份实机 `v0.115.0` 录像核对通过版本/结构校准（9 份均为 3 人局，单人实机逐动作对拍待单人 `v0.115.0` 实录或 Phase B.5 多人支持）。
- **Phase B.5（待排期）**：多人（2–4 人）与 `Dread` 无头支持；修复 Phase B 捕获的 4 项真实语义偏差（Osty `combat_id`、玩家死亡杀 Osty、`PowerStackType.Single`、`PowerCmd.Apply` 负层首施）。
- **Phase C**：落地 JSONL `VerifiedCorpus` 与 provenance、清理 `VectorEval.lean` 静默默认、在 `ReplayWorker.lean` 补 `Mechanics`/`Execution` 分层投影及 `mode="run"`（复用 `PartyReplay.lean` 跑通 `Seed-to-Seed` 差分）。
- **Phase D**：建设 `tools/Sts2Fuzzer/`（Natural Run + 合法 API Constructed Scenario + 观测驱动覆盖度 + 双端反例缩减晋升 `Witnesses`）。
- **Phase E**：开放 Harness-Agnostic LLM 探索 CLI。
- **Phase F**：升级 `Sts2VersionAudit` 记录类主体 AST 哈希与 `--diff --json`，联动新旧原版 DLL 实现三方差分与靶向重验。
