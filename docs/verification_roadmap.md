# 黄金语料重构与无头差分验证体系路线图（Phases A–F）

本文档记录 `sts2_ideal` 升级至 STS2 **`v0.115.0`（`5b7e59a8`）** 后的下一阶段验证基础设施架构、已锁定技术决策及分阶段交付边界。

## 1. 核心分层与依赖边界

| 层级 | 组件 | 外部依赖 |
|---|---|---|
| **Tier 0** | `Sts2Model`、`Sts2Proofs`、`lake build` | 纯 Lean `v4.36.0`（`Std`，零 `Mathlib`、零 `sorry`/`axiom`/`native_decide`） |
| **Tier 1** | `Sts2Tests` 单元与见证（901 项） | 纯 Lean，离线确定性执行 |
| **Tier 2** | 离线语料重放（`InternalContract` 196 + `QUEUE_SET` 60 + **原生 `v0.115.0` `MicroProbe` 核证语料 `micro_v01150.tsv` 625 条** + `micro_v01150.provenance.json`）；只读 `Legacy v0.113.1`（2,205 条，经 `--legacy` 独立诊断）；`Sts2CoreExtractor` / `Sts2StateRecorderMod` / `Sts2VersionAudit` | 纯 Lean / 零第三方 NuGet `.NET 9` / Python 标准库 |
| **Tier 3** | `tools/Sts2HeadlessOracle`（复用 MIT `YuuLuo/spirenet` `SpireHost` 的 `NullGodot` / `PatchLedger` / `Fidelity` / `Scheduling` / `NetworkGuard` / `HostSaveStore` / `VeteranProfile` 架构，内置 `MicroProbe --export-verified` 与 `--worker`）、`tools/Sts2Replay/headless.py` | 本机合法 `sts2.dll` + 真实 `GodotSharp.dll` 及同目录运行库（只读引用，零磁盘改写、零 `Mono.Cecil`、零手写 GodotStubs、零提交游戏 DLL） |
| **Tier 4** | `tools/Sts2Replay/batch_oracle.py`（多进程常驻 Oracle+Lean 执行器、`sts2.scenario-spec.v1` 严格校验、零 LLM 结构化 Fuzzer、观测驱动语义覆盖度报告与分歧签名聚类） | 本机 Tier 3 + Python 标准库 |
| **Tier 5** | `tools/Sts2Replay/omp_shards.py`（Harness-Agnostic OMP DeepSeek 分片 Prompt 生成、`--validate-specs` 静态过滤与 `--triage-divergences` 聚类归因包） | CLI / JSONL 接口，不绑定特定供应商或框架 |

## 2. 已锁定的关键技术决策

1. **无头宿主路线（与 SpireAdvisor / SpireNet 主流一致）**：直接复用 MIT [YuuLuo/spirenet](https://github.com/YuuLuo/spirenet) `SpireHost` 的核心底层方案（见 `tools/Sts2HeadlessOracle/LICENSE.upstream-spirenet`）——只读加载本机真实 `sts2.dll` + 真实 `GodotSharp.dll`，通过 `NullGodot` 225 项计数 no-op thunk 表屏蔽原生引擎调用（零手写 `GodotStubs`、零 `Mono.Cecil`、零改写磁盘 DLL），并以 `PatchLedger` 强制保证 `Behaviour = 0` 与排序 SHA-256 指纹。
2. **共享状态提取**：从 `tools/Sts2StateRecorderMod/` 抽离零 Godot 依赖的 `tools/Sts2CoreExtractor/`，供实机 UI Mod、无头宿主与 `MicroProbe` 共用同一份 `sts2_ideal.recorder.v2` 状态与 RNG 提取契约。
3. **`TestMode.IsOn` 保真与长跑防护**：保留 `TestMode.IsOn = true` 跳过 UI 节点，同时采用 fail-closed 单指令 Harmony Transpiler（`GatePatch`）恢复 9 处受 `TestMode` 影响的真实原版分支（`MerchantPotionEntry.CalcCost` 商店 RNG 滚轮、`CallingBell`、`Cauldron`、`MerchantRoom.Exit`、`UpdatePlayerStatsInMapPointHistory`、`ActModel.GetRandomList`、`TryGetRoomTypeForTutorial`、`RollingBoulderPower` 逐目标伤害、`CreatureCmd.Kill` 自然战败 `OnEnded(false)`），并补齐 `HostSaveStore`、`VeteranProfile`、`NetLoadingHandle.Release`、`SaveManager.SaveRun` 泵步边界、`ActionExecutor.WaitForUnpause` 即时唤醒、`ActionQueueSynchronizer` 内联延续、`NetworkGuard` 与 `LivelockGuard`。
4. **语料治理原则**：严禁以 Lean 输出覆盖原版黄金预期。881 条活跃语料分为625 条原生 `v0.115.0` Micro、196 条自洽 `InternalContract`、60 条非引擎 `QUEUE_SET` 矩阵。`MicroProbe` 明确跳过后 60 条；2,205 条 `Legacy v0.113.1` 保留原文，只用 `--legacy` 独立诊断。新正式语料须记录版本、程序集 SHA-256、补丁指纹和投影版本。

## 3. 分阶段交付计划

- **Phase A（已完成）**：`v0.115.0` 核心建模/证明迁移零警告通过，`874/874` 单测全绿，旧 TSV 按层级隔离（默认 `lake test` 只计入单测及活跃语料，`--legacy` 透明报告 2,205 旧向量），文档基线对齐。
- **Phase B + B.1 语义修复与批量底座（已完成）**：
  - 抽离零 Godot / 零 Harmony 的共享 `tools/Sts2CoreExtractor/`（`Sts2StateRecorderMod` 通过 `Sts2CoreExtractor.props` 保持单 DLL 部署，`27/27` 测试通过）。
  - 建成 `tools/Sts2HeadlessOracle/`（复用 MIT `YuuLuo/spirenet` `SpireHost` 的 `NullGodot` 225-thunk + `PatchLedger` + `GatePatch` 9 项 `Fidelity` 恢复 + 7 项 `Scheduling` 修复 + `HostSaveStore` + `VeteranProfile` + `NetworkGuard` + `LivelockGuard`，退役 `Sts2GodotStubs`；零 `Mono.Cecil`、零磁盘改写、`Behaviour = 0`、`failed_harmony_patches = []`、`network_attempts = 0`、`schema_health.ok = true`），并在 `constructed_combat` 补齐 `draw_order`（在 `CombatSetUp` 快照前经原版 `CardPile.MoveToTopInternal` 置顶，确保与 Lean 100% 对齐）与 `keep_starting_relics`。
  - **修复全部 5 项由原生 `v0.115.0` `sts2.dll` 捕获的真实 Lean 模型语义 Bug**并补齐纯内核证明（`Sts2Proofs/{PowerSystem,TurnMachine}.lean`）：
    1. `CombatState.nextCreatureId` / `allocCreatureId` 与卡牌 `nextInstanceId` 隔离（`CombatState.cs:264-269`），修复 Osty/宠物/生怪 `combat_id` 顺序分配。
    2. `CreatureCmd.cleanupDeadPlayer`（`CreatureCmd.cs:780-787`）：玩家死亡同步清空球槽（容量归零）并击杀存活的 Osty。
    3. `PowerCmd.lean` 移除错误 `isFixedSingle` 钳制（`PowerStackType.Single` 仅影响 UI 与 `GetTypeForAmount`，`PowerCmd.cs:139,240` 仍正常累加）。
    4. `PowerCmd.installPower` 对齐 `PowerModel.cs:571`：首次 `Apply` 仅跳过 `modified == 0`，不调用 `ShouldRemoveDueToAmount`（仅 `ModifyAmount` 调用）。
    5. `EffectM.resolveEffectTargets .allAllies` 对齐 `MonsterModel.cs:449`（`CombatState.PlayerCreatures`），排除 Osty/Wuppy/Byrdpip 等非玩家宠物（防止怪物 Debuff 误挂到 Osty）。
  - 以 `--probe-micro Sts2Tests/Data/micro_v01150.tsv` 只读复核 625 条原生向量。费用由 `HasEnoughResourcesFor` 判断可支付性，再在一次性战斗上读取 `CardModel.SpendResources` 的返回值。不可支付向量表示假设结算时索取的资源，不是实际扣款差值，亦不证明出牌合法。
  - `AUDIT001` 冒烟覆盖六角色、Survivor、连续拾取后败北、Sea Glass 选两张和空选。健康证据按局取增量；Observer 补丁计入哈希。原生匹配不是 UI 校准：[单人原始实录](../tools/Sts2Replay/README.md#单人-ui-校准)按开局解锁状态和同动作逐帧比较。地图移动走原生投票队列，选牌挂起时保留执行器动作（`ActionExecutor.cs:139–157,211–224`、`GameAction.cs:137–148`，计入 Fidelity 账本）。展示差异单列，不提升为严格通过。
  - `TestMode.IsOn` 剩余边界：`CardSelectCmd.cs:815–817` 直接取 ScrollBoxes 的 `bundles[0]`；`CombatState.cs:639–648` 的 GodotTimerTask 走墙钟 `Task.Delay`；`RunManager.cs:525–542` 不启动 UI 校验追踪器。不能从普通单人战斗外推这些分支等价。
  - **批量运行与 OMP DeepSeek 协作底座就绪**：交付 `tools/Sts2Replay/batch_oracle.py`（多进程常驻 Oracle+Lean 执行器 + 零 LLM 结构化 Fuzzer + 观测语义覆盖度 + 签名去重；18 场景 2-worker 冒烟 25.9 秒跑完、`0 ORACLE_ERROR`、当场捕获 6 簇真实模型分歧）与 `tools/Sts2Replay/omp_shards.py`（`--make-shards` / `--validate-specs` / `--triage-divergences`），`tools/Sts2Replay` 全部 `26/26` 单测通过。
- **Phase B.5 / C / D / E / F（后续演进）**：
  - 消化 `batch_oracle.py` 与 OMP DeepSeek 批量探索发现的真实分歧簇（如首轮冒烟已捕获的 `INIT_MOVE`、MonsterAi RNG、`IMPALED_POWER` 等），并建立双端反例缩减晋升 `Regression Witnesses`。
  - [单人连续差分](../tools/Sts2Replay/README.md#单人连续回放)已覆盖 A0 铁甲战士（40 个检查点）、A10 静默猎手（383）、A5 故障机器人（280）与 A5 静默猎手跨幕、重进房间及通关（800）。1,503 个是四条标准局路线的检查点，不是独立对局。种子队伍测试覆盖多人及 Dread，但还需要真实多人和 Dread 连续实录验证。
  - 升级 `Sts2VersionAudit` 记录类主体 AST 哈希与 `--diff --json`，联动新旧原版 DLL 实现三方差分与靶向重验。
