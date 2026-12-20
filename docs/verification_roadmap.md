# 黄金语料重构与无头差分验证体系路线图（Phases A–F）

本文档记录 `sts2_ideal` 升级至 STS2 **`v0.115.0`（`5b7e59a8`）** 后的下一阶段验证基础设施架构、已锁定技术决策及分阶段交付边界。

## 1. 核心分层与依赖边界

| 层级 | 组件 | 外部依赖 |
|---|---|---|
| **Tier 0** | `Sts2Model`、`Sts2Proofs`、`lake build` | 纯 Lean `v4.36.0`（`Std`，零 `Mathlib`、零 `sorry`/`axiom`/`native_decide`） |
| **Tier 1** | `Sts2Tests` 单元与见证（853 项） | 纯 Lean，离线确定性执行 |
| **Tier 2** | 离线语料重放（`InternalContract` 196 + `QUEUE_SET` 60 + **原生 `v0.115.0` `MicroProbe` 核证语料 `micro_v01150.tsv` 625 条** + `micro_v01150.provenance.json`）；只读 `Legacy v0.113.1`（2,205 条，经 `--legacy` 独立诊断）；`Sts2CoreExtractor` / `Sts2StateRecorderMod` / `Sts2VersionAudit` | 纯 Lean / 零第三方 NuGet `.NET 9` / Python 标准库 |
| **Tier 3** | `tools/Sts2HeadlessOracle`（复用 MIT `YuuLuo/spirenet` `SpireHost` 的 `NullGodot` / `PatchLedger` / `Fidelity` / `Scheduling` / `NetworkGuard` / `HostSaveStore` / `VeteranProfile` 架构，内置 `MicroProbe --export-verified` 与 `--worker`）、`tools/Sts2Replay/headless.py` | 本机合法 `sts2.dll` + 真实 `GodotSharp.dll` 及同目录运行库（只读引用，零磁盘改写、零 `Mono.Cecil`、零手写 GodotStubs、零提交游戏 DLL） |
| **Tier 4** | `tools/Sts2Replay/batch_oracle.py`（多进程常驻 Oracle+Lean 执行器、`sts2.scenario-spec.v1` 严格校验、零 LLM 结构化 Fuzzer、观测驱动语义覆盖度报告与分歧签名聚类） | 本机 Tier 3 + Python 标准库 |
| **Tier 5** | `tools/Sts2Replay/omp_shards.py`（Harness-Agnostic OMP DeepSeek 分片 Prompt 生成、`--validate-specs` 静态过滤与 `--triage-divergences` 聚类归因包） | CLI / JSONL 接口，不绑定特定供应商或框架 |

## 2. 已锁定的关键技术决策

1. **无头宿主路线（与 SpireAdvisor / SpireNet 主流一致）**：直接复用 MIT [YuuLuo/spirenet](https://github.com/YuuLuo/spirenet) `SpireHost` 的核心底层方案（见 `tools/Sts2HeadlessOracle/LICENSE.upstream-spirenet`）——只读加载本机真实 `sts2.dll` + 真实 `GodotSharp.dll`，通过 `NullGodot` 225 项计数 no-op thunk 表屏蔽原生引擎调用（零手写 `GodotStubs`、零 `Mono.Cecil`、零改写磁盘 DLL），并以 `PatchLedger` 强制保证 `Behaviour = 0` 与排序 SHA-256 指纹。
2. **共享状态提取**：从 `tools/Sts2StateRecorderMod/` 抽离零 Godot 依赖的 `tools/Sts2CoreExtractor/`，供实机 UI Mod、无头宿主与 `MicroProbe` 共用同一份 `sts2_ideal.recorder.v2` 状态与 RNG 提取契约。
3. **`TestMode.IsOn` 保真与长跑防护**：保留 `TestMode.IsOn = true` 跳过 UI 节点，同时采用 fail-closed 单指令 Harmony Transpiler（`GatePatch`）恢复 9 处受 `TestMode` 影响的真实原版分支（`MerchantPotionEntry.CalcCost` 商店 RNG 滚轮、`CallingBell`、`Cauldron`、`MerchantRoom.Exit`、`UpdatePlayerStatsInMapPointHistory`、`ActModel.GetRandomList`、`TryGetRoomTypeForTutorial`、`RollingBoulderPower` 逐目标伤害、`CreatureCmd.Kill` 自然战败 `OnEnded(false)`），并补齐 `HostSaveStore`、`VeteranProfile`、`NetLoadingHandle.Release`、`SaveManager.SaveRun` 泵步边界、`ActionExecutor.WaitForUnpause` 即时唤醒、`ActionQueueSynchronizer` 内联延续、`NetworkGuard` 与 `LivelockGuard`。
4. **语料治理原则**：严禁以 Lean 当前输出覆盖原版黄金预期。旧 `Sts2Tests/Data/*.tsv` 按 `InternalContract`（196）、`Micro`（685，由 `Sts2OracleProbe` 直调真 `sts2.dll` 自动复核）与 `Legacy v0.113.1`（1,580，保留原文、独立 `--legacy` 运行）分层管理；新正式语料带完整 provenance（版本、程序集 SHA-256、Oracle/补丁指纹、投影协议版本）。

## 3. 分阶段交付计划

- **Phase A（已完成）**：`v0.115.0` 核心建模/证明迁移零警告通过，`853/853` 单测全绿，旧 TSV 按层级隔离（默认 `lake test` 跑 853 单测 + 881 活跃语料，`--legacy` 透明报告 1,580 旧向量），文档基线对齐。
- **Phase B + B.1 语义修复与批量底座（已完成）**：
  - 抽离零 Godot / 零 Harmony 的共享 `tools/Sts2CoreExtractor/`（`Sts2StateRecorderMod` 通过 `Sts2CoreExtractor.props` 保持单 DLL 部署，`27/27` 测试通过）。
  - 建成 `tools/Sts2HeadlessOracle/`（复用 MIT `YuuLuo/spirenet` `SpireHost` 的 `NullGodot` 225-thunk + `PatchLedger` + `GatePatch` 9 项 `Fidelity` 恢复 + 7 项 `Scheduling` 修复 + `HostSaveStore` + `VeteranProfile` + `NetworkGuard` + `LivelockGuard`，退役 `Sts2GodotStubs`；零 `Mono.Cecil`、零磁盘改写、`Behaviour = 0`、`failed_harmony_patches = []`、`network_attempts = 0`、`schema_health.ok = true`），并在 `constructed_combat` 补齐 `draw_order`（在 `CombatSetUp` 快照前经原版 `CardPile.MoveToTopInternal` 置顶，确保与 Lean 100% 对齐）与 `keep_starting_relics`。
  - **修复全部 5 项由原生 `v0.115.0` `sts2.dll` 捕获的真实 Lean 模型语义 Bug**并补齐纯内核证明（`Sts2Proofs/{PowerSystem,TurnMachine}.lean`）：
    1. `CombatState.nextCreatureId` / `allocCreatureId` 与卡牌 `nextInstanceId` 隔离（`CombatState.cs:264-269`），修复 Osty/宠物/生怪 `combat_id` 顺序分配。
    2. `CreatureCmd.cleanupDeadPlayer`（`CreatureCmd.cs:780-787`）：玩家死亡同步清空球槽（保留容量）并击杀存活的 Osty。
    3. `PowerCmd.lean` 移除错误 `isFixedSingle` 钳制（`PowerStackType.Single` 仅影响 UI 与 `GetTypeForAmount`，`PowerCmd.cs:139,240` 仍正常累加）。
    4. `PowerCmd.installPower` 对齐 `PowerModel.cs:571`：首次 `Apply` 仅跳过 `modified == 0`，不调用 `ShouldRemoveDueToAmount`（仅 `ModifyAmount` 调用）。
    5. `EffectM.resolveEffectTargets .allAllies` 对齐 `MonsterModel.cs:449`（`CombatState.PlayerCreatures`），排除 Osty/Wuppy/Byrdpip 等非玩家宠物（防止怪物 Debuff 误挂到 Osty）。
  - **原生 `v0.115.0` Micro 语料核证**：经 `Sts2HeadlessOracle --probe-micro --export-verified Sts2Tests/Data/micro_v01150.tsv` 由真 `v0.115.0` `sts2.dll` 直接导出 `625/625` 条带完整密码学 provenance（`Sts2Tests/Data/micro_v01150.provenance.json`）的微测语料（零改动历史 TSV、绝不用 Lean 输出覆盖），默认 `lake test` 达 **`853/853` 单测 + `881/881` 活跃语料（含 `625/625` 原生 `v0.115.0` Micro）100% PASS**；`--diff-smoke` 全 6 角色 + 选牌达 **`7/7 match`（`112/112` 检查点 100% 一致，含 `NECROBINDER` 16/16）**。
  - 上述 7 个场景是历史基线。现在的 `--diff-smoke` 另含“连续领取选牌 → 指定遭遇 → 败北”场景，要求实际结算并完整匹配。新场景须用 `v0.115.0` 重新采集，不能沿用旧通过率。
  - **批量运行与 OMP DeepSeek 协作底座就绪**：交付 `tools/Sts2Replay/batch_oracle.py`（多进程常驻 Oracle+Lean 执行器 + 零 LLM 结构化 Fuzzer + 观测语义覆盖度 + 签名去重；18 场景 2-worker 冒烟 25.9 秒跑完、`0 ORACLE_ERROR`、当场捕获 6 簇真实模型分歧）与 `tools/Sts2Replay/omp_shards.py`（`--make-shards` / `--validate-specs` / `--triage-divergences`），`tools/Sts2Replay` 全部 `26/26` 单测通过。
- **Phase B.5 / C / D / E / F（后续演进）**：
  - 消化 `batch_oracle.py` 与 OMP DeepSeek 批量探索发现的真实分歧簇（如首轮冒烟已捕获的 `INIT_MOVE`、MonsterAi RNG、`IMPALED_POWER` 等），并建立双端反例缩减晋升 `Regression Witnesses`。
  - 多人（2–4 人）与 `Dread` 无头支持；在 `ReplayWorker.lean` 补 `Mechanics`/`Execution` 分层投影及 `mode="run"` `Seed-to-Seed` 局外差分。
  - 升级 `Sts2VersionAudit` 记录类主体 AST 哈希与 `--diff --json`，联动新旧原版 DLL 实现三方差分与靶向重验。
