# `sts2_ideal` 架构与扩展指南（v0.2.0）

本文档说明经过五阶段架构重构后的纯 Lean 4.36.0（零 `Mathlib`、零 `sorry`/`axiom`/`native_decide`）核心代码组织、单向分层边界、`EffectM` / `InternalData` / `CardDef` 核心抽象以及新增游戏内容的标准流程。

---

## 1. 四库分离与严格单向分层

`Core.RunConfig` 统一模式和进阶。`RunState.config` 和 `CombatState.config` 投影同一对字段，机制使用 `has` 判断命名进阶，战斗数值用 `meets` 解释阈值。Blitz 顺序不同，不能直接比较标准等级。

[prepareRunRequest](../Sts2Model/Content/Encounters/SeededRun.lean) 接收种子、模式和有序席位，或每日日期与人数。`none` 表示非自订，`some []` 表示自订但没勾选修饰符，两者的种子处理不同。[内容层](../Sts2Model/Content/Modifiers/)校验资格、排序并编译为 [RunRules](../Sts2Model/Model/Modifier.lean)。`Run` 只消费规则值和已构造的池。账号输入区分首局、已解锁和已发现；未传账号表示完全解锁，不代表空档。

`act_selection` 独立决定首幕。`UpFront` 依次处理共享袋、逐席个人袋、共享古神、三幕队列和 A10 末幕第二首领。每席独有 `PlayerRngSet`。`SeededRun.begin` 负责入幕；给定外部地图的 `toExpedition` 仅接受标准单人，不能替代自然入幕。

[lakefile.toml](../lakefile.toml) 将仓库划分为四个职责隔离的 Lake 构建目标：

| Lake 目标 | 类型 | 职责与依赖边界 |
|---|---|---|
| `Sts2Model` | `lean_lib` | 核心规则引擎 + 局外状态机 + 原版静态/行为内容库（零 `Sts2Proofs` / `Sts2Tests` / `Sts2Sim` / `contrib/` 导入） |
| `Sts2Proofs` | `lean_lib` | [独立证明模块](../Sts2Proofs.lean)（单向依赖 `Sts2Model`，不参与运行时体积） |
| `Sts2Tests` / `sts2test` | `lean_lib` / `testDriver` | `lake test` 一键执行 Lean 单元/见证测试 + 881 条活跃语料（`Sts2Tests/Data/*.tsv` 另保留 2,205 条 `Legacy v0.113.1` 向量供 `--legacy` 诊断） |
| `Sts2Sim` / `sts2sim` | `lean_lib` / `lean_exe` | 种子开局、选路和队伍动作 CLI；常驻 `--worker` 处理战斗、单步与整局回放；Trace 导出/校验、卡牌与原生 `.run`/`.save` 审计 |

严格无环依赖顺序如下：

```mermaid
flowchart TD
    Core["Core (Dec / Enums / Ids / Rng / SortedList)"]
    Model["Model (Cost / Card / Power / Creature / Orb / Player / State / History / InternalData)"]
    Hook["Hook (Registry · Behavior · RunBehavior · Pipeline · ModHelper)"]
    Command["Command (Attack / Creature / Card / Power / Orb / Player / Osty / Arrow / HookEffects)"]
    Mechanics["Mechanics (Orbs / Necrobinder / Regent / Fool / Melody / Dread)"]
    Multiplayer["Multiplayer (ActionQueueSet · PlayerChoiceSynchronizer)"]
    Combat["Combat (EffectM · CardExec · GameAction · MonsterAI · TurnLoop)"]
    Replay["Replay (Timeline · TraceCodec/{Wire,Encode,Decode,Verify})"]
    Run["Run (地图与房间 · Acquisition · Expedition · Party · PartyCombat · PartyTreasure · Decision · CombatSearch)"]
    Content["Content (Cards/* · Powers/* · Relics/* · Potions/* · Monsters/* · Characters/* · Events/* · Encounters/* · Modifiers/* · CombatPools · Registry)"]
    Proofs["Sts2Proofs (独立证明模块)"]
    Tests["Sts2Tests (单元/见证 + 881 活跃语料 / 2,205 Legacy)"]
    CLI["Sts2Sim (sts2sim 种子 CLI 与回放 Worker)"]

    Core --> Model --> Hook --> Command --> Mechanics --> Combat
    Command --> Multiplayer --> Combat
    Combat --> Replay
    Combat --> Run
    Model --> Content
    Hook --> Content
    Command --> Content
    Combat --> Content
    Run --> Content
    Content --> Proofs
    Content --> Tests
    Content --> CLI
    Replay --> CLI
    Run --> CLI
```

关键隔离红线：
- **Engine 与 Content 彻底分离**：`Core`、`Model`、`Hook`、`Command`、`Mechanics`、`Multiplayer`、`Combat`、`Replay`、`Run` 一律不得 `import Sts2Model.Content.*`；新增或修改单张卡/遗物/能力/角色仅重编 `Content/` 对应小文件与 `Registry.lean`。
- **`Run` 与具体角色/幕解耦**：地图、赔率与房间队列决定可达位置和候选；获取、房间与队伍模块执行动作。具体角色池、遭遇与事件效果参数由 [Content](../Sts2Model/Content) 提供。`Replay` 不导入 `Run`，实录协议和跨域投影属于 `Sts2Sim`。
- **`Replay` 与 `Run` 解耦**：`Sts2Model/Replay/` 不依赖 `Sts2Model/Run/`。

---

### 对局执行边界

按表中顺序定位问题。上游的状态若已不一致，先查它的写入点，不在下游改投影来消除差异。

| 顺序 / 风险 | 规则所有者与检查点 | 验证约束 |
|---|---|---|
| 1 · 高：持久状态 | [Acquisition](../Sts2Model/Run/Acquisition) 的 Lifecycle 管存续状态，Navigation 管路线，Cards 与 DeckEffects 管永久牌身份、筛选和批量效果；[获取入口](../Sts2Model/Run/Acquisition.lean) 处理遗物与连锁结算。 | 先分清永久牌、战斗副本和网络编号。重复牌按实例区分；不要按模型名回写。 |
| 2 · 高：战斗交接 | [Driver](../Sts2Model/Combat/Driver.lean) 管动作、选择与回合屏障；单人和队伍都经 [combatRngs](../Sts2Model/Run/Expedition/Battle.lean) 提交目标及八条命名流。 | 缺流即报错。上游、未知房间和宝箱流不随战斗写回。见 `party_combat_streams`。 |
| 3 · 高：合法选择 | [Expedition.step](../Sts2Model/Run/Expedition.lean) 按阶段派发。State 描述候选与进度，Navigation、Battle、Rewards、Claims、Pickups、Merchant、RestSite、Events、EventEffects 执行相应变迁。[Party.Choices](../Sts2Model/Run/Party/Choices.lean) 处理有序票、货架编号和奖励网格。 | 取消、未取得、已结清和非法输入不同。核对 [决策用例](../Sts2Tests/RunDecisionTests.lean) 与 [结算定理](../Sts2Proofs/PartySettlement.lean)。 |
| 4 · 高：观察时机 | [PartyRun.arrive](../Sts2Model/Run/Party.lean) 产生可直接继续的房间或已生成的货架；完成 `Arrival.finish` 才执行商店进房钩子与自动购买。 | [RunProjection](../Sts2Sim/RunProjection.lean) 只读投票、商店、奖励、重载、清理等时点，不用快照修正世界。 |
| 5 · 中：协议与性能 | [ReplayWorker](../Sts2Sim/ReplayWorker.lean) 只管请求路由与传输；[子模块](../Sts2Sim/ReplayWorker) 分管 Session、Snapshot、Intents、Execution、Projection。 | 永久身份索引只在对应战斗中复用，临时牌随当前状态投影。Python 侧按行读取，不反复扫描已检查的响应前缀。 |

[RunReplay](../Sts2Sim/RunReplay.lean) 从真实录制还原动作顺序，[PartyReplay](../Sts2Sim/PartyReplay.lean) 接受文本动作。二者调用模型，不在适配器解释遗物、事件 ID 或药水是否可拿。只有独立战斗回放从战斗快照恢复；整局回放从种子推演，存档仅作比较。

[RunSession](../Sts2Sim/RunSession.lean) 与 [PartySession](../Sts2Sim/PartySession.lean) 在持久工作进程中处理单人和多席请求。`DecisionPoint` 把待选、投票与战斗分开；候选只描述当前可提交输入，不承诺所有后续效果均可执行。

[Run.Decision 的 `Transition`](../Sts2Model/Run/Decision.lean#L51) 保存下一个决策点和可选的入战证据，供第一次抽牌前建立网络编号。它依赖整局和队伍战斗，不是 `Command` 或 `Combat` 可以反向导入的通用容器。战斗内要区分三件事：

- [规则历史](../Sts2Model/Model/State.lean#L318) 属于当前状态。后续规则会按回合和实例查询；缺失的历史不能推断成没发生过。
- [手牌支付](../Sts2Model/Command/CardCmd.lean#L630)在每次执行前重新检查，不保存决策时的报价。同步和可暂停出牌共用扣费、进入 Play、归堆与次数判定；选择恢复和重复段不再支付。自动牌不产生手动扣费，其费用读数与预付捕获分离。
- [选择与续体](../Sts2Model/Combat/Driver.lean#L239) 决定下一步能执行什么。当前资源一样，不代表两个待答者、任务尾或回合屏障相同。
- [抽牌批次](../Sts2Model/Command/CardCmd.lean#L385)区分请求的返回值和整段历史。起手、牌面与 Swift 均在逐张入手后记史，再处理早期自动牌和普通监听。是否等待选择由实际触发的钩子决定，不预扫描能力标志。`Id` 无法处理的交互会报错；[可恢复执行](../Sts2Model/Combat/EffectM.lean#L930)在原位置接续。
- [单次命中](../Sts2Model/Command/CreatureCmd.lean#L221) 返回状态、有序回执和可选的命中依据。`DamageBasis` 保存反应前的目标、来源和修正伤害；`DamageHit.finish` 只对实际命中派发后置效果。[扩展历史与伤害归因](../Sts2Model/Combat/EffectM.lean#L442) 消费这次计算，不再运行修正钩子。直接命中宠物时主人也收到格挡通知，归因只计一次吸收。见[转换边界](handoff.md#单次命中的转换边界)。

`solve` 从当前单人战斗状态规划，不写回会话。剪枝后的候选全部失败且预算足够时，规划器可保留累计开销、扩大搜索宽度再试。`check` 只从同一战斗根独立重放所声明的动作，不依赖搜索排名。只有显式提交动作才推进会话。搜索失败或超预算不能推断没有解。

## 2. 四大核心抽象设计

1. **统一键有序私有状态 `InternalData`**（[Sts2Model/Model/InternalData.lean](../Sts2Model/Model/InternalData.lean)）
   - `PowerInstance`、`RelicInstance`、`CardInstance` 仅保留原版通用基类字段，各具体实体的私有状态（如 `ImpaledArrows`、计数器、触发标志、局内状态）统一由按键字典序去重维护的 `InternalData` 存取。
   - 新增带私有状态的原版或 Mod 实体无需改动 `Model/` 或 `TraceCodec/`，并保持 `DecidableEq`、JSON 往返与 64 位 FNV-1a 校验和规范唯一。

2. **一等续体单子 `EffectM`**（[Sts2Model/Combat/EffectM.lean](../Sts2Model/Combat/EffectM.lean)）
   - 用正交底层原语 `CombatStep`（伤害、格挡、能力、抽弃消耗、资源、充能球、Osty、Fool 箭矢、`autoPlayTop`、`awaitChoice`）与续体单子 `EffectM` 表达全部卡牌、药水与怪物招式。
   - `CombatManager.cs:767–773,1191–1198`：有随机分支的怪物在开场和普通玩家回合开始前按敌方顺序发布意图。`nextMoveId` 是已选招式，`stateLog` 含已发布意图；执行时不重抽、不重复记入。固定和动态权重共用 `Float32` 扫描。
   - [遭遇槽位](../Sts2Model/Content/Encounters/Slots.lean) 包含空位。创建顺序决定 ID 和 `Niche` 抽样，加入后按槽序发布 `enemies`。本次敌方行动读取回合开始时的 ID 快照，不因召唤而插队。战斗快照保留完整槽序。
   - `CreatureCmd.Add` 依次执行新生物的入场效果、全场 `AfterCreatureAddedToCombat`，再回到召唤者。卵和机器人由召唤者在最后一步施加仆从，晚于贤者之石的力量。
   - 选牌暂停点统一为 `awaitChoice`，纯数据 `ChoiceMeta` 与运行态续体分层，`seek` / `forkTimeline` 通过重演保持严格确定性与关键帧等价。
   - 普通命令、基础命令和续体共用 [CardPile.lean](../Sts2Model/Command/CardPile.lean) 的 `addToCombatPile`：牌堆和持有者箭槽一起更新。命令负责选择目的堆与位置、移除来源，并在入堆后通知监听者；批量入堆仅用于中途无回调的情形。
   - 首次入堆通过 `enterCombatPile` 记录战斗共享的登记顺序。内部实例号可被能力、球或未选中的候选牌消耗，不等于网络卡牌编号。出牌、选牌和牌堆投影共用同一映射，移堆和复洗不重复登记。
   - `stableShuffleCards` 用 [NativeSort](../Sts2Model/Core/NativeSort.lean) 复现 .NET `List.Sort` 的同键次序，再按原版消耗一次父流。局外随机升级和战斗复洗共享此入口。 同名、同升级的 `GUILTY` 仍可能有不同的剩余战斗数，重放要保留 `CombatsSeen`，不能按实例编号打破平局。
   - [CreatureCmd.lean](../Sts2Model/Command/CreatureCmd.lean) 的 `resolveConfirmedDeath` 统一处理伤害、直接处决、次要敌人和宠物死亡。`enemies` 是仍在场的实体，不是死亡记录；可复活者和正在结算自身动作的死者仍可能在场。同步攻击和怪物行动共享 `actingCreatures`，最外层退出时复查离场条件。

3. **五合一 `CardDef` 与 718 全量造牌**（[Sts2Model/Content/Types.lean](../Sts2Model/Content/Types.lean)、[Sts2Model/Content/Cards/](../Sts2Model/Content/Cards/Verify.lean)）
   - 每张卡聚合为单一 `CardDef`（静态属性、默认实例化、`CardUpgradeSpec`（上限、升级操作、降级时保留的成长）、`onPlay : Option (Bool → CardPlaySpec)`、及关联钩子），按原版卡池拆分 9 个文件（`Ironclad` / `Silent` / `Defect` / `Necrobinder` / `Regent` / `Fool` / `Colorless` / `Tokens` / `Special`）。
   - `instantiateCard` 覆盖 **718 张卡牌**（`v0.115.0`）。`allCardDefs_allModeled` 的结论限于定义；`Guilty` / `Byrdonis Egg` 等继承空 `OnPlay` 显式标记，与未知 ID 严格区分。判断行为看[实际出牌、选取和被动触发](fidelity_v01150.md)，不能用升级布尔参数推断每张牌都能升级。

4. **`HashMap` O(1) `Registry` 与字符/遭遇模板**（[Sts2Model/Content/Registry.lean](../Sts2Model/Content/Registry.lean)、[Sts2Model/Content/Characters/SharedPools.lean](../Sts2Model/Content/Characters/SharedPools.lean)）
   - `vanillaBehaviorRegistry` 与 `vanillaEffectEnv` 通过编译期证明 `Nodup`、运行期 `Std.HashMap` 实现 O(1) 查表。
   - 池外遗物的领取与初始计数器在 `eventAncientRunEntries`，战斗逻辑见 [EventAncient.lean](../Sts2Model/Content/Relics/EventAncient.lean) 与共享钩子。`eventAncientPickups_modeled` 核证每件至少有领取、永久牌入堆、营火、奖励、胜利或战斗效果。跨战斗的剩余次数存于持有者的遗物实例；Velvet Choker 只查询本回合已开始的出牌历史。
   - [战斗房标记](../Sts2Model/Run/Acquisition/Navigation.lean)按持有者、遗物、获得幕和坐标对保存。只有获得幕的地图重挂标记；开战与回放检查点用同一 `isMarkedCombatAt` 查询当前坐标。读档时用已投票的目的地，不用离开前的房间或上一战的计数。
   - [Cards](../Sts2Model/Run/Acquisition/Cards.lean) 的 `selectDeckInstances` 校验永久牌实例，[DeckEffects](../Sts2Model/Run/Acquisition/DeckEffects.lean) 的 `stableUpgradeTargets` 只排序候选牌，不重排牌组。`Expedition` 在胜利后、奖励生成前应用 `upgradeDeckOnVictory`，再回写玩家的 `NonCombatGeneration`。局外拾取伤害通过非战斗状态调用 `damageSingleTarget`，保留遗物减伤与药水防死。
   - 固定赠牌、镜像、商店和战后选牌共享 `DeckAcquisition`：从移除前的牌组确定永久 ID 下界，逐张执行入堆前修正和入堆后监听。监听产生的副本先完成自身结算再返回外层；副本禁止再次复制，其余监听读取最新计数器。
   - `RunRewardSpec` 按声明顺序消耗 `Rewards`，生成后再按原版显示顺序排列。战斗和营火的遭遇牌会读写稀有度偏移，其他来源用基础概率。直接赠药走 `NonCombatGeneration`；批量取样在本批内排除已抽 ID，逐瓶补满则每次重用完整池。
   - [第三幕怪物](../Sts2Model/Content/Monsters/Act3.lean) 区分死亡替换与原位复活：Axebot 重新分配实例和生命值，Test Subject 则保留实例、打断原意图并在敌方行动时复活。`allGloryMonsters_modeled` 以统一目录核对第三幕名单，跨幕构装体不重复注册。
   - [第三幕遭遇](../Sts2Model/Content/Encounters/Glory.lean) 用 `gloryActSpec` 驱动 `generateActRooms`。`gloryEncounterRoster_exact` 核对所有可能成员（含召唤物），并不要求它们全部开场。幕抽签用 UpFront，卷轴开场用遭遇独立流，逐只生命值用 Niche，三个流互不替代。
   - [SharedPools.lean](../Sts2Model/Content/Characters/SharedPools.lean) 与 [Verify.lean](../Sts2Model/Content/Characters/Verify.lean) 提供通用 `CharacterTemplate` / `CharacterPoolData` 范式，已全量覆盖 6 名角色（Ironclad / Silent / Defect / Necrobinder / Regent / Fool）；[Ancients.lean](../Sts2Model/Content/Encounters/Ancients.lean)、[Acts.lean](../Sts2Model/Content/Encounters/Acts.lean) 与 [Overgrowth.lean](../Sts2Model/Content/Encounters/Overgrowth.lean) 分别承载 `AncientSpec`、幕遭遇构造与 Act 1 Overgrowth 全量 22/22 遭遇及 `overgrowthActSpec` 抽签。
   - `generateActRooms` 用 `UpFront` 选定 `ActRoomSet.ancient`。`Expedition.enterNativeAncient` 用独立的 `ActRoomSet.eventRng` 抽出三个显示槽，随后与回放入口 `enterResolvedAncient` 共用当前幕校验、治疗和领取流程。Darv 跨二、三幕，Dusty Tome 展示时另消耗玩家 `Rewards`。`nextItem_mem` 与 `takeRandom_distinct_eligible` 核证候选归属与洗牌截取不重复，`ancient_reset_missing_hp` 和 `ancient_entry_hp_bounds` 核证治疗边界。
   - 遗物拾取可暂停在 `.relicCardChoice`（单张可跳过）、`.relicBundleChoice`（整包必选）或 `.relicCardGrid`（按选择顺序逐张加入），选完恢复原阶段。三者使用玩家 `Rewards` 流，但不是 `CardReward`。`EffectEnv` 提供解锁角色及局外卡池，不沿用战斗生成排除表。随机变换另用 `Transformations`，定牌变换不消耗随机数。
   - `Timeline` 用 `execEnemyTurnResumable` 执行整回合；`Driver` 分席执行到首次暂停或完成。自动出牌和普通出牌共用 `CardTask`；选择后延续原批次和监听者快照，不重放抽牌或样本选择，已结束的战斗保留当次胜负。
   - 独立效果 `runEffectM` 也走 `CardTask`。同步调用只投影[已经结算的动作](../Sts2Model/Combat/CardExec.lean#L1096)：被拒绝、执行错误、等待本人或队友作答都不能返回成功。怪物入场和开战前填药水没有动作队列，遇到要求暂停的效果直接报错。
   - [CardPlay](../Sts2Model/Model/Card.lean) 同时记录实付 `energySpent` 与结算时的 `resourceEnergyValue`。手动出牌时两者相同；自动出牌实付为零，费用值在出牌时捕获。能力初始化回查历史和后续决定牌堆时读同一个值，不用当前牌面倒推。
   - 敌方行动中的受击抽牌也可暂停。保留当前伤害批次、未完成的攻击和原敌方名单的尾部；最后一个动作完成前不进入玩家回合。
   - 一个准备回合的钩子可多次请求选择，恢复第一个自动选择不能连带消费第二个。重置能量、抽牌修正、抽牌前和玩家回合开始的各个阶段分别取监听快照。最后一个主敌人死亡后，已取快照中仍有效的监听者继续执行，新批次不再启动。直接执行与选牌恢复共用这一边界。
   - 战斗结束检查点不一定等于房间最后读取的回合。末日处决发生在敌方回合末时，先保留敌方的战斗结束帧，再把切换后的各玩家回合数交给房间，不开始玩家抽牌；若在敌方回合开始或某个行动后已胜利，则没有这次切换。
   - [Combat.Driver](../Sts2Model/Combat/Driver.lean) 持有战斗、队列、选择游标和挂起动作。单人、队伍和录像共享玩家输入、恢复与换边决策。回放只负责网络身份映射、输入解码和检查点投影；局外驱动在最后一名玩家就绪后继续到下一回合或终局。
   - 选牌按选择者预留同步编号，空候选和强制全选也占号；私有选择器不占号。自动阶段的队列恢复不提交玩家答案。开场自动结束仍先发布玩家回合开始，再汇合后置任务与换边。 伤害监听触发的抽牌也逐张通知能力。例如中毒触发百年积木时，混乱在回合清牌前消耗费用随机流。
   - 玩家回合结束分两段：`execPlayerTurnEndPhaseOne` 执行自动出牌、手牌结算和 `BeforeFlush`，`execAfterPlayerTurnPhaseOne` 从该状态继续弃牌、换边及下一回合。整回合执行与录像的 `advance_turn` 共用两段，不重复调用钩子。致命一击后仍在战斗中的 `AfterCardPlayed` 可消耗生成流并记入历史；禁止新牌入堆不等于取消抽样。
   - 死亡先检查免死。一席倒下立即退出回合；其卡牌或药水仍在结算时，牌堆清理延至最外层效果返回。全队待败由阶段检查消费。末击后的选样照常推进，实际自动出牌由命令拒绝。额外回合以 `extraTurnPlayers` 指定席位，不能从回合计数反推。
   - `AfterSideTurnEnd` 产生的玩家待败不在弃牌阶段消费。普通换边先执行敌方回合开始的格挡清理，再检查终局，败北时不执行敌方招式。阶段一手牌结算造成的败北则不换边。
   - 玩家侧开场先处理 `BeforeSideTurnStart`（含非玩家首轮 Plating），再公布敌人意图。确定性分支同样依赖当时的战场；除显式改招外，执行已公布的招式。敌方阻塞选择随 `advance_turn` 输入，与下一玩家回合的可暂停选择共用各玩家的选择编号。
   - 选招和行动看在场名单，不按 HP、能否命中或是否阻止胜利筛选。行动按敌方快照顺序，轮到时重查在场及本轮召唤标志。`MonsterStateMachine.needsIntent` 区分同轮补全和正常换轮：后者允许已行动的怪物从可转出的强制状态继续选招。幻象复活和眩晕是临时招式，共用行动清理和后继选招。
   - `CardCmd` 区分创建实例、战斗入堆和生成通知。`generateSampledCards` 统一批量抽样调用；整批生成要在分派监听者前预留实例编号，防止递归生成占用同批编号。变形复用通知，不等于再次执行整套生成。`generateSampledCards_stopped` 和 `finishGeneratedCard_ending_records_only` 分别刻画已停止与结束中的差异。
   - `transformCombatCards` 按选择顺序分配新实例，依次移除原牌并记录当时的位置，再按牌堆、位置排序插回。每张插入都触发入战监听，整批插完才逐张通知生成。手牌中的最终位置不是网络入战编号。

---

## 3. 扩展新内容与版本追赶流程

- **补齐/新增卡牌行为**：718 个原版 `CardDef` 均有主动程序或显式继承的空程序；后者仍可能有手牌、抽取或回合结束效果。编辑对应卡池中 `onPlay` 或 [Content/Cards/Hooks.lean](../Sts2Model/Content/Cards/Hooks.lean)，按[行为证据](./fidelity_v01150.md)分别核对可打出、升级与被动效果。
- **新增遗物 / 能力 / 药水 / 怪物**：在 `Sts2Model/Content/{Relics,Powers,Potions,Monsters}/` 对应文件中添加实现，并在 [Content/Registry.lean](../Sts2Model/Content/Registry.lean)（或对应 `Verify.lean`）完成注册；全量 `Nodup` 由内核分块 `isStrictlySorted` + `decide` 自动验证。
- **新增可玩角色 / 古神 / 遭遇**：6 名原版可玩角色已全量建模；新增扩展角色可仿照 [Content/Characters/SharedPools.lean](../Sts2Model/Content/Characters/SharedPools.lean) 定义 `CharacterPoolData` 并经 `toTemplate` 派生，古神/事件仿照 [Content/Encounters/Ancients.lean](../Sts2Model/Content/Encounters/Ancients.lean) 编写 `AncientSpec`。
- **原版游戏版本更新雷达**：使用 [scripts/decompile_reference.py](../scripts/decompile_reference.py) 反编译新版 `sts2.dll` 后，运行：
  ```bash
  dotnet build tools/Sts2VersionAudit/Sts2VersionAudit.csproj --nologo
  dotnet run --no-build --project tools/Sts2VersionAudit/Sts2VersionAudit.csproj -- --inventory . .agent_works/new_inventory.json
  dotnet run --no-build --project tools/Sts2VersionAudit/Sts2VersionAudit.csproj -- --diff docs/model_behavior_inventory.json .agent_works/new_inventory.json
  ```
  精准定位新增/删改的类签名与覆盖成员，再逐一更新对应 `.lean` 文件。

### Wave 9B 种子地图

`Content/Encounters/SeededRun.lean` 的 `SeededRun.generateMap` 从已抽取的三幕中选择一幕。`StandardMaps` 绑定幕参数，`Run/MapGeneration` 消耗幕局部流并构建原始图，`Run/MapFinalization` 分配点型、剪枝修复并完成布局。`Run/Acquisition/Navigation` 依序应用地图钩子，提供 `RunNavigationState.travelable` 与 `previewStep`。预览只更新路线和必要的飞行次数，原始开局快照可供其他幕独立使用。

### Wave 9C 队伍房间

[PartyRun](../Sts2Model/Run/Party/State.lean) 持有共享导航、当前幕及后续幕队列、永久实例编号。`PartySeat` 只保存个人赔率与 `ExpeditionProgress`。`atSeat` 生成当前玩家的视图，`updateSeat` 检查槽位和玩家身份后提交，不能把其他人的牌组和金币写回去。`RunSession` 单独持有投票流、动作、钩子和选择编号。`newSession` 从原种子重建这一部分，而非重置世界。

### Wave 9C 队伍战斗

`Content/Encounters/PartyCombat.lean` 解析当前幕的遭遇，校验领域并连接行为注册表。`Run/PartyCombat.lean` 将席位按原序装入同一份 `CombatState`。战斗期间以 `PartyBattle.combat` 为准，`PartyBattle.run` 保存进房状态与各席位的奖励和事件上下文。由战斗持有的随机流和实例编号须在结算时写回一次。

`PartyBattle.settle` 先提交共享战斗流、队列号与选择同步器，再逐席复用 `Expedition` 胜利钩子和掉落逻辑。个人赔率、库存和奖励互不覆盖，跨席位传递实例游标与共享袋。`PartyTreasure` 在开箱和分配之间保留一份共享展示，所有席位提交后才分配。最后一个首领以地图坐标而不是房间类型识别。`Sts2Sim.PartyReplay` 只解析选择，不能注入敌人、物品、地图或战果。

单人保留原有战斗初始化。多人逐席执行至暂停或完成，再分派一次全队回合钩子。各席位独立保留选牌续体。恢复动作使用新的全局动作号，选择号由各玩家独立预留。最后一位存活玩家准备完毕且无待选项时，执行敌方回合。`Sts2Proofs/PartyCombat.lean` 证明格挡和能力的缩放边界、等待条件及恢复动作编号的单调性。

[多人入口](../tools/Sts2Replay/party_differential.py)把同一份大厅输入分别交给 [Lean 会话](../Sts2Sim/PartySession.lean)和[原生主机](../tools/Sts2HeadlessOracle/HeadlessSession.Party.cs)。每日双方按日期和人数各自生成阵容。每个原生客席单独启动，使用[本地传输](../tools/Sts2HeadlessOracle/HeadlessSession.PartyTransport.cs)转发游戏数据包；每步检查席位、同步号与校验和。投票时，个人选牌与其他玩家的地图选择互不覆盖；闪击商店还要核对剩余次数与诅咒。
