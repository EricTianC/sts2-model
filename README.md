# sts2_ideal — 《杀戮尖塔 2》(Slay the Spire 2) Lean 4 逻辑建模参考项目

面向 **Slay the Spire 2 (STS2) Mod 开发者**的可执行 Lean 4 形式化建模与跨语言差分验证参考工程，行为以本地反编译 C#（`reference/sts2/`）为准。静态目录已覆盖当前源码版本；行为模型仍在补齐。

## 核心设计保障

- **纯粹 Lean 4.36.0 (`Std`)**：零 `Mathlib` 依赖。
- **核心与下游严格隔离**：核心 `Sts2Model/` 仅建模 STS2 原版逻辑、通用无 UI 时间线引擎（`TimedCombatHistoryEntry` / `seek` / `switchViewer` / `forkTimeline` / FNV-1a）与标准化外部 JSON Trace 协议（[TraceCodec.lean](Sts2Model/Replay/TraceCodec.lean)）；特定局后分析、What-If 对比与斩杀求解示例隔离于 [ReplayAnalyzerExample.lean](Sts2Model/Examples/ReplayAnalyzerExample.lean)，绝不反向侵入核心库。
- **纯净可信证明内核**：`Sts2Model/` 与 `Sts2Sim/` 的代码主体无 `sorry`、自定义 `axiom` 或 `native_decide`。
- **方案 C 全量静态目录与核证**：自动扫描并核证原版 **717 张卡牌**、**316 个遗物**（不含辅助类 `VakuuCardSelector`）、**304 个具体能力**（不含 4 个 `Temporary*Power` 抽象基类）以及 `Hook.cs` 全部 **154 个公开钩子**（`Nodup` 全数经纯内核 `decide` + `strictlySorted_join` 证毕）。
- **`.NET 9` ↔ Lean 4 差分验证**：19 族 2454 条确定性向量与双向 v1 JSON Trace 交接；固定用例分别核对两端。
- **统一卡牌出牌行为**：`vanillaEffectEnv` 每张卡只使用一份 `OnPlay` 程序：410 张由 Roslyn 提取，179 张手写，另有 128 张未注册。`lake exe sts2sim --audit-card-programs` 逐张检查基础与升级版并列出缺项。原版明确继承空 `OnPlay` 的牌正常走支付和归堆；缺程序或必需历史则严格停止。`--approximate` 仅用于探索，不能与 `--verify` 同用。见[卡牌提取清单](docs/tier2_cards.json)和[行为溯源](docs/traceability.md)；程序收录数不是完整行为覆盖率。
- **Fool 射击与旋律**：统一箭槽、伤害、按施加者的穿刺计数和拔箭；敌人逃跑时先回收箭，再移出战场，不走死亡钩子。`Rain Shot` 与 `Omnislice` 共用回执溅射，`Blossom Shot` 按回执施加 Stretch，`Recall` 先拔箭再选牌。`Cho Ki` 按原版重施 Stretch；`Lost Lute`、`Cascade` 和 `Havoc` 共用牌堆顶批次自动出牌。见[源码时序与缺口](docs/traceability.md#fool-箭槽射击与拔箭)。
- **统一战斗药水入口**：38 个原版 `OnUse` 程序从反编译源码生成，按实际目标结算，非法目标不消耗，未建模药水在严格回放中报错。
- **现版本源码行为索引**：[行为清单](docs/model_behavior_inventory.json)列出卡牌、遗物、能力、药水和怪物的 1527 个具体模型、源码指纹、基类与覆盖成员。用于定位未建模入口，不计为可执行覆盖。
- **显式单人整局模型**：[Expedition.step](Sts2Model/Run/Expedition.lean) 连接合法地图边、房间、战斗、金币/卡牌/药水奖励、换幕和终局。地图与遭遇由场景提供；A0 猎手可按已揭示 Epoch 构建原版候选池，再生成普通战和前两幕首领奖励。缺规则的奖励仍参与抽取，但不能作为已建模物品领取。
- **A0 单人猎手原版商店**：从已揭示 Epoch 生成原版候选池和开局遗物袋，按 Shops 流定价、抽取和打折。未建模商品仍可报价，购买时明确拒绝。
- **猎手单人跨战模型**：`lake exe sts2sim --replay-silent-victory` 从原版 A0 起始牌组经过三幕和七场战斗，由 Architect 确认整局胜利。跑的是一条已解析固定路线，不是任意种子的原版地图；[范围与来源](docs/silent_rl.md)区分核心模型、回放夹具和下游示例。

---

## 目录导航

| 路径 | 说明 |
|---|---|
| [Sts2Model/Core/](Sts2Model/Core) | 定点十进制 `Dec`、枚举与位标志、模型与实体 ID、Bit-exact `SplitMix64` / `Xoshiro256**` RNG 与 Fisher-Yates 洗牌 |
| [Sts2Model/Model/](Sts2Model/Model) | `CardEnergyCost` / `CardInstance` / `PlayerPiles` / `PowerInstance` / `Creature` / `OrbQueue` / `Player` / `CombatState` / `RunState` |
| [Sts2Model/Hook/](Sts2Model/Hook) | 154 个原版钩子目录与快照迭代器、统一 `HookBehavior` 接口、`ModHelper` 注册表与全部核心管线 |
| [Sts2Model/Command/](Sts2Model/Command) | `AttackCommand`、`CreatureCmd`、`CardCmd`、`PowerCmd`、`OrbCmd` |
| [Sts2Model/Combat/](Sts2Model/Combat) | 多人 `GameAction` 队列、`MonsterAI` 无环状态机、Hook 驱动的回合生命周期 |
| [Sts2Model/Multiplayer/](Sts2Model/Multiplayer) | 多人并发 `ActionQueueSet`（分玩家队列、选牌暂停、早发唤醒缓冲、取消标志）与 `PlayerChoiceSynchronizer` |
| [Sts2Model/Sim/](Sts2Model/Sim) | `EffectIR` 无头执行、统一原版卡牌行为入口与显式探索环境 |
| [Sts2Model/Replay/](Sts2Model/Replay) | 全 18+9 语义历史与通用步索引记录 (`History.lean`)、关键帧 Seek / `forkTimeline` 分叉原语与 64 位 FNV-1a 校验和 (`Timeline.lean`)、外部 JSON Trace 协议与审计 (`TraceCodec.lean`) |
| [Sts2Model/Mechanics/](Sts2Model/Mechanics) | Orbs (Defect)、Necrobinder (Osty/Doom)、Regent (Stars/Forge)、Fool (Arrows/Melodies)、Dread (`Dominion` / `Ascender's Bane`) |
| [Sts2Model/Run/](Sts2Model/Run) | `ActMap` DAG 拓扑、`CardRarityOdds` (`Dec` + `Float32`)、`UnknownMapPointOdds`、`RelicGrabBag`、`RunLoop` |
| [Sts2Model/Catalog/](Sts2Model/Catalog) | 自动抽取的 717 卡 / 316 遗物 / 304 能力目录与纯内核唯一性证明 (`Verify.lean`) |
| [Sts2Model/Proofs/](Sts2Model/Proofs) | 9 大主题证明集（伤害管线、Hook 安全、牌堆守恒、能力系统、回合机与 AI 停机、多人确定性、角色机制、地图/赔率、并发时间线 `seek`/`forkTimeline` 等价及 `TraceCodec` 无损往返/审计） |
| [Sts2Model/Examples/](Sts2Model/Examples) | 核心引擎展示（`VanillaShowcase.lean`、`ModTemplates.lean`、`TimelineShowcase.lean`）与独立下游复盘/求解参考项目（`ReplayAnalyzerExample.lean`） |
| [Sts2Sim/Main.lean](Sts2Sim/Main.lean) | 可执行仿真 CLI (`lake exe sts2sim`、`--timeline-demo`、`--export-sample-trace`、`--inspect`、`--diff`) |
| [DiffTest/Sts2Oracle/](DiffTest/Sts2Oracle) | 零依赖 `.NET 9` C# 差分参考预言机 |
| [tools/Sts2AstExtractor/](tools/Sts2AstExtractor) | 零第三方依赖 Roslyn 提取器，生成两端 Tier-2 表和审计 |
| [scripts/](scripts) | 静态目录抽取、`.NET 9` ↔ Lean 4 对拍与 [原版战斗观测查看器](scripts/view_combat_replay.py) |
| [docs/traceability.md](docs/traceability.md) | 完整 C# 源码溯源矩阵、全部已证定理清单与审计报告 |
| [docs/modder_guide.md](docs/modder_guide.md) | STS2 Modder 实战指南、模板改造手册与形式化避坑清单 |
| [AGENTS.md](AGENTS.md) | AI Agent 与贡献者工程红线、命令清单与 Git 协作规范 |

---

## 离线查看原版战斗观测

将原版回放读取器导出的 `native-observations.json` 路径作为输入。不接受原始 `.mcr` 或 Lean Trace，也不运行游戏或模拟器。

```bash
p=/path/to/native-observations.json
uv run python scripts/view_combat_replay.py "$p"
uv run python scripts/view_combat_replay.py "$p" --checkpoint 5
uv run python scripts/view_combat_replay.py "$p" --event 3
```

默认按原始顺序分别列出状态快照与录制事件。`--checkpoint` 和 `--event` 使用录制的 ID 或序号精确查找。出牌与恢复事件仅在单玩家录制中、执行号和出牌签名都吻合时链接到完成帧；链接不是事件发生瞬间的状态。末帧不是清理后状态，未录制的牌堆不等于空堆。`exactRoundtrip` 是导出器的报告，查看器不重新校验。

## 审计原版文件

```bash
lake exe sts2sim --audit-run-history /path/to/history.run
lake exe sts2sim --audit-act-map /path/to/current_run.save
uv run python scripts/check_observed_survivor.py CAPTURE_DIR
```

三种证据独立：`.run` schema 9 核对录入的路线事实与跨点账目，不能导出地图边；`.save` schema 16 核对当前幕存图及已走的边，不能确认领过奖励或终局；Survivor 脚本只比较归档的开场 `#1→#5` 与独立的 `#21→#22`，没有重演中间回合。不修改或上传原版文件。

实机验收：v0.107.1 的 SILENT 胜局三幕 17/16/15 点，47 次跨点余额相符；副本第二点金币加 1 即报错。schema 16 存图的当前幕索引为 1、16 个已访问坐标与 15 条边；只删除 `(3,0)→(4,1)` 即报首段断边。两份文件不同局，不拼接验收。

---

## 从本机安装重建 C# 参考源码

Windows x64，使用 Python 3.11+。当前基线锁定 **STS2 `v0.113.1` (`d09d48e5`) / ILSpy `11.2.0.10050`**。输入是 Mod 教程所用的原版 `data_sts2_windows_x86_64/sts2.dll`，不是录制 Mod 的 DLL，也不需要解包 `.pck`。`release_info.json`、同目录的 `sts2.xml` 及依赖 DLL 必须留在原位。

原版无 UI 玩法的规则以经版本核验的 `reference/sts2/` C# 及其调用链为唯一建模参照；反编译有歧义时回查同一 `sts2.dll` 的 IL。种子、解锁进度、玩家选择与服务器时间是输入。实机录制只用于独立验收状态和时序，不用下一帧推断规则或补齐模型状态；源码覆盖与实机覆盖分别记录。

```bash
# 替换为本机 Steam 游戏目录；若已有 reference/sts2，先输出并行候选
uv run python scripts/decompile_reference.py decompile "D:/SteamLibrary/steamapps/common/Slay the Spire 2" --output-name sts2-d09d48e5-ilspy

# 可选：从 GitHub Releases 下载自包含 GUI ZIP，并核对发布页的 SHA-256
uv run python scripts/decompile_reference.py gui
```

- **自动导出**：从 NuGet.org 拉取同版本官方 Native AOT `ilspycmd.win-x64`，验 SHA-256 后运行，不需要安装 .NET SDK 或全局工具。脚本校验游戏版本、`sts2.dll` / `sts2.xml` 的 SHA-256、MVID、33 个直接引用是否齐全，以及导出的 3,887 个 C# 文件的全树指纹。成功后才发布目录并写入 `decompilation.json`（含依赖与产物指纹）；不覆盖已有目录，不修改游戏安装。首次建库可省略 `--output-name`，直接生成 `reference/sts2/`。
- **手动复查**：解压 `.agent_works/ilspy/` 中验过摘要的 ZIP，启动 `ILSpy.exe`，打开本机原版 `sts2.dll`。在 C# 与 IL 视图交叉检查可疑方法；手动导出不替代脚本的基线校验。参见 [ILSpy 官方发布](https://github.com/icsharpcode/ILSpy/releases/tag/v11.2)、[命令行参数](https://github.com/icsharpcode/ILSpy/tree/v11.2/ICSharpCode.ILSpyCmd)与 [STS2 Mod 教程](https://tutorials.sts2modding.com/docs/02-install-view-source-and-patch/)。

`reference/` 和 `.agent_works/` 均为本地目录，不提交程序集、工具包或反编译源码。Steam 更新后，先核对新构建与候选源码，再更新锁定值；不要跳过校验或直接覆盖当前已核对的参考树。

---

## 构建与验证命令

```bash
# 编译 Lean 4 模型库、证明与可执行模拟器
lake build

# 验证零 sorry / axiom / native_decide
rg '\bsorry\b|\baxiom\b|\bnative_decide\b' Sts2Model Sts2Sim

# 100 项内置测试：原版规则、模板、目录、嵌套出牌、时间线、下游示例和跨房流程
lake exe sts2sim

# 由原版猎手起始牌组完整打完固定三幕路线，不读取存档
lake exe sts2sim --replay-silent-victory

# 输出基于核心无 UI 引擎构建的下游复盘/What-If/求解示例演示
lake exe sts2sim --timeline-demo

# 导出与脱机审计外部 JSON Trace 文件 (`schemaVersion = 1`)
mkdir -p .agent_works
lake exe sts2sim --export-sample-trace .agent_works/sample_trace.json
lake exe sts2sim --inspect .agent_works/sample_trace.json --verify --viewer 2 --seek 2

# 19 族 2454 条差分向量 + 双向 JSON 交接验证
dotnet build DiffTest/Sts2Oracle/Sts2Oracle.csproj --nologo
uv run python scripts/run_diff_test.py

# 原版观测与审计：匿名回归
uv run python scripts/test_view_combat_replay.py
uv run python scripts/test_run_history_audit.py
uv run python scripts/test_act_map_audit.py

# 从 reference/sts2/ 重新静态抽取全量目录并生成 Verify.lean
uv run python scripts/extract_catalog.py

# 从 reference/sts2/ 重建 Tier-2 Lean/C# 效果表及提取审计
dotnet build tools/Sts2AstExtractor/Sts2AstExtractor.csproj --nologo
dotnet run --no-build --project tools/Sts2AstExtractor/Sts2AstExtractor.csproj -- .
uv run python scripts/check_tier2_cards.py --check-continuation
```
