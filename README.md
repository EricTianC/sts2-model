# sts2_ideal — 《杀戮尖塔 2》(Slay the Spire 2) Lean 4 逻辑建模核心库

面向 **Slay the Spire 2 (STS2) Mod 开发者**的纯 Lean 4 形式化逻辑建模核心库、独立不变量证明集与自动化回归验证工程，行为以本地反编译 C#（`reference/sts2/`）为准。静态目录已覆盖当前源码版本；行为模型持续完善中。详见[架构与扩展指南](docs/architecture.md)与[交接与续做路线图](docs/handoff.md)。

## 核心设计保障

- **纯粹 Lean 4.36.0 (`Std`)**：零 `Mathlib` 依赖。
- **四库严格单向分层**：`Sts2Model`（纯无 UI 引擎 + 原版内容库）、`Sts2Proofs`（12 个独立形式化证明模块）、`Sts2Tests`（`lake test` 回归套）与 `Sts2Sim`（种子 CLI 与回放 Worker）彼此严格解耦；外围工具与下游复盘/求解示例归档于 [contrib/](contrib/README.md)，绝不侵入核心库。
- **纯净可信证明内核**：`Sts2Model/`、`Sts2Proofs/`、`Sts2Tests/` 与 `Sts2Sim/` 代码主体无 `sorry`、自定义 `axiom` 或 `native_decide`。
- **一等续体 `EffectM` + 统一 718 `CardDef`**：支持选牌暂停、嵌套自动出牌与确定性回放。`instantiateCard` 覆盖全部 **718 张卡牌**（`v0.115.0`），**`718/718`（100% 全覆盖）**均具备基础与升级双变体可执行 `onPlay` 并经 [Cards/Verify.lean](Sts2Model/Content/Cards/Verify.lean) 纯内核定理 `allCardDefs_allModeled` 核证；严格区分未知卡牌（`.error`）与继承空实现的 `inheritsEmptyOnPlay`。`lake exe sts2sim --audit-card-programs` 逐张核对。
- **战斗牌实例**：支持 Dingy Dagger 按等级累加伤害、Compact 批量变换及新牌入战时的 Hex / Ringing 附着。见[升级规则](docs/modder_guide.md)与[牌堆语义](docs/architecture.md)。
- **统一私有状态 `InternalData` & O(1) `Registry`**：能力、遗物与卡牌的动态私有状态统一由按键严格排序的 [InternalData](Sts2Model/Model/InternalData.lean) 管理；[Content/Registry.lean](Sts2Model/Content/Registry.lean) 以 `Std.HashMap` 汇编 `vanillaEffectEnv` 与 `vanillaBehaviorRegistry`，新增内容无需修改核心引擎。
- **纯 Lean `lake test` 回归矩阵**：一键执行 **901 项**单元/见证测试与 **881 条**活跃语料（625 条原生 `v0.115.0` Micro、196 条自洽 `InternalContract`、60 条非引擎 `QUEUE_SET` 矩阵）；[Sts2Tests/Data/](Sts2Tests/Data) 中的 2,205 条 `v0.113.1` 历史合成向量保留原样，可通过 `lake exe sts2test --legacy` 独立诊断（重构路线见 [docs/verification_roadmap.md](docs/verification_roadmap.md)）。
- **现版本源码行为索引**：[model_behavior_inventory.json](docs/model_behavior_inventory.json) 记录 `v0.115.0` 卡牌（718）、遗物（316）、能力（303）、药水（68）与怪物（122）共 **1,527** 个具体模型的源码位置、基类与覆盖成员；配合轻量化 Roslyn 工具 [tools/Sts2VersionAudit/](tools/Sts2VersionAudit/Sts2VersionAudit.csproj) 的 `--diff` 用于版本追赶定位，不计为可执行覆盖。
- **通用局外流程与原版内容隔离**：[Sts2Model/Run/](Sts2Model/Run) 提供不依赖具体角色和幕的单人房间、队伍会话与结算规则，[Content/Characters/](Sts2Model/Content/Characters/Verify.lean) 与 [Content/Encounters/](Sts2Model/Content/Encounters/Ancients.lean) 分别承载全 6 名可玩角色的可复用 `CharacterTemplate` / `CharacterPoolData` 与 `AncientSpec` / Act 1–3 遭遇构造。
- **第三幕 Glory**：[27 只怪物](Sts2Model/Content/Monsters/Verify.lean)（含两只跨幕构装体）与 [18 个遭遇](Sts2Model/Content/Encounters/Glory.lean) 均已覆盖。`gloryActSpec` 支持幕抽签、首领发现顺序和双首领；`Expedition.startGloryEncounter` 启动已选定的单人战斗。
- **古神访问**：标准单人局可用 `Expedition.enterNativeAncient` 从幕房间表为[全部 8 位古神](Sts2Model/Content/Encounters/Ancients.lean)抽取选项，或用 `enterResolvedAncient` 重放已知选项。支持领取全部 **101 件单人古神遗物**，非法选项或附加参数严格报错。详见[调用约定](docs/modder_guide.md)。

---

## 目录导航

| 路径 | 说明 |
|---|---|
| [Sts2Model/Core/](Sts2Model/Core) | 定点十进制 `Dec`、枚举与位标志（含 `EncounterTag`）、`ModelId`、Bit-exact `SplitMix64` / `Xoshiro256**` / 纯内核 `xxh64String` / `Rng.forEncounter`、Fisher-Yates 洗牌与有序列表引理 |
| [Sts2Model/Model/](Sts2Model/Model) | `CardEnergyCost` / `CardInstance` / `PlayerPiles` / `PowerInstance` / `Creature` / `OrbQueue` / `Player` / `CombatState` / `RunState` / 18+9 `History` / `InternalData` |
| [Sts2Model/Hook/](Sts2Model/Hook) | 155 个原版钩子名录与快照迭代器、分组 `HookBehavior`、通用局外 `RunRelicBehavior` (`RunBehavior.lean`)、`ModHelper` 注册表与全部核心管线 |
| [Sts2Model/Command/](Sts2Model/Command) | `AttackCommand`、`CreatureCmd`（伤害、死亡与离场）、`CardCmd`（生成、变形与通知）、`CardPile`（战斗入堆）、`PowerCmd`、`OrbCmd`、`PlayerCmd`、`OstyCmd`、`ArrowCmd`、`HookEffects` |
| [Sts2Model/Mechanics/](Sts2Model/Mechanics) | Orbs (Defect)、Necrobinder (Osty / 双侧 Doom)、Regent (Stars/Forge)、Fool (Arrows)、Melody、Dread (`Dominion` / `Ascender's Bane`) |
| [Sts2Model/Multiplayer/](Sts2Model/Multiplayer) | 多玩家并发 `ActionQueueSet`（分玩家队列、选牌暂停、早发唤醒缓冲、取消标志）与 `PlayerChoiceSynchronizer` |
| [Sts2Model/Combat/](Sts2Model/Combat) | 单人、队伍与录像共用 [Driver](Sts2Model/Combat/Driver.lean) 驱动回合和选牌，支持重洗选牌和受击抽牌中途暂停恢复。怪物按[阵型](Sts2Model/Content/Encounters/Slots.lean)和在场名单行动，含等待复活的敌人。 |
| [NativeSort](Sts2Model/Core/NativeSort.lean) | 复现 .NET 卡牌预排序中同键实例的排列，供战斗复洗和局外随机升级使用 |
| [Sts2Model/Replay/](Sts2Model/Replay) | 关键帧 Seek / `forkTimeline` 分叉原语、纯内核 64 位 FNV-1a 校验和 (`Timeline.lean`) 与模块化外部 JSON Trace 协议 (`TraceCodec/`) |
| [Sts2Replay](tools/Sts2Replay/README.md) | 按网络实例号、牌名和升级等级对照五个战斗牌堆。[单人连续回放](tools/Sts2Replay/README.md#单人连续回放) 从种子和账号进度推演战斗、奖励、事件、营火、宝箱和商店。批量采集另审计请求、原生健康与录像完整性；单看 MATCH 不能确认起点正确。 |
| [Sts2Model/Run/](Sts2Model/Run) | 地图、房间、赔率与商店；[Acquisition](Sts2Model/Run/Acquisition) 管理永久物品与牌组，[Expedition](Sts2Model/Run/Expedition) 执行个人房间动作，[Party](Sts2Model/Run/Party) 与 `PartyCombat`、`PartyTreasure` 管理投票、按席结算和共享世界 |
| [Sts2Model/Catalog/](Sts2Model/Catalog) | 静态目录 `Relics` (316) / `Powers` (303) / `TemporaryPowers` (22) 与纯内核唯一性证明 (`Verify.lean`) |
| [Sts2Model/Content/](Sts2Model/Content) | 按卡池拆分的 **718/718 (100%)** `CardDef`（`allCardDefs_allModeled` 纯内核核证）、Powers（**`303/303`（100%）**：`281` 项注册于 `powerEntries` + `22` 项 [Temporary.lean](Sts2Model/Content/Powers/Temporary.lean)，经纯内核 `allCatalogPowers_perm`、`powerEntries_nodup` 与 `allCatalogPowers_modeled` 核证）、Relics（197 个战斗钩子条目、316 个局外条目，全量 **`316/316`（100%）** 经纯内核 `allCatalogRelics_modeled` 核证；`6/6` 角色初始遗物、`48/48` 职业遗物、共享池 `118/118` 与单人古神 `101/101` 全覆盖）、Potions（**68/68** + 1 钩子）、Monsters（`114` 只）、Characters（**6/6** 全角色）、Events（**`62/62`（100%）** 全部原版普通与共享事件：`Overgrowth 13/13`、`Underdocks 12/12`、`Hive 10/10`、`Glory 9/9`、`Shared 19/19`，均经纯内核定理与 `vanillaEventEntries_nodup` 核证）、Encounters（四幕池共 80 个遭遇与 8 位古神）、`CombatPools` 与 `HashMap` `Registry.lean` |
| [Sts2Proofs/](Sts2Proofs) | 12 个独立形式化证明模块（伤害管线、Hook 安全、牌堆守恒、能力系统、回合机与 AI 停机、多人确定性、角色机制、地图/赔率、并发时间线、房间不变量、队伍战斗、队伍结算） |
| [Sts2Tests/](Sts2Tests) | `lake test` 独立测试套：5 域入口、901 项单元/见证测试、881 条活跃语料与 `Data/*.tsv`（含 2,205 条 `Legacy v0.113.1` 向量） |
| [Sts2Sim/](Sts2Sim) | 种子 CLI 与回放 Worker (`lake exe sts2sim`)：`--worker`、`--seeded-start`、`--seeded-map`、`--seeded-replay`、`--audit-card-programs`、`--export-sample-trace`、`--inspect`、`--audit-run-history`、`--audit-act-map` |
| [tools/](tools) | 轻量化 Roslyn 版本差异审计器 [Sts2VersionAudit](tools/Sts2VersionAudit) 与游戏内全量录制 Mod [Sts2StateRecorderMod](tools/Sts2StateRecorderMod) |
| [scripts/](scripts) | `decompile_reference.py`（参考源码导出）与原版存档/历史只读审计测试 (`test_run_history_audit.py`、`test_act_map_audit.py`) |
| [tools/Sts2Replay/](tools/Sts2Replay/README.md) | 统一录制解析、原生 `sts2sim --worker` 战斗/单步差分、最小见证、批量扫描与时间线查看器 |
| [contrib/](contrib/README.md) | 下游参考示例（`ModTemplates`、`ReplayAnalyzerExample`） |
| [docs/](docs/architecture.md) | [架构与扩展指南](docs/architecture.md)、[交接与续做路线图](docs/handoff.md)、[无头差分验证路线图](docs/verification_roadmap.md)、[多 Agent 协作指南](docs/collaboration.md)、[行为覆盖现状](docs/card_extraction_status.md)、[Mod 指南](docs/modder_guide.md)、[源码与定理溯源](docs/traceability.md) |

---

## 从种子查看开局

```bash
lake exe sts2sim --seeded-start 05MF1ERX5VEU --a10 FOOL
lake exe sts2sim --seeded-start FJCF0ZF4J1M1 --dread SILENT FOOL IRONCLAD
lake exe sts2sim --seeded-start MJHXZR7MVPYZ --ascension 5 DEFECT
lake exe sts2sim --seeded-start 05MF1ERX5VEU FOOL
```

输入非空 ASCII 种子和角色 `IRONCLAD`、`SILENT`、`DEFECT`、`NECROBINDER`、`REGENT` 或 `FOOL`。输出 JSON 包含规范化种子、初始牌组与遗物、共享和个人遗物袋、三幕事件与遭遇队列、古神、首领及 `UpFront` 计数。`seed_u64` 用十进制字符串保留全部精度。

标准模式用 `--ascension 0` 至 `--ascension 10`（默认 A0，`--a10` 等价于 A10）。`--dread` 固定 A10，不等于标准 A10。两种模式都接受 1–4 个角色。`--blitz --ascension 0…5` 仅生成开局与房间队列，不支持地图或行动；Daily 需要每日修饰符，不能当作标准局启动。`players` 按席位排列，标准单人 A0 沿用顶层角色字段。种子 CLI 假定全部解锁、全部幕与首领已发现；实录差分使用账号进度。

`--seeded-start` 停在三幕房间生成后、首幕入幕前。要从 Neow 开始按席位提交动作，使用 [队伍重放](docs/modder_guide.md#队伍重放) `lake exe sts2sim --seeded-replay FJCF0ZF4J1M1 --dread - SILENT FOOL`，从标准输入读动作，输出当前房间、队伍、金币账目和随机流计数。

对照 `.sts2rec` 实录请用[单人连续回放](tools/Sts2Replay/README.md#单人连续回放)。它从种子、账号进度与玩家决定推演，不用下一场战斗快照或存档覆盖模拟状态。遇到中断重进房间时可传 `--resume`。

## 预览地图与路线

```bash
lake exe sts2sim --seeded-map 05MF1ERX5VEU 1 --a10 FOOL --path 3,0 0,1
lake exe sts2sim --seeded-map FJCF0ZF4J1M1 3 --dread SILENT FOOL IRONCLAD
```

种子后指定第 1、2 或 3 幕。省略 `--path` 时，`current` 为空，`next` 只列出起点。路径按“列,行”从起点依次填写。第一个示例走到第一行后可选 `1,2` 和 `0,2`。JSON 还包含所有节点与有序子边、首领、地图与开局随机流计数。非法步骤返回退出码 2。路线预览不触发进房或结算。

## 审计原版文件

```bash
lake exe sts2sim --audit-run-history /path/to/history.run
lake exe sts2sim --audit-act-map /path/to/current_run.save
```

- `.run` schema 9 核对录入的路线事实与跨点账目，不能导出地图边；`.save` schema 16 核对当前幕存图及已走的边，不能确认领过奖励或终局；两项审核都不重演战斗，不修改或上传原版文件。
- 实机验收参考：v0.107.1 的 SILENT 胜局三幕 17/16/15 点，47 次跨点余额相符；schema 16 存图当前幕索引 1、16 个已访问坐标与 15 条边。录制检视、单步与整场差分入口统一位于 [tools/Sts2Replay/](tools/Sts2Replay/README.md)。
- 战斗差分保留败北时的实际阵营与格挡。玩家侧末日处决后可先进入敌方回合再判负，照常清除格挡，但保甲钩子不再生效，怪物也不会行动。

---

## 从本机安装重建 C# 参考源码

Linux x86_64 / Windows x64，使用 Python 3.11+。当前基线锁定 **STS2 `v0.115.0` (`5b7e59a8`) / ILSpy `11.2.0.10050`**。输入是原版 `data_sts2_linuxbsd_x86_64/sts2.dll`（或对应平台目录），`release_info.json`、同目录的 `sts2.xml` 及依赖 DLL 必须留在原位。

```bash
# 替换为本机 Steam 游戏目录；若已有 reference/sts2，先输出并行候选
uv run python scripts/decompile_reference.py decompile "D:/SteamLibrary/steamapps/common/Slay the Spire 2" --output-name sts2-d09d48e5-ilspy

# 可选：从 GitHub Releases 下载自包含 GUI ZIP，并核对发布页的 SHA-256
uv run python scripts/decompile_reference.py gui
```

`reference/` 和 `.agent_works/` 均为本地目录，不提交程序集、工具包或反编译源码。

---

## 构建与验证命令

```bash
# 编译全量 Lean 4 模型库、独立证明集、种子 CLI 与回放 Worker 与测试执行器
lake build
lake build sts2test

# 一键运行全量纯 Lean 回归测试（901 项单元/见证 + 881 条活跃语料；旧 v0.113.1 语料用 `lake exe sts2test --legacy`）
lake test

# 验证零 sorry / axiom / native_decide
rg -n '(\baxiom\b|\bnative_decide\b|by\s+sorry|:=\s*sorry)' Sts2Model Sts2Proofs Sts2Tests Sts2Sim

# 检查全量 718 卡牌的双变体 OnPlay 建模覆盖
lake exe sts2sim --audit-card-programs

# 导出与脱机审计外部 JSON Trace 文件 (`schemaVersion = 1`)
mkdir -p .agent_works
lake exe sts2sim --export-sample-trace .agent_works/sample_trace.json
lake exe sts2sim --inspect .agent_works/sample_trace.json --verify --viewer 2 --seek 2

# 原版 .run / .save 只读审计回归测试
uv run python scripts/test_run_history_audit.py
uv run python scripts/test_act_map_audit.py

# 构建并运行轻量化 .NET 9 Roslyn 版本审计器（需本地 reference/sts2/ 生成清单元数据）
dotnet build tools/Sts2VersionAudit/Sts2VersionAudit.csproj --nologo
dotnet run --no-build --project tools/Sts2VersionAudit/Sts2VersionAudit.csproj -- --diff docs/model_behavior_inventory.json docs/model_behavior_inventory.json
```
