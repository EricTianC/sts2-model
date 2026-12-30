# AGENTS.md — `sts2_ideal` 开发与形式化验证协作规范

本文档面向在本仓库中协作的 AI Agent 与人类贡献者，约定工程边界、可信核（TCB）约束、原版语义规则、标准构建/测试命令及 Git 提交规范。

---

## 1. 项目定位与参考源码边界

- **目标**：为《杀戮尖塔 2》（Slay the Spire 2, STS2）Mod 开发者提供基于纯 Lean 4 的形式化逻辑建模核心库、独立定理证明集与自动化回归测试基准。
- **真相来源**：反编译 C# 参考源码位于本地解压目录 `reference/sts2/`（来源压缩包 `sts2.zip`）。
- **严格隔离规则**：
  - `reference/` 与 `sts2.zip` 均已在 `.gitignore` 中排除，**严禁**将其加入 Git 暂存区或提交至版本库。
  - 若需要重新解压，可通过 `nix run nixpkgs#unzip` 执行（不要在仓内保留额外临时解压产物）。

---

## 2. 不可违背的工程红线

1. **四库分离与严格单向分层**：
   - Lake 构建划分为四个独立目标（见 [lakefile.toml](lakefile.toml)）：`Sts2Model`（核心建模与原版内容库）、`Sts2Proofs`（形式化证明库）、`Sts2Tests` / `sts2test`（`lake test` 回归套）与 `Sts2Sim` / `sts2sim`（极简 CLI）。
   - 核心引擎层（`Core` → `Model` → `Hook` → `Command` → `Mechanics` / `Multiplayer` → `Combat` → `Replay` / `Run`）必须保持单向无环且与具体角色/卡牌内容解耦：
     - **严禁**任何核心引擎模块 `import Sts2Model.Content.*` 或在 `Sts2Model/Run/` 内硬编码具体角色（Silent）或具体古神/遭遇（Pael/Nonupeipe）。
     - **严禁** `Sts2Model/Replay/` 反向依赖 `Sts2Model/Run/`。
     - **严禁** `Sts2Model/` 导入 `Sts2Proofs.*`、`Sts2Tests.*`、`Sts2Sim.*` 或 `contrib/`。
   - 外围实验工具、复盘求解器与下游示例统一归档于 `contrib/`，不参与核心构建；新增原版卡牌/能力/遗物/药水/怪物/角色/遭遇一律落在 `Sts2Model/Content/` 下。
2. **纯 Lean 4.36.0 (`Std`) — 零 `Mathlib`**：
   - 工具链固定为 `leanprover/lean4:v4.36.0`（见 `lean-toolchain`），`lakefile.toml` 与 `lake-manifest.json` 不得引入 `Mathlib` 或任何第三方 Lake 依赖。
3. **零 `sorry`、零 `axiom`、零 `native_decide`**：
   - `Sts2Model/`、`Sts2Proofs/`、`Sts2Tests/` 与 `Sts2Sim/` 代码主体（注释之外）禁止出现任何 `sorry`、`axiom` 或 `native_decide`。
   - 核心证明经 `#print axioms` 检查，必须仅依赖 Lean 内置标准公理（`propext`、`Classical.choice`、`Quot.sound`）。
   - 大规模枚举列表（718 张卡牌 / 316 个遗物 / 303 个能力 / 68 药水 / 114 怪物）的 `Nodup` 证明不得回退到 `native_decide`；须沿用分块 `isStrictlySorted` + `strictlySorted_join` + 纯内核 `decide` 模式。
4. **零警告与零错误**：
   - `lake clean && lake build`、`lake build sts2test` 与 `dotnet build tools/Sts2VersionAudit/Sts2VersionAudit.csproj --nologo` 均须达到 **0 errors / 0 warnings**。
5. **轻量零外依测试与审计栈**：
   - `lake test` 直接执行全量 874 项 Lean 单元/见证测试及 881 条活跃语料（625 条原生 `v0.115.0` Micro、196 条自洽 `InternalContract`、60 条非引擎 `QUEUE_SET` 矩阵）；2,205 条历史 `v0.113.1` 合成向量以只读 `LegacyCorpus` 保留并可通过 `lake exe sts2test --legacy` 独立诊断（详见 [docs/verification_roadmap.md](docs/verification_roadmap.md)）。
   - `.NET 9` 版本审计工具 `tools/Sts2VersionAudit` 仅使用 SDK 内置 Roslyn，零第三方 NuGet 包；自动化脚本 `scripts/` 一律通过 `uv run python ...` 运行，仅使用 Python 标准库。
6. **回归失败绝不放宽断言**：
   - 当 `lake test` 中的任何单元测试或黄金向量出现不一致时，**必须立即核对 `reference/sts2/` 原版 C# 实现**并修复真实语义偏差，严禁修改断言阈值、重新导出覆盖错误黄金值或跳过用例。
7. **非交付物只存本地**：
   - 人工记录、交接、草稿、临时脚本与验证日志统一放在根目录 `.agent_works/`，不提交。

---

## 3. 代码结构概览

| 目录 / 文件 | 职责与对应范围 |
|---|---|
| `Sts2Model/Core/` | 定点十进制 `Dec`、`Enums`（含 `EncounterTag`）、`Ids`、Bit-exact `SplitMix64` / `Xoshiro256**` / 纯内核 `xxh64String` / `Rng.forEncounter` / `UnstableShuffle` (`Rng`)、`SortedList` |
| `Sts2Model/Model/` | `Cost`、`Card`、`Power`、`Creature`、`Orb`、`Player`、`State` (`CombatState` / `RunState`)、`History` (19+9 历史)、`InternalData` (统一键有序私有状态) |
| `Sts2Model/Hook/` | `Hook.cs` 全量 155 个钩子名录与快照 (`Registry`)、分组 `HookBehavior`、`RunBehavior` (`RunRelicBehavior` / `RunRelicRegistry`)、`ModHelper` 注册表、`Pipeline` |
| `Sts2Model/Command/` | `AttackCommand`、`CreatureCmd`、`CardCmd`、`PowerCmd`、`OrbCmd`、`PlayerCmd`、`OstyCmd`、`ArrowCmd`、`HookEffects` |
| `Sts2Model/Mechanics/` | `Orbs` (Defect)、`Necrobinder` (Osty / Doom)、`Regent` (Stars / Forge)、`Fool` (Arrow)、`Melody`、`Dread` |
| `Sts2Model/Multiplayer/` | 多人并发 `ActionQueueSet`（分玩家队列、选牌暂停/唤醒、取消标志）与 `PlayerChoiceSynchronizer` |
| `Sts2Model/Combat/` | 一等续体单子 `EffectM`、无头出牌/药水执行 (`CardExec`)、`GameAction` 队列、`MonsterAI` 无环状态机、`TurnLoop` |
| `Sts2Model/Replay/` | 关键帧 Seek / `forkTimeline` 与 64 位 FNV-1a (`Timeline`)、模块化外部 Trace JSON 线协议 (`TraceCodec/{Wire,Encode,Decode,Verify}`) |
| `Sts2Model/Run/` | 7 个通用局外引擎模块：`Map`、`Odds`、`Rewards`、`Merchant`、`Acquisition`、`Rooms`（含通用 `GrabBag` / `ActRoomSet` / `generateActRooms` / `prepareSpawnEntries`）、`Expedition` |
| `Sts2Model/Catalog/` | 静态目录 `Relics` (316) / `Powers` (303) / `TemporaryPowers` (22) 与 `Verify.lean` |
| `Sts2Model/Content/` | 统一 `CardDef` (718/718 100% 可执行 `onPlay`)、Powers (303/303 = `281` `powerEntries` + `22` `Temporary`)、Relics (316/316 100%)、Potions (68/68 + 1 钩子)、Monsters (114，四幕 100%)、Events (62/62 100%)、Characters (`SharedPools`, `6/6` 全角色 + `Verify`)、Encounters (四幕 80/80 + 8 古神) 与 `HashMap` O(1) `Registry` (`vanillaEffectEnv` / `instantiateCard`) |
| `Sts2Model.lean` | 核心库伞形导出模块；新增 `Sts2Model/**/*.lean` 后必须同步在此 `import` |
| `Sts2Proofs/` | 10 个独立形式化证明模块：`DamagePipeline`、`HookSafety`、`CardPiles`、`PowerSystem`、`TurnMachine`、`Determinism`、`Mechanics`、`MapTopology`、`ReplayTimeline`、`RoomInvariants` |
| `Sts2Tests/` | 独立测试套 (`lake test`)：5 域入口 (`Core`/`Combat`/`Cards`/`Replay`/`Run`)、`Corpus`、874 项单元/见证测试、881 条活跃语料与 `Data/*.tsv`（含 2,205 条只读 `Legacy v0.113.1` 向量） |
| `Sts2Sim/` | 极简可执行 CLI (`lake exe sts2sim`)：`--worker`、`--seeded-start`、`--seeded-map`、`--seeded-replay`、`--audit-card-programs`、`--export-sample-trace`、`--inspect`、`--audit-run-history`、`--audit-act-map` |
| `tools/` | `Sts2VersionAudit/`（Roslyn 行为索引与 `--diff`）、`Sts2CoreExtractor/`（零 Godot 共享状态/快照/FRM2 提取库）、`Sts2StateRecorderMod/`（游戏内实机录制 Mod）、`Sts2HeadlessOracle/`（借鉴 MIT `YuuLuo/spirenet` `SpireHost` 的零 `Mono.Cecil` / 真实 `GodotSharp.dll` `NullGodot` 无头原生 Oracle 与 `MicroProbe`） |
| `scripts/` | `decompile_reference.py`（本地 `sts2.dll` 反编译校验导出）、`test_run_history_audit.py`、`test_act_map_audit.py` |
| `tools/Sts2Replay/` | 统一录制读取/还原、实录协议翻译、原生 `sts2sim --worker` 战斗与单步差分、批量扫描、时间线查看器与测试 |
|`contrib/`|归档下游示例（`examples`），不参与默认核心构建|
| `docs/` | [架构指南](docs/architecture.md)、[交接与续做路线图](docs/handoff.md)、[无头差分验证路线图](docs/verification_roadmap.md)、[多 Agent 协作指南](docs/collaboration.md)、[行为覆盖现状](docs/card_extraction_status.md)、[Mod 指南](docs/modder_guide.md)、[源码与定理溯源](docs/traceability.md)与[行为清单](docs/model_behavior_inventory.json) |

---

## 4. 关键 STS2 原版语义约定（修改时务必保持一致）

- **数值精度分离**：
  - C# `System.Decimal` 逻辑一律通过 `Dec` 精确有理定点数建模，`Dec.truncate` 使用 `Int.tdiv` 向零截断。
  - 原版显式使用单精度浮点的赔率滚轮（`CardRarityOdds`）在 `Run/Odds.lean` 中保留双轨建模：`CardRarityOddsDec` 用于纯内核定量/区间定理，`CardRarityOddsF32` 用于 IEEE-754 `Float32.toBits` 位精确语义。
- **`ValueProp` 动力与穿甲隔离**：
  - 加减伤与格挡修正钩子必须严格检查 `props.isPoweredAttack` / `props.isPoweredCardOrMonsterBlock`；`ValueProp.unblockable` 跳过格挡吸收直接进入 `loseHpInternal`。
- **Hook 快照语义**：
  - 钩子执行先对监听者列表做快照（`snapshotCombatListeners` / `snapshotRunListeners`），每步前经 `isListenerAlive` 重检，从而天然跳过循环期间已移除实体且不回溯触发新增实体。
- **回合生命周期与行为边界**：
  - 新施加与叠加的持续时间状态不能混用；Poison 伤后仅存活时减层；Thorns 的无动力反伤不穿甲。Doom 仅覆盖敌侧处决。
  - `onPlay := none`（未建模，严格拒绝）与 `inheritsEmptyOnPlay := true`（明确继承原版空 `OnPlay`，仍走费用、关键词与归堆）严格区分。
- **费用计算早返回 (`Hook.cs:1626`)**：
  - `Hook.ModifyEnergyCostInCombat` 在 `originalCost < 0` 时直接返回原值，跳过战斗内全局钩子，最终再在外层截断为 `max 0`。
- **`ModHelper` 与目录边界**：
  - `ModPoolRegistry.concatModelsFromMods` 执行后永久冻结对应池（不可再注入）；`ModHookRegistry` 使用 C# `StringComparison.Ordinal` 等价字典序排序并去重。
  - 静态目录精确统计（STS2 `v0.115.0` / `5b7e59a8`）：`Cards = 718`、`Relics = 316`（排除非 `RelicModel` 的 `VakuuCardSelector.cs`）、`Powers = 303`（排除 4 个 `abstract` 基类 `TemporaryDexterityPower.cs` / `TemporaryFocusPower.cs` / `TemporaryStrengthPower.cs` / `TemporaryThornsPower.cs`）。

---

## 5. 标准构建、检验与环境说明

```bash
# 1. 构建全量 Lean 模型库、证明、测试驱动与极简 CLI
lake build
lake build sts2test

# 2. 一键运行 874 项 Lean 单元/见证测试 + 881 条活跃语料（历史 v0.113.1 语料用 `--legacy`）
lake test

# 3. 检查非注释 sorry / axiom / native_decide（仅应匹配文档说明，无真实代码命中）
rg -n '(\baxiom\b|\bnative_decide\b|by\s+sorry|:=\s*sorry)' Sts2Model Sts2Proofs Sts2Tests Sts2Sim

# 4. 验证关键定理仅使用标准公理
lake env lean --stdin <<'EOF'
import Sts2Model
import Sts2Proofs
#print axioms Sts2Model.Catalog.allRelics_nodup
#print axioms Sts2Model.Content.allCardDefs_nodup
#print axioms Sts2Model.Content.silentPotionPool_nativeOrder
#print axioms Sts2Model.Run.ancientEntryHp_le_maxHp
#print axioms Sts2Proofs.damage_block_hp_conservation
#print axioms Sts2Proofs.merchantRemovalPrice_step
EOF

# 5. CLI 审计与 Trace 校验
lake exe sts2sim --audit-card-programs
mkdir -p .agent_works
lake exe sts2sim --export-sample-trace .agent_works/sample_trace.json
lake exe sts2sim --inspect .agent_works/sample_trace.json --verify --viewer 2 --seek 2

# 6. 原生文件审计回归脚本
uv run python scripts/test_run_history_audit.py
uv run python scripts/test_act_map_audit.py

# 7. .NET 9 Roslyn 版本行为审计与差分化定位（可选，依赖本地 reference/sts2/）
dotnet build tools/Sts2VersionAudit/Sts2VersionAudit.csproj --nologo
dotnet run --no-build --project tools/Sts2VersionAudit/Sts2VersionAudit.csproj -- --inventory
dotnet run --no-build --project tools/Sts2VersionAudit/Sts2VersionAudit.csproj -- --diff docs/model_behavior_inventory.json docs/model_behavior_inventory.json
```

---

## 6. 变更协同与 Git 提交规范

- **改逻辑必同步**：
  1. 新增 `Sts2Model/` 子模块时同步更新 `Sts2Model.lean`；新增 `Sts2Proofs/` 或 `Sts2Tests/` 子模块时同步更新各自伞形文件；
  2. 修改或新增规则/不变量时同步补齐 `Sts2Proofs/` 定理与 `Sts2Tests/` 用例/黄金向量；
  3. 确保 `fnv1aString` 与 `xxh64String` 保持纯内核可归约（避免使用不可在 Lean 内核 `decide` 展开的 `@[extern]` `ByteArray` 函数）；
  4. 更新模块结构、定理名、计数或工具链后同步刷新 [docs/architecture.md](docs/architecture.md)、[docs/traceability.md](docs/traceability.md)、[docs/modder_guide.md](docs/modder_guide.md)、[docs/handoff.md](docs/handoff.md)、[docs/collaboration.md](docs/collaboration.md) 与 [README.md](README.md)。
- **提交风格**：采用常规语义化前缀与作用域（如 `chore:`、`feat(content):`、`refactor(arch):`、`test:`、`docs:`），按逻辑层做原子提交；每次提交前确认 `git status` 不含 `reference/`、`sts2.zip`、`.lake/`、`.agent_works/` 或 `.NET` `bin/`/`obj/` 产物。

---

## 7. 多人并行开发的附加约束

默认按实际问题直接开发、验证并分逻辑提交，不要求拆波次、建任务卡、按卡开分支或凑测试数量。第 1–6 节的工程、源码、证明和回归约束，以及下列第 1 条的严格错误处理，始终适用。按变更查阅[开发与验收清单](docs/collaboration.md)。

仅在多人或多个 Agent 同时认领同一仓库的内容任务时，按[并行协作约定](docs/collaboration.md#只有多人同时改同一仓库时)划分写入范围，并遵守第 2–5 条附加约束：

1. **严禁静默兜底与臆想防御（Strict Fail-Fast & YAGNI）**：仅按 `reference/sts2/` 真实逻辑建模；未知 ID、未建模行为、缺失命名 RNG 流与非法状态必须返回 `.error`，严禁添加 C# 中不存在的防御分支、兼容垫片（wrapper/shim）或 `getD default` 静默吞错。
2. **核心引擎默认只读**：`Sts2Model/{Core,Model,Hook,Command,Mechanics,Multiplayer,Combat,Replay,Run}/` 在内容任务卡中严禁修改；确需新增引擎原语时须提交 C# 行号依据并保持最小正交增量。
3. **测试硬预算（8–18 项/波次）**：每只核心怪物或机制组只编写 **1 个高信号端到端行为测试**；静态计数、`Nodup` 与覆盖完备性一律使用纯内核 `theorem ... := by decide`，严禁拆写机械碎测、严禁复测既有 881 条活跃语料已覆盖的基础管线、严禁修改 `Sts2Tests/Data/*.tsv` 或暴露仅测试用公开 API。
4. **证明预算与零 `rfl` 填充**：仅在新增/改动核心引擎原语或非平凡不变量时，在 `Sts2Proofs/` 补 **2–5 条实质性定理**（零 `sorry`/`axiom`/`native_decide`）；纯内容波次仅保留目录核证定理。
5. **防冲突文件边界**：严格在任务卡允许的独占文件内工作；`Sts2Model.lean`、`Content/Registry.lean`、`Monsters/Verify.lean`、`Sts2Tests.lean` 等汇聚文件**仅尾部追加**且禁止重排已有行（怪物清单须按 ID 严格字典序）。
