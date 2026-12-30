# 贡献、派单与验收

动手前读 [AGENTS.md](../AGENTS.md) 和本页。选题见[维护者入口](handoff.md)，分层见[架构](architecture.md)，扩展示例见 [Mod 指南](modder_guide.md)。规则以本地 `reference/sts2/` 的 STS2 `v0.115.0`（`5b7e59a8`）C# 为准；[溯源表](traceability.md)用于定位，不能代替核对原文。

## 认领与交接

1. 先查[开放及草稿 PR](https://github.com/EricTianC/sts2-model/pulls)。已有负责人就接力，不平行重写。**一张卡、一个分支、一个小 PR**，默认基于最新 `main`。依赖尚未合入时从依赖分支派生，写明基线 SHA、目标分支和合入次序。单个内容波次只做一组机制或一幕装配，不混入跨幕扩展或无关重构。拆卡先更新依赖和负责人。
2. 按**状态转换**分工。跨单人、队伍、录像入口的同一规则及其见证由一人负责，适配器只负责外部输入和投影。只有文件不相交才能并行；共享写点、白名单不足或需要新原语时，先由集成者裁决再改。
3. 按逻辑层原子提交，使用 `feat(content):`、`test:`、`docs:` 等语义化前缀。中断前推送分支，更新 Draft PR。下表也是派给外部协作者的最小任务卡；交接时补齐最后一行。

| 必填项 | 写清什么 |
|---|---|
| 范围 | 卡号、负责人、分支与提交、依赖、基线与合入顺序；本次交付到哪个可观察阶段 |
| 依据 | `reference/sts2/…cs:行号`；谁在何时改变哪些状态，哪些相似操作不应触发；对应 Lean 写入点和保留理由 |
| 所有权 | 逐个列出独占编辑或新建、仅追加及禁止改动的文件，包括测试、证明、汇聚入口和文档；测试与证明预算、验收人 |
| 复现 | 规范化种子、按槽位排列的角色、模式和进阶、账号前提、动作、检查点与关键 RNG 计数。区分 C# 算例、实机、无头执行和 Lean 自检 |
| 交接 | 已接通和未接通的阶段、下一入口、实际执行的命令与结果、失败项和未核验组合；不要把计划写成结果 |

**探索不是修复授权。** [只读探索](omp_fuzz_runbook.md)不改源码、不构建、不提交。差分真实性审计与模型修复分开派单。按[修复手册](omp_repair_runbook.md)核对整组样本：仅可信、已归因的模型问题可签发；场景、协议、宿主、超时和未知问题不派给 Lean。共享规则修统一入口；原版一处保证而 Lean 多处补副作用时，先列出全部迁移与保留路径，结构缺口须单独批准。实现者不改裁判、预期、旧断言或账本。复验和结案由主控独立完成，不能凭一条录像或实现者自报通过。

## 文件与依赖边界

- 原版内容归 `Sts2Model/Content/`；下游示例和实验归 `contrib/`，不进入核心构建。内容卡默认只读 `Sts2Model/{Core,Model,Hook,Command,Mechanics,Multiplayer,Combat,Replay,Run}/`、其他幕和无关内容。先复用 `EffectM`、`InternalData`、`HookBehavior`、`RunRelicBehavior`、`ActRosterSpec` 和 `generateActRooms`，不另起调度器。确实无法表达时，在 PR 先给 C# 行号和理由，获准后以独立前置提交或首个提交加入最小通用原语，同步补证明。
- 保持四库单向无环：核心引擎不导入 `Content`，`Replay` 不导入 `Run`，`Run` 不硬编码角色、古神或遭遇，`Sts2Model` 不依赖证明、测试、模拟器或 `contrib/`。Lean 4.36.0 只用 `Std`，不加 Mathlib 或第三方 Lake 依赖。`fnv1aString`、`xxh64String` 保持内核可归约。版本审计只用 .NET 9 SDK 自带 Roslyn，不加第三方 NuGet；脚本限 Python 标准库，用 `uv run python`。
- 新模块同步导入各自的 `Sts2Model.lean`、`Sts2Proofs.lean`、`Sts2Tests.lean`，并接入对应测试域。并行时由集成者或明确指定的唯一写入者在**对应段尾追加**。这些伞形文件、`Content/Registry.lean`、`Content/Monsters/Verify.lean`、`Content/Relics/Run.lean` 的注册表、`Sts2Tests/{Combat,Run}.lean` 及溯源表不得重排、批改或顺手格式化。确需改已有汇总行，交集成者处理。
- 分支只更新受影响的规则、模块、定理或工具说明及本卡溯源行。总数、里程碑和跨文档基线由集成者统一刷新。草稿、临时脚本、日志和本地报告放 `.agent_works/`。禁止暂存或提交它们、原始录制、游戏 DLL、`reference/`、`sts2.zip`、`.lake/` 和 .NET `bin/`、`obj/`。

## 实现与高风险验收

所有分支、数值边界和随机消耗都要有原版依据。未知 ID、未建模行为、缺必需命名流、非法幕、房间或动作返回 `.error`，不产生后继状态。不得用 `getD default`、`catch`、空成功或通配分支吞错，不加原版没有的防御检查、兼容垫片、配置开关或预想中的抽象。`onPlay := none` 必须拒绝；仅原版确实继承空实现时可标 `inheritsEmptyOnPlay := true`，仍走费用、关键词与归堆。测试专用构造留在 `Sts2Tests/`，局部助手用 `private`，不向模型暴露绕过校验的入口。

按变更选择下列检查；比较转换发生时的状态，而不只看终局。

- **局外与模式**：分别验收标准 A0–A10、恐惧 A10 与闪击 A0–A5，各分单人和 2、3、4 人。用 `Core.RunConfig` 按累积门槛验收，标准 A10 不挂恐惧模型；恐惧另查共享领域与逐席跨幕诅咒。六角色可选，复用参数化见证，不穷举排列。按阶段查共享袋一次、个人袋逐席、独立地图流与房间游标、完整有序投票和个人结算。地图预览不重抽房间或遗物袋；原始路径不能当最终地图。涉及终局时查末幕双首领、建筑师、胜败账目和最后的各流计数。
- **自订、每日与进度**：区分无修饰符和关闭自订模式。逐一核对选项顺序、互斥、跨角色池、解锁和教学发牌。每日只给日期和席位数，不能把一端抽好的阵容复制到另一端。闪击核对线性推进、领取次数和嵌套结算。自然局命令、构造战斗、UI 录制、本地多进程联机分账。
- **随机流与监听者**：局外、战斗、玩家各自推进生成牌、药水、费用、选牌、洗牌、目标、变换等命名流，不互相借用。原版单元素仍抽样时也须消费。监听者先取快照，逐项复查存活，不回溯触发新成员。核对原版定点截断、显式 `Float32`、`ValueProp` 动力和穿甲边界；负原费跳过全局改费，在外层截断。
- **入堆、生成与变换**：按 [CardPile](../Sts2Model/Command/CardPile.lean) 区分 `addToCombatPile` 的实际插入和 `enterCombatPile` 的首次登记，箭槽等副作用先于通知；移除、原地重排和战前克隆不是入堆。逐张与整批分别对照抽样、实例分配、网络登记、递归监听和最终位置。不能按卡名找回实例、从可见牌猜游标或以全局分配次数代替网络编号。`StableShuffle` 不保证同键相对顺序，保留复洗前原序（尤其前三张），比较 `combat_card_index` 和随机流，而非只比牌名。
- **选择与续体**：单人、队伍与录像共用 [Combat.Driver](../Sts2Model/Combat/Driver.lean)。策略只提动作，由当前席位的实际决策域复核；排队出牌执行前再判合法性。区分 `canSkip`、空选、私有选择与自动恢复：同步空选仍占编号，私有选择不占。自动出牌沿 `CardTask` 恢复，不代答或补结束指令；全部钩子和 `BeforeFlush` 决定换边。查 Play 中的预留实例、恢复后的候选与下一选择编号、末个挂起席位恢复前后的牌堆与换边次数；受击抽牌直通与分段恢复的命中历史应一致。见[抽牌与变换](../Sts2Tests/PowerWave6DTests.lean)、[跨堆顺序](../Sts2Tests/Wave2ATests.lean)。
- **召唤与选招**：按[遭遇完整阵型](../Sts2Model/Content/Encounters/Slots.lean)查 `slot_name`、`Niche`、创建 ID、加入、选目标与出手顺序。录像保留 `encounterEntry`，独立 Trace 保留 `encounterSlots`。不从当前成员推空位、不按怪物 ID 重排或为缺槽位补随机分支。对条件意图，在公布前后分别施加同一变化，比较 `MonsterAi` 流、公布和实际执行。留场复活要分出手前后死亡；不能按招式名或可命中性筛行动名单，也不在招式或复活效果中手推 AI。
- **死亡与离场**：对照 `CreatureCmd.KillWithoutCheckingWinCondition`，由 `resolveConfirmedDeath` 统一处理；内容仅提供保留、复活等钩子，不在投影层隐藏零血敌人。核对回调时成员是否仍在场、嵌套攻击、免死、原目标与转移目标回执、末日和溅射、离场后召唤编号。玩家监听停用会影响改费，即使已为零也要比逐牌临时修正。分别查最后一人死亡、队友存活和免死；同击杀死玩家与 Osty 时逐席核对通知，不能等同于处决后递归清理活着的 Osty。
- **终局**：守卫放在相应命令，不提前中断整段效果。分别验收“同一监听快照中途击杀”和“下一批开始前已击杀”，直接执行与选牌后恢复都要检查。阶段一灼伤已判负时不换边；玩家侧 Doom 在 `AfterSideTurnEnd` 处决，普通换边后查敌方格挡清理和待败消费。连同治疗、抽牌、随机流、免死前奖励与战后领取分别在其生效处检查。
- **采集**：用目标版 `STS2_DATA_DIR` 重建 Oracle 并按[无头差分指南](../tools/Sts2Replay/README.md)跑 `--diff-smoke`。连续拾取选择在 `combat_setup` 前闭合，`draw_order` 须适用于拾取后的牌组，胜败均需 `combat_ended`。旧单步缺游标就从开场重放，不算独立通过。缺帧、过期应答或把强制选择录成跳过时保留原档并按原请求重录，不补索引、不抬高旧证据等级；若改变了构造约束，按新场景统计。

提交还原度证据时，附上**匹配的最低粒度**：输入、程序身份、原生轨迹摘要、步号或帧号、触发前提和观察到的变化。可先查[逐项索引](fidelity_v01150.tsv)，再按[复验流程](../tools/Sts2Replay/README.md#逐项证据与盲测)从原始记录重验。只增加一个被动钩子的出现次数不构成因果对照。

盲测开始前写清范围、判定和停止条件。失败时保留原批结果，修复后用原输入和相反条件做定向回归，不能替换失败样本。若要给新构建签发独立验收结论，另行预登记并重新抽样；否则明确标记“仅回归，未独立验收”。

## 测试与证明预算

- **单个内容波次 PR 新增 8–18 项行为测试**，派单可收紧到 8–16 项。超过上限先合并或拆卡，超过 20 项还须在 PR 说明原因。每只复杂怪物或一组共享机制用一个端到端用例合并正常循环、进阶门槛、特殊状态、触发时点、RNG 与关键拒收。参照[遭遇见证](../Sts2Tests/OvergrowthWave2CTests.lean)。不按 getter、字段或枚举拆测，不复测已有伤防、Artifact、费用、随机数与洗牌基础管线。新增 `decide` 和测试总耗时保持秒级。
- **纯内容只补目录核证**。长度、排序、`Nodup`、良构与覆盖在 `Verify.lean` 或模块末尾用纯内核 `by decide` 等证明，不写运行时遍历或另堆 `Sts2Proofs`。怪物各分组按 ID 严格字典序，保持 `isStrictlySorted` 和分块互异证明；能力、遗物沿用注册表分块与 `nodup_of_sortStr`，不为排序改变原版抽样顺序。
- **新增或改动核心原语、非平凡不变量**时，在 `Sts2Proofs/` 补 **2–5 条实质定理**，例如守恒、单调性、安全边界或确定性，不用常量 `rfl` 凑数。每条新增定理核对公理依赖。
- **`Sts2Tests/Data/*.tsv` 只读**。单元、见证或语料失败先查同版 C#，修真实偏差；不覆盖黄金值、不跳过或放宽断言。历史语料用 `lake exe sts2test --legacy` 单独诊断，不计入默认通过数。证据分级见[验证说明](verification_roadmap.md)。

## 合入门槛

由交付负责人在仓库根目录实际执行并附结果；干净构建在独立工作区先 `lake clean`，不清理他人的构建目录。编译、linter 和测试**零错误、零警告**，全部单元、见证及活跃语料通过。

```bash
lake build && lake build sts2test && lake test
rg -n '\b(sorry|axiom|native_decide)\b' Sts2Model Sts2Proofs Sts2Tests Sts2Sim *.lean
rg -n '^\s*import\s+Sts2Model\.Content\b' Sts2Model/{Core,Model,Hook,Command,Mechanics,Multiplayer,Combat,Replay,Run}
rg -n '^\s*import\s+Sts2Model\.Run\b' Sts2Model/Replay
rg -n '^\s*import\s+(Sts2Proofs|Sts2Tests|Sts2Sim|contrib)\b' Sts2Model Sts2Model.lean
git status --short
git diff HEAD -- Sts2Tests/Data/
```

第一条搜索仅允许注释命中，其余搜索应无命中（`rg` 无匹配返回 1）。另查相对 PR 基线的完整差异，含已提交内容：白名单、汇聚段、目录顺序、静默兜底、测试预算和原断言逐项复核；语料无差异，交付工作区干净。新增定理用实际全名替换下例并附输出，只允许 `propext`、`Classical.choice`、`Quot.sound` 的子集：

```bash
lake env lean --stdin <<'EOF'
import Sts2Model
import Sts2Proofs
#print axioms Sts2Proofs.decision_submit_admitted
EOF
```

涉及卡牌、外部 Trace、存档审计或版本工具时，按改动运行对应检查。卡牌审计核对基础与升级变体均无缺项，不只看退出码；Trace 用严格校验，不以近似回放代替。版本工具构建也须零警告、零错误。

```bash
lake exe sts2sim --audit-card-programs
mkdir -p .agent_works
lake exe sts2sim --export-sample-trace .agent_works/sample_trace.json
lake exe sts2sim --inspect .agent_works/sample_trace.json --verify --viewer 2 --seek 2
uv run python scripts/test_run_history_audit.py
uv run python scripts/test_act_map_audit.py
dotnet build tools/Sts2VersionAudit/Sts2VersionAudit.csproj --nologo
```
