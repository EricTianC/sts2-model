# STS2 规则与证明溯源

以 STS2 `v0.115.0`（`5b7e59a8`）的本地反编译树 `reference/sts2/` 为准。重建方法见[项目入口](../README.md)。表内 `CardModel.cs:1998–2010` 表示从 1 起算的源码行号，省略 `MegaCrit.Sts2.Core.` 目录前缀。模型 ID 可先查[源码清单](model_behavior_inventory.json)的 `source` 和 `overrides`；基类、命令、监听顺序也属于规则，不能只读牌面。换版本或反编译器后按成员名重新定位。

- 查代码：[数值与状态](#数值与状态) · [战斗与队列](#战斗与队列) · [开局与地图](#开局与地图) · [房间与结算](#房间与结算) · [决策域](#决策域) · [回放边界](#回放边界)
- 查证明：[命题索引](#命题索引) · [选招规则](#回合状态机与怪物-ai) · [目录与卡牌审计](card_extraction_status.md) · [回归用例](#回归入口)
- 查具体规则：[出牌与选牌](#出牌与选牌) · [按实例查](#按实例追查) · [回合与监听](#回合与监听) · [伤害与死亡](#伤害与死亡) · [箭与旋律](#箭与旋律) · [怪物与遭遇](#怪物与遭遇) · [古神与遗物](#古神与遗物) · [任务与事件](#任务与事件)

**读表方法。** 左列是 Lean 实现或证明入口；右列指出要对照的条件，不表示所有路径都经过实机或 Oracle 验证。`Sts2Proofs` 中既有带前提的通用结论，也有具体输入的计算见证。证明针对 Lean 定义；原生差分、内部契约和录制回归的证据范围见[验证说明](verification_roadmap.md)。

## 数值与状态

| Lean 入口 | C# 定位 | 核对内容 |
|---|---|---|
| [Dec](../Sts2Model/Core/Dec.lean) · [Enums](../Sts2Model/Core/Enums.lean) | `System.Decimal`、`ValueProp`、`ValuePropExtensions`、`CardType`、`CardTag`、`TargetType` | `Dec.truncate` 向零取整；`ValueProp` 区分动力、穿甲等标记。任意精度定点数不保证模拟 .NET 的所有溢出行为。 |
| [Enums](../Sts2Model/Core/Enums.lean) · `RunConfig` | `AscensionManager.cs:32–61`、`AscensionHelper.cs:68–80`、`NDreadScreen.cs:597`、`NDailyRunScreen.cs:462,676,697` | 区分标准、Blitz 与 Dread；进阶用 `AscensionVal.eval` 选择阈值，不能只看难度数字。 |
| [Ids](../Sts2Model/Core/Ids.lean) · [SortedList](../Sts2Model/Core/SortedList.lean) · [Catalog/Types](../Sts2Model/Catalog/Types.lean) | `ModelId`、`AbstractModel`、`DeterministicModelComparer`、`CombatId` | 规范模型的类别与条目、战斗内实例号、玩家号各有用途。目录排序与去重不定义牌堆的运行时顺序。 |
| [Rng](../Sts2Model/Core/Rng.lean) · [NativeSort](../Sts2Model/Core/NativeSort.lean) | `MegaRandom`、`Rng`、`RunRngSet`、`PlayerRngSet`、`StringHelper.cs:139–152`、`ListExtensions.cs:22–31,44–61` | SplitMix64、`Xoshiro256**`；命名流由种子与流名偏移派生，玩家流另含槽位。先排序再洗牌的地方要区分父流抽取与子流置换。 |
| [Cost](../Sts2Model/Model/Cost.lean) · [Card](../Sts2Model/Model/Card.lean) | `CardEnergyCost`、`LocalCostModifier`、`TemporaryCardCost`、`CardModel`、`EnchantmentModel`、`AfflictionModel`、`CardPile`、`CardPlay` | `CardInstance` 保留费用修饰、升级、附魔与病症；`PlayerPiles` 是抽、手、弃、耗、打出中五堆，不含永久牌组。 |
| [Player](../Sts2Model/Model/Player.lean) · [Orb](../Sts2Model/Model/Orb.lean) · [Creature](../Sts2Model/Model/Creature.lean) · [Power](../Sts2Model/Model/Power.lean) | `Player`、`PlayerCombatState`、`ArrowSlot`、`OrbQueue`、`OrbModel`、`Creature`、`DamageResult`、`SummonResult`、`PowerModel` | 能量、星星、箭槽、球槽、宠物、能力实例与伤害回执。牌主、攻击者、原目标和实际接收者可各不相同。 |
| [Model/State](../Sts2Model/Model/State.lean) · [InternalData](../Sts2Model/Model/InternalData.lean) · [History](../Sts2Model/Model/History.lean) | `CombatState`、`RunState`、`PendingLossState`、`CombatHistory`、`CombatHistoryEntry.cs:62–107` | 共享世界、待败北、模型内部字段和事件归因；同回合判定不能只比较全局轮次。`combatHistoryKindCount` 与 `runHistoryKindCount` 是分类计数。 |
| [Hook/Registry](../Sts2Model/Hook/Registry.lean) · [ModHelper](../Sts2Model/Hook/ModHelper.lean) | `Hook.cs:56–70`、`CombatState.cs:439–466,582–638`、`RunState.cs:576–603,684–691`、`ModHelper` | `snapshotCombatListeners` / `snapshotRunListeners` 固定本轮顺序，执行前复核监听者；池冻结与 Mod 排序另查 `ModHelper`。 |
| [Behavior](../Sts2Model/Hook/Behavior.lean) · [RunBehavior](../Sts2Model/Hook/RunBehavior.lean) · [Pipeline](../Sts2Model/Hook/Pipeline.lean) | `Hook`、`AbstractModel` | 战斗与局外行为接口；`modifyHandDraw`、`modifyMaxEnergy`、伤害与费用等按阶段折叠。名录不代替各调用点的时序。 |
| [Content/Registry](../Sts2Model/Content/Registry.lean) · [Content/Types](../Sts2Model/Content/Types.lean) | `CardModel`、`PowerModel`、`RelicModel`、`PotionModel`、`MonsterModel` | 原版环境 `vanillaEffectEnv` 串接 `vanillaBehaviorRegistry`、卡牌、药水、怪物、事件和局外遗物。目录口径见上方审计表。 |

### 内容定义入口

| 原版目录 | 对照入口 |
|---|---|
| `Models.Cards`、`Models.CardPools` | [卡牌目录与查找规则](card_extraction_status.md)；战斗抽样见 [CombatPools](../Sts2Model/Content/CombatPools.lean)。 |
| `Models.Characters` 及职业池 | [Ironclad](../Sts2Model/Content/Characters/Ironclad.lean)、[Silent](../Sts2Model/Content/Characters/Silent.lean)、[Defect](../Sts2Model/Content/Characters/Defect.lean)、[Necrobinder](../Sts2Model/Content/Characters/Necrobinder.lean)、[Regent](../Sts2Model/Content/Characters/Regent.lean)、[Fool](../Sts2Model/Content/Characters/Fool.lean)、[SharedPools](../Sts2Model/Content/Characters/SharedPools.lean)。 |
| `Models.Relics`、`Models.Powers` | [Catalog/Relics](../Sts2Model/Catalog/Relics.lean)、[Catalog/Powers](../Sts2Model/Catalog/Powers.lean)、[Catalog/TemporaryPowers](../Sts2Model/Catalog/TemporaryPowers.lean) 是目录；[注册表](../Sts2Model/Content/Registry.lean) 分派行为。 |
| `Models.Potions` | [Content/Potions/Common](../Sts2Model/Content/Potions/Common.lean)、[Content/Potions/Character](../Sts2Model/Content/Potions/Character.lean)、[Content/Potions/Hooks](../Sts2Model/Content/Potions/Hooks.lean)；自动触发和手动使用是不同入口。 |

## 战斗与队列

| Lean 入口 | C# 定位 | 核对内容 |
|---|---|---|
| [EffectM](../Sts2Model/Combat/EffectM.lean) · [CardExec](../Sts2Model/Combat/CardExec.lean) | `CardModel.cs:2049–2248`、`CardCmd`、`PotionModel`、`UsePotionAction` | 效果与暂停续体。`execPlayCardHeadless`、`execUsePotionResumable`、`execEnemyTurnResumable` 区分牌面、药水与敌方动作；续接见 `resumeCardPlay`。 |
| [CardPile](../Sts2Model/Command/CardPile.lean) · [CardCmd](../Sts2Model/Command/CardCmd.lean) | `CardPileCmd.cs:1084–1089`、`CardModel.cs:2520–2573`、`Guilty.cs:26–35`、`ListExtensions.cs:22–31`、`NetCombatCardDb.cs:33–59,105–127`、`CardPile.cs:90–116` | `stableShuffleCards` 比较动态量（含剩余战斗数）后再洗牌；实例入堆与网络注册看创建顺序；变形保留位置不代表复用原实例。 |
| [CreatureCmd](../Sts2Model/Command/CreatureCmd.lean) · [AttackCommand](../Sts2Model/Command/AttackCommand.lean) | `CreatureCmd.cs:285–336,421–457,494–619`、`AttackCommand.cs:532–603,663–703` | 按原目标修正，伤前反应后重算接收与格挡、扣血；依回执派发破盾、生命变化、给伤、受伤和死亡，整次攻击另有攻后钩子。 |
| [PowerCmd](../Sts2Model/Command/PowerCmd.lean) · [HookEffects](../Sts2Model/Command/HookEffects.lean) | `PowerCmd.cs:105–164,169–281`、`PowerModel`、`ArtifactPower` | 区分首次施加、叠层、数值修正、持续时间与移除。`drainPowerReactions` 位于 CreatureCmd。 |
| [GameAction](../Sts2Model/Combat/GameAction.lean) · [ActionQueueSet](../Sts2Model/Multiplayer/ActionQueueSet.lean) | `GameAction`、`ActionExecutor`、`PlayCardAction`、`EndPlayerTurnAction`、`UndoEndPlayerTurnAction`、`ActionQueueSet.cs:108–159,184–251,285–319,523–554`、`PlayerChoiceSynchronizer.cs:69–124` | 各玩家队列按就绪动作最小 ID 推进；暂停、取消排队出牌和恢复编号是不同操作。 |
| [TurnLoop](../Sts2Model/Combat/TurnLoop.lean) · [Driver](../Sts2Model/Combat/Driver.lean) | `CombatManager.cs:799–865,890–898,963–1015,1538,1640–1668,1697`、`CardCmd.cs:130`、`Hook.cs:973–1017` | `Driver.setupTurn` 驱动设置、输入与弃牌边界。自动阶段等待已经启动的任务，不能把玩家就绪票当成任务已经结束。 |
| [CardExec](../Sts2Model/Combat/CardExec.lean) · [Driver](../Sts2Model/Combat/Driver.lean) | `CardSelectCmd.cs:285–315,663–683`、`WhisperingEarring.cs:55`、`HookPlayerChoiceContext.cs:178–227` | 自动选牌的 `resumeAutomatic` 不吃玩家回复；同一准备回合的钩子可连续暂停。手动选择可由队友作答，恢复的是动作所有者的队列。 |
| [CardPlay](../Sts2Model/Model/Card.lean) · [战斗历史](../Sts2Model/Model/State.lean) · [Feral](../Sts2Model/Content/Powers/Wave6CardFlow.lean) | `PlayCardAction.cs:92–101`、`CardCmd.cs:122–130`、`PowerCmd.cs:116–121,157–160`、`FeralPower.cs:31–69` | 首次施加按当回合本人已开始的攻击数计占用，条件为费用值为零，不是实付为零。叠层不重算。[对照见证](../Sts2Tests/PowerWave6CTests.lean) |
| [TurnLoop](../Sts2Model/Combat/TurnLoop.lean) · [结算](../Sts2Model/Run/Expedition/Battle.lean) | `Hook.cs:35–67,566–578,1294–1360`、`CombatManager.cs:450–469,1140–1159,1515–1536,1821–1830,1982–2019`、`PaelsFlesh.cs:19` | 每次新取快照才检查战斗即将结束；敌方回合末胜利后仅房间观察到下一回合数。[原始反例](fidelity_v01150.md#修复版-b未通过三处反例均可复现) |
| [Pipeline](../Sts2Model/Hook/Pipeline.lean) · [TurnLoop](../Sts2Model/Combat/TurnLoop.lean) · [CardExec](../Sts2Model/Combat/CardExec.lean) | `Hook.cs:35–67,651–666,802–812,945–967,1762–1785,1848–1856,2390–2396,2499–2507`、`CombatManager.cs:919–954`、`CardPileCmd.cs:1011–1046` | 重置能量时击杀与玩家回合开始同批击杀，对后续自伤的影响不同；见[对照见证](../Sts2Tests/PowerWave6ATests.lean)和[原始反例](fidelity_v01150.md#修复版-c未通过战斗和整局各一处分歧)。 |
| [Run/PartyCombat](../Sts2Model/Run/PartyCombat.lean) · [Encounters/PartyCombat](../Sts2Model/Content/Encounters/PartyCombat.lean) | `CombatManager.cs:793–856,954–1000,1391–1395`、`ActionQueueSet.cs:108–159,184–251,285–319,523–554`、`PlayerChoiceSynchronizer.cs:69–124`、`Player.cs:836–852`、`HookPlayerChoiceContext.cs:178–215`、`CardSelectCmd.cs:666–681`、`MonsterModel.cs:449`、`CombatState.cs:76`、`Flyconid.cs:60,74` | `PartyBattle` 复用驱动器；各席位独立暂停，自动恢复不记作人工应答。倒地、复活与胜负由战斗状态判定，不从录制写回。 |
| [CreatureCmd](../Sts2Model/Command/CreatureCmd.lean) · [TurnLoop](../Sts2Model/Combat/TurnLoop.lean) · [Driver](../Sts2Model/Combat/Driver.lean) | `CreatureCmd.cs:657–706,780–795`、`Creature.cs:494–502`、`CombatManager.cs:715–856,963–1047,1307–1344`、`PlayerCombatState.cs:106–120` | 一席倒下清空该席资源，保留其他席位；当前牌或药水在嵌套调用和挂起期间继续持有牌堆，最外层完成后清理。 |
| [Orbs](../Sts2Model/Mechanics/Orbs.lean) · [OrbCmd](../Sts2Model/Command/OrbCmd.lean) | `OrbCmd`、`OrbQueue`、`OrbModel`、`ThunderPower`、`Voltaic` | Plasma 与其余球被动的时机不同；重复激发首球与满槽充能共用激发路径。Thunder 沿用已选目标，Voltaic 查本人成功充球记录。 |
| [Necrobinder](../Sts2Model/Mechanics/Necrobinder.lean) · [OstyCmd](../Sts2Model/Command/OstyCmd.lean) | `OstyCmd`、`DieForYouPower`、`DoomPower.cs:40–102` | 召唤、复活、代伤与末日阈值。敌侧与玩家侧发起整批 Doom 的阶段不同。 |
| [Regent](../Sts2Model/Mechanics/Regent.lean) · [PlayerCmd](../Sts2Model/Command/PlayerCmd.lean) | `ForgeCmd`、`SovereignBlade`、`PlayerCombatState.cs:210–240`、`PlayerCmd.cs:29–118`、`Hook.cs:2467–2481` | 锻造、能量和星星。区分以星补能、X 值修饰、资源实付和出牌后的监听。 |
| [Fool](../Sts2Model/Mechanics/Fool.lean) · [ArrowCmd](../Sts2Model/Command/ArrowCmd.lean) · [Melody](../Sts2Model/Mechanics/Melody.lean) | `ArrowCmd`、`ImpaledPower`、`MelodyCmd` | 箭槽归属与按出牌身份回读的旋律历史，详见下表。 |

## 开局与地图

| Lean 入口 | C# 定位 | 核对内容 |
|---|---|---|
| [SeededRun](../Sts2Model/Content/Encounters/SeededRun.lean) · [Rng](../Sts2Model/Core/Rng.lean) | `SeedHelper.cs:36–43`、`StartRunLobby.cs:544–548,870–871`、`RunRngSet.cs:104–118`、`ActModel.cs:339–395,564–590`、`RunManager.cs:578–582,808–830` | `prepareSeededRun` 处理种子与首幕；`prepareRunRequest` 以 `RunAccount` 区分录制进度和预览默认值。共享古神、遗物袋和各幕房间要按初始化顺序复核。 |
| [SeededRun](../Sts2Model/Content/Encounters/SeededRun.lean) · [Rooms](../Sts2Model/Run/Rooms.lean) | `NDreadScreen.cs:370,597,645`、`RunState.cs:351–356,385–388`、`Player.cs:330–335`、`RunManager.cs:576–595,826–830`、`RelicGrabBag.cs:69–114`、`AscensionManager.cs:80–92`、`ActModel.cs:261–268,331–336` | `RunRngSet.fromNativeSeed` 与 `PlayerRngSet.fromNativeSeed` 区分整局和槽位；共享袋与个人袋分开，双首领在末幕处理。 |
| [Catalog](../Sts2Model/Content/Modifiers/Catalog.lean) · [Daily](../Sts2Model/Content/Modifiers/Daily.lean) | `ModelDb.cs:391–422`、`NCustomRunModifiersList.cs:165–185`、`NDailyRunScreen.cs:432–484`、`DailyRunUtility.cs:68–81` | 日期本身驱动角色、进阶与修饰符的独立抽样；对局种子另含人数。自订列表按菜单顺序和互斥组校验。 |
| [Tutorial](../Sts2Model/Content/Encounters/Tutorial.lean) · [StartingGrants](../Sts2Model/Run/Expedition/StartingGrants.lean) | `UnlockState.cs:146–150,190–209`、`RewardsSet.cs:259–393`、`CardFactory.cs:215–237`、`Draft.cs:19–35` | 首局固定奖励和有序抽取分开处理。选秀逐次强制选择；独立均匀抽牌排除基础和远古。 |
| [ModeMaps](../Sts2Model/Content/Encounters/ModeMaps.lean) · [BlitzMerchant](../Sts2Model/Run/BlitzMerchant.lean) · [购物](../Sts2Model/Run/Expedition/BlitzMerchant.lean) | `BlitzActMap.cs:10–50,91–111`、`RunManager.cs:1543–1608`、`MerchantInventory.cs:132–155,209–236`、`BlitzMerchantEntry.cs:193–201` | 按席备货、槽位不重排；闪击的终场继续直接投唯一下一节点，非终场奖励可返回事件。 |
| [Rooms](../Sts2Model/Run/Rooms.lean) · [Acts](../Sts2Model/Content/Encounters/Acts.lean) | `StringHelper.cs:139–152`、`ActModel.cs:339–456`、`EncounterModel.cs:255–282`、`RunManager.cs:819–839` | `Rng.forEncounter`、`GrabBag`、`generateActRooms`：标签去重、教学换位、发现顺序、Epoch 门控、Blitz 与多人的房间序列。 |
| [Map](../Sts2Model/Run/Map.lean) · [MapGeneration](../Sts2Model/Run/MapGeneration.lean) | `StandardActMap.cs:91–105,115–239`、`ActModel.cs:261–268`、`Rng.cs:271–293`、`MapPointTypeCounts.cs:12–38`、`ListExtensions.cs:22–31,44–61` | `ActMap` / `generateRaw`：按幕派生局部流，先抽点型配额，再生成不交叉的原始路径，保留边的插入顺序。 |
| [StandardMaps](../Sts2Model/Content/Encounters/StandardMaps.lean) · [MapFinalization](../Sts2Model/Run/MapFinalization.lean) | `Overgrowth.cs:134–138`、`Underdocks.cs:114–118`、`Hive.cs:117–121`、`Glory.cs:108–112`、`StandardActMap.cs:105–112,252–500`、`MapPathPruning.cs:22–385`、`MapPostProcessing.cs:20–273` | `standardMapSpec` 选幕参数；`assignTypes`、`pruneAndRepair`、`postProcess` 继续使用原始地图流，分配点型、剪重复路径、修复并平移。 |
| [Acquisition](../Sts2Model/Run/Acquisition.lean) · [Acquisition/Navigation](../Sts2Model/Run/Acquisition/Navigation.lean) | `RunManager.cs:643–645,864–901`、`Hook.cs:700–711,1736–1761`、`RunState.cs:576–603,684–691`、`SpoilsMap.cs:44–98`、`SpoilsActMap.cs:90–105,123–300,344–526`、`GoldenCompass.cs:31–46`、`GoldenPathActMap.cs:39–69`、`FurCoat.cs:63–121` | `applyGeneratedMapHooks`：标准图、Spoils 沙漏图与 Golden Compass 替换；最终图绑定宝箱并复核战斗标记。 |
| [Acquisition/Navigation](../Sts2Model/Run/Acquisition/Navigation.lean) | `NMapScreen.cs:915–953`、`MapTravel.cs:14–21`、`WingedBoots.cs:47–91` | `travelable` / `previewStep` 只预览路径与飞行次数；不能代替进房、抽房间或多人投票。 |
| [Dread](../Sts2Model/Mechanics/Dread.lean) · [SeededRun](../Sts2Model/Content/Encounters/SeededRun.lean) · [Encounters/PartyCombat](../Sts2Model/Content/Encounters/PartyCombat.lean) | `RunManager.cs:1431–1476`、`DreadRunModel.cs:17–81`、`DominionModel`、`CardModel.cs:515–530,556–569`、`AscendersBane.cs:6–24` | 入幕、诅咒和领域。首幕与后续幕的古神时序不同；`bossDominion` 选领域，`dominionBehavior` 在注册表中解释战斗钩子。见 `allActBosses_haveDominions`。 |
| [Party](../Sts2Model/Run/Party.lean) · [Party/State](../Sts2Model/Run/Party/State.lean) | `MapSelectionSynchronizer.cs:100–124,199–250,274`、`EventSynchronizer.cs:91,100–125,146–205`、`EventModel.cs:241`、`RunManager.cs:724–732,987–996,1045–1078,1298–1310`、`RoomSet.cs:88–125`、`UnknownMapPointOdds.cs:122–183` | `PartyRun.arrive` 更新共享导航、未知点赔率与房间游标；个人视图由 `atSeat` / `updateSeat` 读写。地图和共享事件使用不同的投票流。 |
| [Expedition/State](../Sts2Model/Run/Expedition/State.lean) · [Expedition/Navigation](../Sts2Model/Run/Expedition/Navigation.lean) | `AncientEventModel.cs:165–185`、`Neow.cs:51–110,229–292`、`MassiveScroll.cs:19–46`、`SilverCrucible.cs:83`、`WingedBoots.cs:49`、`NeowsBones.cs:32–48` | `ExpeditionProgress` 与共享导航分开；`preparePoint`、`enterPoint`、`enterAncient` 处理移动、进房及古神。 |

## 房间与结算

[Acquisition](../Sts2Model/Run/Acquisition.lean) 汇总遗物获得与地图修饰；[Expedition.step](../Sts2Model/Run/Expedition.lean) 分派单席位动作；[PartyRun](../Sts2Model/Run/Party.lean) 负责共享进度。下表直接指向子模块，而非把三者视作同一入口。

| Lean 入口 | C# 定位 | 核对内容 |
|---|---|---|
| [Acquisition/Lifecycle](../Sts2Model/Run/Acquisition/Lifecycle.lean) · [Acquisition/Cards](../Sts2Model/Run/Acquisition/Cards.lean) | `CardPileCmd.cs:396–409,489–509,539–543,1269–1287`、`Hook.cs:218–236,1414–1440`、`DollysMirror.cs:20–27`、`BingBong.cs:12–21`、`DarkstonePeriapt.cs:16–25`、`LuckyFysh.cs:18–25`、`BookOfFiveRings.cs:71–88` | `applyRunGoldGain`、`advanceWax` 维护拾取和融蜡进度；`prepareDeckCard`、`DeckAcquisition.addBatch` 先改牌与入组，再通知，复制来源影响后续监听。 |
| [Acquisition/DeckEffects](../Sts2Model/Run/Acquisition/DeckEffects.lean) | `CardSelectCmd.cs:365–380,573–611`、`CardModel.cs:843–860,887–909`、`Pomander.cs:19`、`YummyCookie.cs:76`、`NeowsTalisman.cs:18–28`、`PlayerRngSet.cs:19–34`、`CardFactory.cs:171–212`、`CardCmd.cs:348–373,378–461` | `selectDeckInstances`、`upgradeDeckInstances`、`transformDeckCardsWithRng`：升级、移除和变形分别筛选，变形池不等于奖励池。 |
| [Expedition/Pickups](../Sts2Model/Run/Expedition/Pickups.lean) | `RelicCmd.cs:35–55`、`CardSelectCmd.cs:419–464,505–559` | `acquireRelic` / `settlePickupChoice`：需要永久选牌或嵌套奖励的拾取先完成选择，再继续领取。 |
| [Rooms](../Sts2Model/Run/Rooms.lean) · [Expedition](../Sts2Model/Run/Expedition.lean) · [Party](../Sts2Model/Run/Party.lean) | `RoomSet.cs:119–134`、`ActModel.cs:468–474`、`ColorfulPhilosophers.cs:30`、`RelicTrader.cs:98`、`RanwidTheElder.cs:51`、`ColossalFlower.cs:46–49` | `eventAllowed` 合并入池谓词，`pullNextEvent` 最多筛一圈、做任务替换、记录最终 ID；直接点名不享受队列耗尽时的例外。 |
| [Expedition/EventEffects](../Sts2Model/Run/Expedition/EventEffects.lean) · [Expedition/Events](../Sts2Model/Run/Expedition/Events.lean) · [CrystalSphere](../Sts2Model/Run/CrystalSphere.lean) | `EventModel.cs:241,561–601`、`CombatRoom.cs:27,53,188–194`、`HeistPower.cs:15–26`、`TheHunt.cs:42–51`、`RewardsSet.cs:97–100,146`、`SpecialCardReward.cs:36` | `eventPage` / `chooseEventOptionStep` / `applyEventEffect`：页、锁定条件、效果、子战斗与返回；水晶球的工具及点击有独立状态。 |
| [CrystalSphere](../Sts2Model/Run/CrystalSphere.lean) · [原生画面](../tools/Sts2HeadlessOracle/HeadlessSession.CrystalSphere.cs) | `CrystalSphereMinigame.cs:126–157,252–308`、`NCrystalSphereCell.cs:101–109,129–133`、`OneOffSynchronizer.cs:161–165`、`RewardsSet.cs:133–146` | 只能点击隐藏中心。先将所有物件转成奖励，再逐项填充，最后按展示顺序排列。药水在转换时先抽；金币填充即使上下界相同也会推进随机流。 |
| [Expedition/Rewards](../Sts2Model/Run/Expedition/Rewards.lean) · [Rewards](../Sts2Model/Run/Rewards.lean) | `ColorfulPhilosophers.cs:55–65`、`TheFutureOfPotions.cs:90–99,124–144`、`CardFactory.cs:90–105,290–307`、`CardReward.cs:153–169,328–337` | 指定职业和稀有度仍逐张掷升级；显式禁止升级抽样的交易在生成后升级，等待选择期间仍锁药。重掷保留来源与筛选器。 |
| [Expedition/Battle](../Sts2Model/Run/Expedition/Battle.lean) · [Run/PartyCombat](../Sts2Model/Run/PartyCombat.lean) | `RelicCmd.cs:35–55`、`CardSelectCmd.cs:419–464,505–559`、`Bootstrapper.cs:154`、`RunManager.cs:1184–1254,1808–1823`、`CombatManager.cs:1347–1372,1387–1415,1488–1499`、`Player.cs:849–852` | `combatRngs`、`acceptDriver`、`PartyBattle.settle`；指定遭遇仍须有当前房间，战败回调不执行胜场清理，格挡按各席最后状态保留。 |
| [Rooms](../Sts2Model/Run/Rooms.lean) · [Model/State](../Sts2Model/Model/State.lean) · [PowerCmd](../Sts2Model/Command/PowerCmd.lean) | `CombatState.cs:240–253`、`Creature.cs:378–399,765–773`、`MultiplayerScalingModel.cs:13–48`、`PowerCmd.cs:117–137`、`PowerModel.cs:499–512`、`ArtifactPower.cs:43`、`PlatingPower.cs:85`、`SkittishPower.cs:84`、`SlipperyPower.cs:41` | `prepareEncounterEnemies`：Niche 取最大生命，固定区间也推进；区分敌方生命、格挡与能力首次施加的多人倍率。 |
| [Odds](../Sts2Model/Run/Odds.lean) · [Run/Rewards](../Sts2Model/Run/Rewards.lean) | `PotionRewardOdds.cs:54–72`、`RewardsSet.cs:85–100,126–147,223–255`、`PlayerOddsSet.cs:22–26`、`PotionFactory.cs:76–95`、`GoldReward.cs:69–73`、`CardFactory.cs:90–109,215–305`、`WhiteBeastStatue.cs:11–22` | `rollStandardCombatRewards`：掉落判定与填充有先后；强制药水不重抽，实际赔率沿用 Float32。`LinkedRewardSet` 中的奖励互斥。 |
| [Silent](../Sts2Model/Content/Characters/Silent.lean) · [CombatPools](../Sts2Model/Content/CombatPools.lean) | `SilentCardPool.cs:24–137`、`CardPoolModel.cs:101–114`、`CardCreationOptions.cs:79–106,132–136`、`CardModel.cs:1225–1248`、`SilentPotionPool.cs:16–32`、`SharedPotionPool.cs:13–86`、`PotionFactory.cs:92–95` | 按职业、共享池和解锁条件过滤；不能按是否有模型程序删改抽样池。 |
| [Expedition/Rewards](../Sts2Model/Run/Expedition/Rewards.lean) · [Expedition/Events](../Sts2Model/Run/Expedition/Events.lean) | `CombatManager.cs:1391–1415`、`RewardsSet.cs:85–100,132–146,154–165,225–243`、`EncounterModel.cs:65–100`、`CardFactory.cs:245–307`、`NRewardsScreen.cs:575–589`、`RoyaltiesPower.cs:14–17`、`GoldReward.cs:69–73` | `resolveCombatRewards` / `settleBattleSeat`：各人金币、卡牌与精英遗物分别生成。末幕首领无默认奖励，追加金币和归还牌按产生顺序逐项填充，再排序展示。 |
| [Expedition/Claims](../Sts2Model/Run/Expedition/Claims.lean) | `PotionReward.cs:74–95`、`PotionCmd.cs:28–60`、`Player.cs:635–713` | `selectPotion` 在 TooFull 保留待领、NotAllowed 结清不入栏；`claimPotion` 要求实际入栏。两者都不重抽。 |
| [Run/Merchant](../Sts2Model/Run/Merchant.lean) · [Expedition/Merchant](../Sts2Model/Run/Expedition/Merchant.lean) | `MerchantInventory.cs:22–35,125–165,192–205,238–246`、`MerchantCardEntry.cs:36–48,65–90,108–143`、`MerchantRelicEntry.cs:36–49`、`MerchantPotionEntry.cs:27–34,49–90`、`RelicGrabBag.cs:156–173,218–272`、`CardFactory.cs:37–79`、`CardRarityOdds.cs:96–125`、`Rng.cs:189–196` | 报价沿 Shops 流生成；`stockNative`、`purchaseCard`、`purchasePotion`、`purchaseRelic` 与 `purchaseRemoval` 区分库存生成和购买。 |
| [Party/Choices](../Sts2Model/Run/Party/Choices.lean) · [Expedition/RestSite](../Sts2Model/Run/Expedition/RestSite.lean) | `MerchantSynchronizer.cs:38–52`、`RelicGrabBag.cs:193–272`、`RelicModel.cs:441–486`、`MendRestSiteOption.cs:76–151`、`MerchantRoom.cs:47–65`、`WongosMysteryTicket.cs:72–111`、`LetterOpener.cs:27–39,73–84,109–135` | `buy`、`mend`、`restSmith` 等按席位操作；库存公布、进房触发和购买后的监听不能调换。 |
| [PartyTreasure](../Sts2Model/Run/PartyTreasure.lean) | `OneOffSynchronizer.cs:79–121`、`TreasureRoomRelicSynchronizer.cs:95–116,204–329`、`RelicPickingResult.cs:38–95`、`NTreasureRoomRelicCollection.cs:382–410,476–497` | `openTreasure`、`treasureAwards`、`resolveTreasure` 分离开箱、分配与领取。 |
| [Party](../Sts2Model/Run/Party.lean) · [Run/PartyCombat](../Sts2Model/Run/PartyCombat.lean) | `ActChangeSynchronizer.cs:88`、`RunManager.cs:1327–1334,1418–1476,1535–1570`、`CombatState.cs:248`、`Creature.cs:378–390`、`NRewardsScreen.cs:575–598` | 首领后按全员进度返回地图或进入最终事件；`confirmVictory` 不等于最后一场首领战获胜。 |
| [OvergrowthFixture](../Sts2Tests/Fixtures/OvergrowthFixture.lean) · [SilentVictoryFixture](../Sts2Tests/Fixtures/SilentVictoryFixture.lean) | `Acrobatics.cs:14–34`、`CardSelectCmd.cs:653–679,721–734`、`Flechettes.cs:18–43`、`CalculatedVar.cs:62–70`、`Slice.cs:19–43`、`ExplosiveAmpoule.cs:18–36`、`Silent.cs:34–60`、`EncounterModel.cs:65–100`、`RewardsSet.cs:223–255`、`MerchantCardEntry.cs:36–48,114–142`、`RunManager.cs:1418–1454` | 已解析选项的跨战用例：升级、选牌、商店、营火和终局；不是从种子证明所有路线可达。 |

## 决策域

`PlayerAction` 只传入动作，不传入替换状态。使用 [vanillaDecisionRules](../Sts2Model/Content/Encounters/Decisions.lean) 组合局外钩子、战斗初始化和原版效果环境。决策域是 Lean 对多个原生界面的统一投影，不是一个同名 C# API。

| Lean 入口 | C# 定位 | 核对内容 |
|---|---|---|
| [Decision](../Sts2Model/Run/Decision.lean) | `PlayCardAction.cs:61–90`、`Player.cs:817–825`、`NetCombatCardDb.cs:33–47`、`CardReward.cs:203–256`、`CardRewardAlternative.cs:57–63` | `DecisionPoint.enter` 进入房间或启动遭遇。`observe` 按席位提出选项，`submit` 重读再执行；`submitQueue` 对批量出牌另作检查，`ballot` 处理整队投票。 |
| [RoomDecision/Domain](../Sts2Model/Run/RoomDecision/Domain.lean) · [RoomDecision/Selection](../Sts2Model/Run/RoomDecision/Selection.lean) | `MerchantInventory.cs:72–87,139–148`、`MawBank.cs:43–60`、`SmithRestSiteOption.cs:35–51`、`CardReward.cs:203–256`、`EventSynchronizer.cs:295–343`、`RestSiteSynchronizer.cs:189–193`、`TreasureRoomRelicSynchronizer.cs:272–283,400` | `PartyRun.roomDecisions` 绑定当前页面、商品、价格和候选；`RoomSelection.decode` 将有序位置映回候选值。跳过、取消与没有选择器不同。 |
| [RoomDecision](../Sts2Model/Run/RoomDecision.lean) · [Party/Choices](../Sts2Model/Run/Party/Choices.lean) | `MapSelectionSynchronizer.cs:100–124,199–250,274`、`EventSynchronizer.cs:146–205`、`TreasureRoomRelicSynchronizer.cs:136–148,204–329,385–400` | `applyRoom` 复核当前选项；多人用 `ballotSelections` 预览，按席位将投票与各自选牌交给 `applyBallot`，不能只交赢家的回复。 |
| [CombatDecision](../Sts2Model/Run/CombatDecision.lean) | `CardSelectCmd.cs:316–322,329–335`、`CardModel.cs:2520–2573`、`PlayerChoiceSynchronizer.cs:69–124` | `CombatDecision.project` 的选牌域只展示本席位可答的手动预留；牌堆取预留与当前候选交集，仅抽牌堆选择排序。提案选下标或 `skipped`，牌堆选实例 ID 列表。 |
| [CombatDecision](../Sts2Model/Run/CombatDecision.lean) · [Driver](../Sts2Model/Combat/Driver.lean) | `PotionModel.cs:264–299`、`UsePotionAction.cs:113–126`、`PlayCardAction.cs:61–90` | `canSubmit` 检查牌、目标、药水、结束及撤回；`submit` 仍运行真实驱动器，执行中可能中止。自动药水没有手动使用动作。 |

### Decision

[Decision](../Sts2Proofs/Decision.lean) · [DecisionTests](../Sts2Tests/DecisionTests.lean)

| 命题 | 可用的结论 |
|---|---|
| [`decision_submit_admitted`](../Sts2Proofs/Decision.lean#L9) | 单次 `submit` 成功 ⇒ 同一状态和席位的 `observe` 成功，当前域接受该动作。逆命题未给出。 |
| [`decision_selection_iff`](../Sts2Proofs/Decision.lean#L23) | 选牌回复可接受 ⇔ 选择号一致且位置列表解码成功。 |
| [`decision_replay_append`](../Sts2Proofs/Decision.lean#L30) | 固定规则下 `replay` 串接等于先跑前缀再以成功结果跑后缀；错误也保留。 |
| [`decision_witness_cut`](../Sts2Proofs/Decision.lean#L43) | 成功串接必有可达切点。只涉及 `replay` 的逐条 `submit`，不推出任意删步仍成功，也不覆盖独立的队列和投票入口。 |

### RoomDecision

[RoomDecision](../Sts2Proofs/RoomDecision.lean) · [RoomDecisionTests](../Sts2Tests/RoomDecisionTests.lean)

| 命题 | 可用的结论 |
|---|---|
| [`room_deck_position_sound`](../Sts2Proofs/RoomDecision.lean#L9) | 查到的牌在提示时全牌组的指定位置，实例号与请求一致。 |
| [`room_event_deck_complete`](../Sts2Proofs/RoomDecision.lean#L24) | 冻结牌组中的每个实例都能查到，包括前序效果刚加入的牌。 |
| [`room_fixed_selection_exact`](../Sts2Proofs/RoomDecision.lean#L33) | 固定配额提示确实出现时，候选多于配额，接受条件等价于 `selectDeckInstances` 原样返回所选 ID。 |
| [`room_decode_bounds`](../Sts2Proofs/RoomDecision.lean#L50) | 成功解码得到无重复、全在候选内的值；数量在界内或属于允许的空取消。 |
| [`room_success_was_offered`](../Sts2Proofs/RoomDecision.lean#L65) | `applyRoom` 成功 ⇒ 当前席位存在匹配动作且接受该选择的选项。 |
| [`room_multiplayer_requires_ballot`](../Sts2Proofs/RoomDecision.lean#L81) | 多席位时，地图、共享事件、宝箱投票不能通过单席位 `applyRoom` 成功。 |

### CombatDecision

[CombatDecision](../Sts2Proofs/CombatDecision.lean) · [CombatDecisionTests](../Sts2Tests/CombatDecisionTests.lean)

| 命题 | 可用的结论 |
|---|---|
| [`combat_pile_choice_mem`](../Sts2Proofs/CombatDecision.lean#L9) | 投影出的牌同时属于原预留和当前可选集合。 |
| [`combat_choice_answer_sound`](../Sts2Proofs/CombatDecision.lean#L30) | 非自动预留且玩家、选择号匹配时，紧凑选择器接受的回复也通过原 `PendingCardChoice.accepts`。 |
| [`combat_answer_has_reservation`](../Sts2Proofs/CombatDecision.lean#L52) | 能提交选牌回复 ⇒ 回答者是观察席位，存在 `prepareResume` 成功且接受回复的挂起项；不保证后续效果成功。 |

### 从差分反例回查

| 条件 | 原版依据 | 模型边界与核证 |
|---|---|---|
| 审判：先加诅咒再选变形目标；再次拒绝 | `Trial.cs:121–133,189–198`、`CardSelectCmd.cs:419–444`、`EventOption.cs:174–183`、`NAbandonRunConfirmPopup.cs:131–157` | [事件选牌](../Sts2Model/Run/RoomDecision/Domain.lean)使用提示时的牌组；关闭确认框不等于放弃。见上方两条位置定理。 |
| Tutor 由队友作答，队友可能已准备或没有候选 | `BranchingPlayerChoiceContext.cs:26–32,75–115`、`HookPlayerChoiceContext.cs:178–226`、`CardSelectCmd.cs:286–308,347–350` | [`party_choice_hook_ids`](../Sts2Proofs/PartyCombat.lean#L142) 规定两个计数器递增；[`party_choice_hook_owner`](../Sts2Proofs/PartyCombat.lean#L166) 规定回答者与选择号。 |
| 一人选择锻造目标时另一人治疗 | `MendRestSiteOption.cs:81–155`、`PlayerChoiceSynchronizer.cs:124–141,171–177` | [队伍营火](../Sts2Model/Run/Party/Choices.lean)中按席位预留选择，不冻结其他席位。 |
| 战斗奖励经过替换、额外奖励或多张卡牌奖励 | `LastingCandy.cs:151–167`、`CombatRoom.cs:260–270` | [`combat_offer_without_cards`](../Sts2Proofs/PartySettlement.lean#L136) 排除无卡奖励；[`combat_offer_once`](../Sts2Proofs/PartySettlement.lean#L144) 保证后续奖励行不重复推进。 |
| Vintage 和祈祷轮同时有效 | `RewardsSet.cs:131–147`、`Hook.cs:2059–2077`、`PrayerWheel.cs:24`、`Vintage.cs:10–29` | [奖励生成](../Sts2Model/Run/Expedition/Rewards.lean)先填充房间奖励，再追加、替换，最后只生成仍存在的新奖励。[`vintage_draws`](../Sts2Proofs/PartySettlement.lean#L153)、[`vintage_no_offer`](../Sts2Proofs/PartySettlement.lean#L168) 核对已有奖励行的抽数和计数器。 |
| 黄金罗盘的实例计数与地图 | `GoldenCompass.cs:33–53`、`GoldenPathActMap.cs:8–68` | [取得](../Sts2Model/Run/Acquisition.lean#L395)时把当前幕下标保存在持有者的遗物实例上。共享地图的重建不能代替实例更新。 |
| 最后一瓶药水引起选牌暂停 | `PotionModel.cs:303,339,353`、`BeltBuckle.cs:81–87,117–126` | [战斗投影](../Sts2Sim/ReplayWorker/Projection.lean#L201)读取已结算的 `beltBuckleApplied`；药水出槽不等于 `AfterPotionUse` 已运行。 |
| 胜利动作有多次选项回执 | `TheArchitect.cs:161–171,330–367` | [原生确认循环](../tools/Sts2HeadlessOracle/HeadlessSession.Travel.cs)逐句选择 0，最后 `PROCEED`；[事件路径审计](../tools/Sts2Replay/event_paths.py)不把对白当玩家分支。 |
| 沙坑初值与回合开始时最后一个敌人死亡 | `TheInsatiable.cs:68–78,135–137`、`CombatManager.cs:858,954`、`Hook.cs:944–966` | 沙坑按实际变体初始化。滚石击杀最后一敌后，不能把仍会调用的回合开始钩子和已失效的格挡结算一起跳过。 |

### 战斗搜索

[CombatSearch](../Sts2Model/Run/CombatSearch.lean) 是消费原版动作域的下游算法，不对应原版 AI。解决方案经 [RunSearch](../Sts2Sim/RunSearch.lean) 编码后可从原根重新提交。[`combat_plan_sound`](../Sts2Proofs/CombatSearch.lean#L131)、`combat_search_sound` 与 `combat_check_victory` 只断言成功返回时的执行结果；`combat_check_prefix` 和 `combat_replay_append` 说明可按输入前缀分解。节点或深度耗尽都不是不可胜证明。

## 回放边界

| 入口 | 参考源或输入 | 能回答的问题 |
|---|---|---|
| [Timeline](../Sts2Model/Replay/Timeline.lean) · [TraceCodec](../Sts2Model/Replay/TraceCodec.lean) | `CombatReplay`、`CombatReplayEvent`、`CombatReplayWriter`、`ChecksumTracker`、`NetFullCombatState` | `buildArchive`、`seek`、`forkTimeline`、`switchViewer` 操作 Lean 时间线；`computeStateChecksum` 是模型校验和，不是原生状态等价证明。 |
| [Wire](../Sts2Model/Replay/TraceCodec/Wire.lean) · [Encode](../Sts2Model/Replay/TraceCodec/Encode.lean) · [Decode](../Sts2Model/Replay/TraceCodec/Decode.lean) · [TraceCodec/Verify](../Sts2Model/Replay/TraceCodec/Verify.lean) | Lean Trace JSON v1 | 线格式、编解码、`verifyTraceChecksums`。`roomDrops` 保留每个接收者的混合掉落顺序；牌的战斗寿命和遗物累计进度独立于可见计数。不同于录制文件；不能从缺少的初始历史推断回合事件，出牌时不为未知 ID 猜测程序。 |
| [ReplayWorker](../Sts2Sim/ReplayWorker.lean) · [Session](../Sts2Sim/ReplayWorker/Session.lean) · [Snapshot](../Sts2Sim/ReplayWorker/Snapshot.lean) · [Execution](../Sts2Sim/ReplayWorker/Execution.lean) | `NetCombatCardDb.cs:33–59,105–127`、`PlayCardAction.cs:61–90` | `CombatSession` 保存编号映射；`restoreCombat` / `restoreStep` 从给定起点恢复；`replayCombat` / `runStep` 区分连续战斗与单步。 |
| [Intents](../Sts2Sim/ReplayWorker/Intents.lean) · [Projection](../Sts2Sim/ReplayWorker/Projection.lean) · [RunProjection](../Sts2Sim/RunProjection.lean) | `MonsterMoveStateMachine`、战斗和局外检查点 | `publishedMove` 与 `checkpointFrame` 观察实际状态，`project` 生成比较视图；不是下一步替换输入。 |
| [PartyReplay](../Sts2Sim/PartyReplay.lean) · [RunReplay](../Sts2Sim/RunReplay.lean) · [RoomActions](../Sts2Sim/RoomActions.lean) | `RunManager.cs:529–540,911–930,952–1010,1045–1085`、`PlayCardAction.cs:85–89`、`PotionReward.cs:78–91`、`EventSynchronizer.cs:158–193` | 区分投票后、进房前的重载点与中断战斗末态；世界和会话计数分开。 |
| [RunSession](../Sts2Sim/RunSession.lean) · [DecisionWire](../Sts2Sim/DecisionWire.lean) | `DecisionPoint`、`ActionDomain`（Lean 接口） | `offers`、`decode` 与 `handle` 连接有状态请求；传输格式不在决策域定理的结论中。 |
| [PartySession](../Sts2Sim/PartySession.lean) · [原生大厅](../tools/Sts2HeadlessOracle/HeadlessSession.Modes.cs) | `StartRunLobby.cs:270–333,516–581,764–874`、`NDailyRunScreen.cs:332–343,409–483,550–583`、`NCustomRunScreen.cs:858–887`、`CardReward.cs:188–232`、`RunManager.cs:1543–1622` | 多席登录顺序、每日独立抽取、自订互斥、个人奖励与商店次数。 |
| [无色牌](../Sts2Model/Content/Cards/Colorless.lean) · [机器人](../Sts2Model/Content/Cards/Defect.lean) | `BelieveInYou.cs:23–29`、`Ignition.cs:29–33` | 付费、消耗属于出牌者；能量和等离子球属于所选队友。 |
| [RunHistoryAudit](../Sts2Sim/RunHistoryAudit.lean) · [ActMapAudit](../Sts2Sim/ActMapAudit.lean) | `RunHistory`、`SerializableRun` | 只读账目和地图边审计，不能还原每一步玩家决策。 |
| [原生向量](../Sts2Tests/Data/micro_v01150.tsv) · [来源](../Sts2Tests/Data/micro_v01150.provenance.json) | `CardModel.cs:1998–2010` 等原版成员 | 区分支付请求与最后扣款。其余 [core](../Sts2Tests/Data/core.tsv)、[combat](../Sts2Tests/Data/combat.tsv)、[cards](../Sts2Tests/Data/cards.tsv)、[replay](../Sts2Tests/Data/replay.tsv)、[run](../Sts2Tests/Data/run.tsv) 按来源分层，旧版诊断不能计作当前版原生比对。 |

`EventSynchronizer.cs:453–462`、`TaskHelper.cs:26–41`、`CardSelectCmd.cs:802–841`：原版事件等待可能捕获异常，TestMode 的包选择也可能直接取首包。差分时要核对故障通知与真实选择，不能由没有回复反推玩家选了第一项。命令和数据格式见 [Sts2Replay](../tools/Sts2Replay/README.md)。

## 命题索引

按[证明库入口](../Sts2Proofs.lean)分组。每行首个命题可直接跳到声明，其余在同文件按名查找。`_iff` 要读两侧条件，`_preserves_` 要读具体保留字段；不要把单一计算样例当作全称命题。三个决策文件的命题及其方向见[决策域](#决策域)。

[伤害](#伤害与监听) · [牌堆](#牌堆与能力) · [回合与 AI](#回合状态机与怪物-ai) · [随机流](#随机流与角色) · [地图](#地图与房间) · [多人](#多人回放与结算) · [注册](#注册与名册)

### 伤害与监听

| 证明文件 | 与原版对照的性质 | 定理或计算见证 |
|---|---|---|
| [DamagePipeline](../Sts2Proofs/DamagePipeline.lean) | `Hook.ModifyDamage/Block` 非负与封顶、附魔顺序 | [`modifyDamageWithListeners_nonneg`](../Sts2Proofs/DamagePipeline.lean#L20)、`modifyDamage_nonneg`、`modifyBlockWithListeners_nonneg`、`modifyBlock_nonneg`、`damage_cap_dominates`、`capOnly_damage_eq`、`enchantment_applied_before_listeners` |
| DamagePipeline | 动力条件、首个回执、Stretch、Accuracy、Pen Nib | [`unpowered_ignores_powered_damage_modifiers`](../Sts2Proofs/DamagePipeline.lean#L164)、`unpoweredAttack_does_not_claim_attack_powers`、`firstUnblocked_ignores_later_hits`、`unpowered_ignores_powered_block_modifiers`、`stretch_ignores_unpowered_block`、`accuracy_ignores_unpowered`、`pen_nib_distinguishes_preview_binding_and_cap_only`、`thumbscrew_preserves_single_hit`、`suck_preserves_receipts_for_later_listeners`、`boneFlute_once_per_osty_attack` |
| DamagePipeline | `CreatureCmd.Damage` 穿甲、特定输入下的守恒与溢伤 | [`unblockable_bypasses_block`](../Sts2Proofs/DamagePipeline.lean#L263)、`truncate_ofNat`、`damage_block_hp_conservation`、`osty_redirection_conservation`、`damagePreBlockStage_overkill_conservation` |
| DamagePipeline | `CreatureCmd.cs:285–344,421–457,494–507`、`Corrupted.cs:30–33`：反应前修正、回执顺序、死亡攻击者短路。证明针对同一命中的纯解释与观察；续体和附魔用[行为见证](../Sts2Tests/TimelineTests.lean#L1357)核对。 | [`damageHit_attribution`](../Sts2Proofs/DamagePipeline.lean#L617)、`damageHit_receipts`、`damageSingleTarget_dead_dealer` |
| DamagePipeline | 易伤、虚弱及特定倍率；严格增加项以自然数伤害 ≥ 2 为前提 | [`vulnerable_factor_bounds`](../Sts2Proofs/DamagePipeline.lean#L397)、`vulnerable_damage_ge_unvulnerable`、`vulnerable_damage_strictly_gt_for_ge_two`、`vulnerable_with_paper_phrog_powered_and_unpowered`、`undyingSigil_requires_powered_doomed_other`、`conductorsBatonPower_powered_and_unpowered`、`weak_with_paper_krane_powered_and_unpowered`、`cruelty_and_debilitate_scale_vulnerable_and_weak` |
| [HookSafety](../Sts2Proofs/HookSafety.lean) | 监听快照、移除、Mod 冻结与排序 | [`runSnapshotHooksTraced_fst_eq`](../Sts2Proofs/HookSafety.lean#L27)、`snapshot_ignores_newly_added_listeners`、`snapshot_skips_removed_listeners`、`snapshot_cons_skips_dead`、`modHelper_pool_freeze_monotonic`、`modHelper_combat_sort_order_independent`、`modHelper_run_sort_order_independent` |
| HookSafety | 同类修饰与混合次序；Chemical X、Banshee’s Cry 的牌主隔离 | [`mod_additive_hooks_commute`](../Sts2Proofs/HookSafety.lean#L421)、`mod_multiplicative_hooks_commute`、`mod_mixed_add_mul_noncommutative`、`chemicalX_owner_order_and_melted`、`bansheesCry_live_discount`、`bansheesCry_ignores_teammate` |

### 牌堆与能力

| 证明文件 | 与原版对照的性质 | 定理或计算见证 |
|---|---|---|
| [CardPiles](../Sts2Proofs/CardPiles.lean) | `CardCmd` 升级、移除、插入、移牌的实例与总数 | [`upgradeProgram_preserves_card_identity`](../Sts2Proofs/CardPiles.lean#L33)、`removeCardById_none`、`removeCardById_some_perm`、`removeCardById_some_length`、`insertIntoPileList_perm`、`insertIntoPileList_length`、`moveCard_totalCount`、`moveCard_preserves_invariant`、`shuffleDiscardIntoDraw_totalCount`、`damageByLevel_accumulates` |
| [NativeSort](../Sts2Model/Core/NativeSort.lean) | 原生顺序模拟是输入置换，不等价于对 .NET 排序实现的证明 | [`nativeSort_perm`](../Sts2Model/Core/NativeSort.lean#L99) |
| [CardPile](../Sts2Model/Command/CardPile.lean) | 稳定洗牌保留元素 | [`stableShuffleCards_perm`](../Sts2Model/Command/CardPile.lean#L90)、`stableShuffleCards_length` |
| [CardPiles](../Sts2Proofs/CardPiles.lean) | 洗牌、索引、变形与克隆 | [`shuffleDiscardIntoDraw_preserves_invariant`](../Sts2Proofs/CardPiles.lean#L443)、`enterCombatPile_index`、`transform_preserves_card_index`、`cloneDeckForCombat_preserves_deck`、`transform_adjacent_order`、`moveCombatCard_piles` |
| CardPiles | 支付、统计范围与牌模型身份 | [`canPlay_implies_sufficient_resources`](../Sts2Proofs/CardPiles.lean#L528)、`chargeEnergy_capture_window`、`autoplay_energy_value_after_payment`、`capturePayments_lastStarsSpent`、`unexhaustedCardIds_exhaust_irrelevant`、`trickShot_preserves_nonDiscard`、`canonicalModel_toMutable_preserves_id`、`removeStoredCard_consumes_one` |
| CardPiles | 零费攻击记录的增量与本人本回合攻击次数上界 | [`zeroCostAttacks_record_start`](../Sts2Proofs/CardPiles.lean#L734)、`zeroCostAttacks_le_started` |
| CardPiles | 射击牌入堆、终场生成和批量抽取 | [`addToCombatPile_changes_arrows_iff`](../Sts2Proofs/CardPiles.lean#L75)、`addToCombatPile_shuffled_shoot`、`generateSampledCards_stopped`、`finishGeneratedCard_ending_records_only`、`reserveDrawPrefix_partition`、`reserveDrawPrefix_shortfall` |
| CardPiles、TurnMachine | 满手不重洗，单张回执对应实际入手实例，普通抽牌保持充能球槽位 | [`drawOneM_full_hand`](../Sts2Proofs/CardPiles.lean#L154)、`takeDrawTop_receipt`、`swift_defers_entire_draw`、`drawCardsBasic_preserves_orbCapacities` |
| [PowerSystem](../Sts2Proofs/PowerSystem.lean) | `PowerModel` 移除条件、列表有效性与唯一性 | [`shouldRemoveDueToAmount_false_iff`](../Sts2Proofs/PowerSystem.lean#L49)、`validPowerEntry_of_not_removed`、`filter_not_removed_preserves_valid`、`filter_preserves_uniqueness`、`map_filter_preserves_powerListInvariant`、`append_new_power_preserves_invariant` |
| PowerSystem | Artifact、首次跳过衰减、反伤、毒与 Doom | [`artifact_blocks_visible_debuff`](../Sts2Proofs/PowerSystem.lean#L169)、`tickDownDuration_clears_skip_without_decrementing`、`tickDownDuration_decrements_when_not_skipped`、`thornsBehavior_ignores_unpowered_attacks`、`poisonBehavior_schedules_live_instance`、`doomBehavior_side_timing`、`doomBehavior_requires_participant` |
| [TurnMachine](../Sts2Proofs/TurnMachine.lean) | 死亡批次、待败北与监听范围 | [`lethal_doom_switches_before_defeat`](../Sts2Proofs/TurnMachine.lean#L1853)、`dispatchBeforeDeath_preserves_players`、`enemy_start_consumes_pending_loss`、`death_batch_pending_iff`、`pendingLoss_blocks_nonplayer_heal`、`death_listener_scope`、`pendingLoss_disables_turn_vetoes` |
| [PowerSystem](../Sts2Proofs/PowerSystem.lean) | 攻击修饰、复活保护、终局否决与次要敌人 | [`ruinedHelmet_doubles_positive_strength_once`](../Sts2Proofs/PowerSystem.lean#L242)、`slowPower_scales_powered_attack_only`、`illusionPower_blocks_hitting_while_reviving`、`death_power_listener_veto`、`infestedPower_stops_combat_from_ending`、`plowPower_ceremonialBeast_applies_ritual_iff_dread`、`applyPower_minionPower_sets_secondary_enemy` |
| PowerSystem | 混合掉落、属性归属与反应队列 | [`roomDrop_recipient`](../Sts2Proofs/PowerSystem.lean#L365)、`roomDrop_other`、`possess_records_loss`、`possess_ignores_other_applier`、`possess_refund_backed`、`drainPowerReactionsFuel_clears_pending`、`drainPowerReactions_clears_pending`、`roomDrop_interleave` |

<a id="25-回合状态机与怪物-ai"></a>

### 回合状态机与怪物 AI

| 证明文件 | 与原版对照的性质 | 定理或计算见证 |
|---|---|---|
| TurnMachine | 终局阻止能量重置钩子，敌方回合末保留战斗检查点并按席结转 | [`ending_suppresses_energy_reset_hooks`](../Sts2Proofs/TurnMachine.lean#L2906)、[`enemy_end_preserves_checkpoint`](../Sts2Proofs/TurnMachine.lean#L2913) |
| [TurnMachine](../Sts2Proofs/TurnMachine.lean) | `MonsterMoveStateMachine` 的未决动作与已锁定意图 | [`pending_move_roll_iff`](../Sts2Proofs/TurnMachine.lean#L2828)、`prepareEnemyIntents_mandatory`、`prepareEnemyIntents_locked`、`plating_opening_guard` |
| TurnMachine | 状态机终止要求良构和有界秩；分支过滤、抽样与成员归属 | [`monster_stateMachine_terminates`](../Sts2Proofs/TurnMachine.lean#L314)、`randomBranch_cannotRepeat_excludes_last`、`randomBranch_useOnlyOnce_excludes_seen`、`randomBranch_cooldown_excludes_recent`、`staticMonsterTransition_stream`、`dynamicMonsterTransition_consumesOne`、`staticMonsterTransition_mem` |
| TurnMachine | 复活、槽位顺序与离场；见[怪物表](#怪物与遭遇) | [`enterMonsterReviveState_avoids_revive_loop`](../Sts2Proofs/TurnMachine.lean#L2567)、`createEnemy_reserves`、`addEnemy_perm`、`orderEnemies_pairwise`、`detachEnemy_membership`、`detachEnemy_nextId_monotone`、`nested_creature_action_defers_cleanup` |
| TurnMachine | 首手重排、遗物及清空手牌的时机 | [`prepareOpeningDraw_perm`](../Sts2Proofs/TurnMachine.lean#L46)、`prepareOpeningDraw_count_capped`、`openingHandRelic_other_player`、`fiddle_allows_hand_draw`、`iceCream_still_resets_first_turn`、`demesne_does_not_increase_teammate_energy`、`spinner_channels_per_stack`、`emptyHandOwner_requires_live_empty_hand`、`unceasingTop_draw_iff_active_owner` |
| TurnMachine | `CombatManager.CheckWinCondition` 条件下的胜负与否决 | [`checkWinCondition_none_ongoing_when_stopped`](../Sts2Proofs/TurnMachine.lean#L123)、`pendingLoss_implies_defeat`、`checkWinCondition_respects_stopCombatHook`、`victory_iff_conditions`、`win_loss_mutually_exclusive` |
| TurnMachine | 球槽容量、拔箭和逃跑 | [`orb_turn_end_passives_preserve_or_clear_capacity`](../Sts2Proofs/TurnMachine.lean#L1802)、`dispatchCurrentHpChanged_preserves_orbCapacities`、`healWithHooks_preserves_orbCapacities`、`dispatchHpLost_preserves_or_clears_capacity`、`dislodgePlayerArrows_preserves_orbCapacities`、`escapeCreature_preserves_orbCapacities`、`escapeCreature_not_targetable` |
| TurnMachine | 回合末、重洗、抽牌与层数见证 | [`runSideTurnEndLifecycle_noop_when_not_in_progress`](../Sts2Proofs/TurnMachine.lean#L1828)、`lethal_burn_ends_player_side`、`darkEmbrace_ethereal_draw_after_flush`、`jossPaper_ethereal_keeps_remainder_after_flush`、`draw_recycle_triggers_owner_relics_once`、`poison_trigger_uses_living_opponents_and_bypasses_block`、`automation_own_draw_keeps_independent_counters` |
| TurnMachine | 计数、随机费、直伤与起手抽牌 | [`panache_two_instances_skip_and_trigger_independently`](../Sts2Proofs/TurnMachine.lean#L2072)、`snecko_oil_samples_only_eligible_hand_cards`、`letter_opener_uses_direct_unpowered_damage`、`noDraw_allows_hand_draw`、`mandatoryExhaust_accepts_live` |
| TurnMachine | 进阶比较与开场遗物 | [`ascensionVal_eval_monotone_when_asc_ge_base`](../Sts2Proofs/TurnMachine.lean#L2299)、`crackedCore_turn2_noop`、`divineRight_afterCombatRoomEntered`、`songBow_afterCombatRoomEntered`、`redSkull_noop_outside_combat`、`symbioticVirus_turn2_noop`、`exerciseMat_turn2_noop`、`beltBuckle_dexterity_toggles_cleanly`、`stoneCalendar_triggers_turn7_only`、`girya_afterCombatRoomEntered_applies_lifts_strength` |
| TurnMachine | 阵型、复活与持有者条件 | [`surrounded_backAttack_multiplier_matches_facing`](../Sts2Proofs/TurnMachine.lean#L2729)、`sloth_blocks_play_at_limit`、`adaptable_retention_and_hitting`、`paperCuts_requires_powered_hp_loss`、`dispatchConfirmedDeath_preserves_orbCapacities`、`setHpToOne_preserves_orbCapacities`、`setMonsterMoveImmediate_sets_move_and_preserves_orbCapacities` |
| TurnMachine | 临近终局时不再开启抽牌和能量修正、玩家回合开始新批次 | [`ending_turn_setup_has_no_modifiers`](../Sts2Proofs/TurnMachine.lean#L2924)、`ending_blocks_fresh_player_start_passes` |

### 随机流与角色

| 证明文件 | 与原版对照的性质 | 定理或计算见证 |
|---|---|---|
| [Determinism](../Sts2Proofs/Determinism.lean) | 相同输入得到相同序列；置换保留长度与元素。这不是与 C# 实现的普遍等价。 | [`splitmix64_deterministic`](../Sts2Proofs/Determinism.lean#L21)、`xoshiro_ofSeed_deterministic`、`xoshiro_nextULong_deterministic`、`rng_nextULong_stream_deterministic`、`unstableShuffle_deterministic`、`unstableShuffle_preserves_length`、`unstableShuffle_preserves_elements` |
| Determinism | 动作队列串接与同步，XXH64 命名流样例 | [`actionQueue_multiplayer_deterministic`](../Sts2Proofs/Determinism.lean#L58)、`actionQueue_preserves_sync_invariants`、`actionQueue_nil`、`actionQueue_append`、`xxh64String_matches_native_rng_streams` |
| Determinism | 遭遇流与抽样的成员、非空条件、消耗 | [`forEncounter_deterministic`](../Sts2Proofs/Determinism.lean#L117)、`nextItem_nil`、`nextItem_nonempty`、`nextItem_mem`、`takeRandom_distinct_eligible`、`rollSpawnHp_consumes_one` |
| [Mechanics](../Sts2Proofs/Mechanics.lean) | 球槽、Focus、Glass、Osty 与 Doom | [`orbQueue_addCapacity_le_max`](../Sts2Proofs/Mechanics.lean#L32)、`orbQueue_removeCapacity_le_max`、`plasma_immune_to_focus`、`effectivePassiveVal_nonneg`、`glass_evoke_is_double_passive`、`glass_passive_nonneg`、`dieForYou_ignores_unpowered`、`dieForYou_ignores_dead_osty`、`isCreatureDoomed_iff`、`metronome_ignores_team_channels` |
| Mechanics | 玩家、星星、锻造与箭槽 | [`updatePlayer_findPlayer`](../Sts2Proofs/Mechanics.lean#L121)、`forgeSovereignBlade_stopped_noop`、`loseStars_le_available`、`retrieveArrowSlot_retrieved_none`、`impaledCounterAfterHit_bounded`、`gainArrowSlot_appends`、`retrieveArrowSlot_away_some` |
| Mechanics | 旋律标签上界、出牌身份、弃牌费用和领域 | [`melodiesThisTurn_le_three`](../Sts2Proofs/Mechanics.lean#L183)、`isFirstMelodyPlayThisTurn_ignores_result_pile`、`freeSkill_lateCost_ignores_discarded_card`、`dreadBeforeRoomEntered_boss_clears_dominion`、`firstStartedMelodyCount_ignores_result_pile`、`negativeStarCost_preserved_free`、`dreadAfterActEntered_bane` |

### 地图与房间

| 证明文件 | 与原版对照的性质 | 定理或计算见证 |
|---|---|---|
| [Daily](../Sts2Proofs/Daily.lean) | 日期阵容和修饰符校验 | [`validateCustomModifiers_admission`](../Sts2Proofs/Daily.lean#L53)、`dailyCharacters_roster`、`dailyCharacters_take`、`pick2Good1Bad_count` |
| [ModeMaps](../Sts2Proofs/ModeMaps.lean) | 线性后继、行号递增与倍率取整 | [`blitz_strictly_increasing`](../Sts2Proofs/ModeMaps.lean#L25)、`blitz_successor`、`bigGameHunter_nearest_even` |
| [ModePools](../Sts2Proofs/ModePools.lean) | 奖励池前缀、跨角色并集、商店首个外来类别和移除幂等 | [`cardRewardPools_preserves_prefix`](../Sts2Proofs/ModePools.lean#L8)、`cardRewardPools_prior_union`、`merchant_first_foreign_class`、`pruneRelicBag_idempotent` |
| [BlitzMerchant](../Sts2Proofs/BlitzMerchant.lean) | 商品身份、领取标记和最后一次领取关闭余项 | [`blitz_last_pick_exhausts_stock`](../Sts2Proofs/BlitzMerchant.lean#L32)、`blitz_slot_payload_stable`、`blitz_purchase_marks_used`、`blitz_earlier_pick_preserves_others` |
| [EventSettlement](../Sts2Proofs/EventSettlement.lean) | 致死事件、后续效果短路与终局提交 | [`event_terminal_commit`](../Sts2Proofs/EventSettlement.lean#L36)、`event_lethal_gold`、`event_return_skips_suffix` |
| [MapTopology](../Sts2Proofs/MapTopology.lean) | 合法路径与行递增前提下的拓扑 | [`validPath_row_strictly_increasing`](../Sts2Proofs/MapTopology.lean#L28)、`validMap_acyclic`、`validPath_length_bounded`、`validPath_from_zero_le_bound`、`linearActMap_step`、`eventOnlyAct_roll` |
| MapTopology | 赔率不变量针对 `Dec` 版本，不是 Float32 逐位证明 | [`cardRarityOdds_offset_invariant`](../Sts2Proofs/MapTopology.lean#L124)、`cardRarityOdds_rare_resets`、`cardRarityOdds_boss_always_rare`、`unknownMapPointOdds_never_rolls_negative`、`relicGrabBag_pullFromFront_decreases_count` |
| MapTopology | 原始方向、剪枝入边、平移层号、导航预览 | [`rawStep_exists`](../Sts2Proofs/MapTopology.lean#L304)、`rawStep_local`、`nextCoord_succeeds`、`prunePoint_incidence`、`relocate_preserves_layers`、`previewStep_iff`、`previewStep_preserves_draws` |
| [RoomInvariants](../Sts2Proofs/RoomInvariants.lean) | 幕队列长度、双首领与共享古神 | [`generateActRooms_lengths`](../Sts2Proofs/RoomInvariants.lean#L556)、`generateActRooms_doubleBoss_distinct`、`sharedAncients_prefix`、`sharedAncients_nodup`、`doubleBoss_distinct`、`doubleBoss_draw`、`standard_poverty_without_scarcity`、`blitz_enemy_scaling` |
| RoomInvariants | 奖励抽取的消耗、边界、成员与去重 | [`monsterGold_rng_consumption`](../Sts2Proofs/RoomInvariants.lean#L609)、`monsterGold_bounds`、`rollDistinctPotions_length`、`rollDistinctPotions_subset`、`rollDistinctPotions_nodup`、`sampleDistinctCards_consumption`、`sampleDistinctCards_subset_nodup`、`rollMixedClassRewards_shape`、`rollMixedClassRewards_nonCombat` |
| RoomInvariants | 升级、牌组身份、选择与寄存 | [`stableUpgradeTargets_size_and_stream`](../Sts2Proofs/RoomInvariants.lean#L632)、`stableUpgradeTargets_subset`、`selectDeckInstances_exact`、`chosenTransform_eligible`、`freshDeckId_bounds`、`deckGainMaxHp_preserves_deficit`、`tickDeckCard_expires_iff`、`tickDeckCard_preserves_identity` |
| RoomInvariants | 附魔、临时副本与牌的费用 | [`deckEnchantment_fromModelId_roundtrip`](../Sts2Proofs/RoomInvariants.lean#L748)、`tezcatarasEmber_sets_zero_cost_and_eternal`、`slither_rejects_unplayable_and_costsX`、`spiral_requires_basic_strike_or_defend`、`steady_adds_retain_keyword`、`soulsPower_requires_and_removes_exhaust`、`perfectFit_shuffle_preserves_length`、`allocCombatCardDupe_marks_dupe_strips_exhaust_and_vanishes` |
| RoomInvariants | 拾取、免费购买与营火 | [`ancient_reset_missing_hp`](../Sts2Proofs/RoomInvariants.lean#L135)、`ancient_entry_hp_bounds`、`freeRemoval_consumes_one`、`freeCardPurchase_preserves_gold`、`cookRestSite_requires_two_removable`、`restoreRestSiteRelic_restores_all_and_preserves_inventory`、`meltFirstWax_first_live`、`meltFirstWax_inventory` |
| RoomInvariants | 事件、地图和稀有度筛选 | [`hatchRestSiteOption_deduplicated`](../Sts2Proofs/RoomInvariants.lean#L972)、`forcedEventQuest_forces_event_only_in_target_act`、`pullNextEvent_records_visit_and_applies_override`、`attachSpoilsMapToActMap_marks_first_treasure`、`crystalSphere_click_decrements_divinations`、`wingedBoots_exhausted_no_freeTravel`、`applyRunGoldGainDec_zero_multiplier_blocks_gain`、`relicGrabBag_hasAvailableRelics_iff_pullable`、`pullFromFrontMatching_eligible` |
| [RoomInvariants](../Sts2Proofs/RoomInvariants.lean) | 事件队列只能前进且不超过检查预算，首个合格未访槽位立即停止 | `event_cursor_bounds`、`event_cursor_stops_at_eligible` |
| RoomInvariants | 标记房命中当且仅当遗物未熔化、持有者与遗物匹配且包含坐标；换幕不清除命中关系 | [`marked_combat_iff`](../Sts2Proofs/RoomInvariants.lean#L1468)、`next_act_preserves_marked_combat` |
| [Expedition](../Sts2Model/Run/Expedition.lean) | 单席位派发边界 | [`lastAct_defaultBossRewards_rejected`](../Sts2Model/Run/Expedition.lean#L194)、`pendingAncient_cannot_leave`、`architect_proceed_records_victory`、`lockedEventOption_rejected` |

### 多人、回放与结算

| 证明文件 | 与原版对照的性质 | 定理或计算见证 |
|---|---|---|
| [ReplayTimeline](../Sts2Proofs/ReplayTimeline.lean) | 队列就绪最小 ID、暂停与提前恢复 | [`actionQueueSet_enqueue_increments_id`](../Sts2Proofs/ReplayTimeline.lean#L25)、`pickBestReady_some_of_eligible`、`pickBestReady_le_eligible`、`actionQueueSet_getReadyAction_is_min_id`、`actionQueueSet_pause_blocks_only_owner`、`actionQueueSet_early_resume_buffered_and_applied` |
| ReplayTimeline | 有效关键帧前提下定位、分叉和切换观察者 | [`replayEvents_nil`](../Sts2Proofs/ReplayTimeline.lean#L198)、`replayEvents_append`、`list_take_split`、`buildArchive_validKeyframes`、`keyframe_seek_exact_equivalence`、`forkTimeline_exact_equivalence`、`viewer_switch_preserves_seek_and_checksum` |
| ReplayTimeline | 列出的事件载荷往返、错误版本与已给定校验值；不是任意快照的往返 | [`decodeChoiceResult_encodeChoiceResult`](../Sts2Proofs/ReplayTimeline.lean#L411)、`decodeActionPayload_encodeActionPayload`、`decodeCombatReplayEvent_encodeCombatReplayEvent`、`decodeOutOfCombatSync_encodeOutOfCombatSync`、`decodeOpaqueDelta_encodeOpaqueDelta`、`decodeTimelineEvent_encodeTimelineEvent`、`decodeArchiveBundle_rejects_bad_version`、`verifyTraceChecksums_of_validKeyframes` |
| ReplayTimeline | 选择者、自动回复、药水目标与历史隔离 | [`execUsePotionResumable_rejects_automatic`](../Sts2Proofs/ReplayTimeline.lean#L592)、`fairyInABottle_shouldDie_false_for_owner`、`pendingCardChoice_rejects_wrong_chooser`、`pendingCardChoice_automatic_never_accepts_answer`、`ownFinishedThisTurn_ignores_other_player`、`ostyAttackCount_ignores_other_attacker`、`guilty_wire_preserves_lifetime`、`guilty_shuffle_independent_of_discard_order` |
| ReplayTimeline | 同步成功恰为动作获准、无错误且本人及远端都无挂起，保留整个结果 | [`requireComplete_ok_iff`](../Sts2Proofs/ReplayTimeline.lean#L603)、`requireComplete_reports_chooser`、`unmodeled_potion_rejected_without_consumption` |
| [RoomInvariants](../Sts2Proofs/RoomInvariants.lean) | 多人投票抽取与席位隔离 | [`party_vote_draw`](../Sts2Proofs/RoomInvariants.lean#L1390)、`party_update_other_slot` |
| [PartyCombat](../Sts2Proofs/PartyCombat.lean) | 多人缩放与回合边界 | [`party_block_unscaled`](../Sts2Proofs/PartyCombat.lean#L9)、`party_block_matches_hp`、`party_ally_power`、`party_waiting_iff`、`driver_flush_iff`、`driver_flush_excludes_input` |
| [PartyCombat](../Sts2Proofs/PartyCombat.lean) | 局部阵亡与嵌套效果 | [`party_partial_death_keeps_peer`](../Sts2Proofs/PartyCombat.lean#L52)、`party_nested_effect_keeps_cards`、`party_outer_effect_removes_only_cards` |
| [EventSettlement](../Sts2Proofs/EventSettlement.lean) | 选择暂停与点击拒绝 | [`event_potion_lock_during_reward`](../Sts2Proofs/EventSettlement.lean#L48)、`sphere_cleared_no_successor`、`party_loss_projection`、`lost_child_combat_no_resume` |
| PartyCombat | 动作恢复与自动监听 | [`driver_post_join_without_vote`](../Sts2Proofs/PartyCombat.lean#L106)、`driver_paused_blocks_both`、`party_resume_fresh`、`automatic_resume_preserves_stream`、`automatic_hook_blocks_answer_and_flush` |
| [PartySettlement](../Sts2Proofs/PartySettlement.lean) | 待领奖励阻止全队转场；战斗流回写与其他席位隔离 | [`party_rewards_block_transition`](../Sts2Proofs/PartySettlement.lean#L9)、`party_combat_streams`、`party_other_seat_unchanged` |
| PartySettlement | 交互领取与严格领取的两种失败后继；同种子席位更新与读档可交换，重复读档不重置遗物计数 | [`full_potion_preserves_reward`](../Sts2Proofs/PartySettlement.lean#L51)、`prohibited_potion_resolves_reward`、`party_reservation_scope`、`party_session_commutes_with_update`、`party_reload_idempotent`、`party_reload_keeps_item` |

### 注册与名册

| 证明文件 | 与原版对照的性质 | 定理或计算见证 |
|---|---|---|
| [Hook/Registry](../Sts2Model/Hook/Registry.lean) | 钩子名录分组 | [`hookCatalog_before_count`](../Sts2Model/Hook/Registry.lean#L106)、`hookCatalog_after_count`、`hookCatalog_modify_count`、`hookCatalog_should_count`、`hookCatalog_try_count` |
| [Content/Registry](../Sts2Model/Content/Registry.lean) | 监听与能力条目去重 | [`potionHookEntries_nodup`](../Sts2Model/Content/Registry.lean#L242)、`powerEntries_nodup`、`relicEntries_nodup`、`cardHookEntries_nodup`、`enchantmentEntries_nodup`、`monsterHookEntries_nodup` |
| Registry | 职业、古神拾取及战后替换 | [`allCharacterStarterRelics_modeled`](../Sts2Model/Content/Registry.lean#L331)、`allCharacterClassRelics_modeled`、`eventAncientPickups_modeled`、`relicDeckGrants_modeled`、`victoryReplacements_modeled` |
| [Run](../Sts2Model/Content/Relics/Run.lean) | 可叠加名单 | [`stackableRelics_exact`](../Sts2Model/Content/Relics/Run.lean#L683) |
| [Monsters/Verify](../Sts2Model/Content/Monsters/Verify.lean) | 怪物 ID 归属（含召唤） | [`overgrowthRosterIds_length`](../Sts2Model/Content/Monsters/Verify.lean#L77)、`allOvergrowthMonsters_modeled`、`hiveRoster_matches_act2`、`allHiveMonsters_modeled`、`allUnderdocksMonsters_modeled`、`allGloryMonsters_modeled` |
| [Overgrowth](../Sts2Model/Content/Encounters/Overgrowth.lean) | 遭遇及共享事件 | [`overgrowthEncounterCounts`](../Sts2Model/Content/Encounters/Overgrowth.lean#L297)、`overgrowthEncounters_length`、`overgrowthEncounters_nodup`、`allOvergrowthEncounterMonsters_modeled`、`allOvergrowthEvents_modeled`、`allSharedEvents_modeled` |
| [Underdocks](../Sts2Model/Content/Encounters/Underdocks.lean) | 遭遇组成、怪物与事件 | [`underdocksEncounterCounts`](../Sts2Model/Content/Encounters/Underdocks.lean#L147)、`underdocksEncounterRoster_exact`、`allUnderdocksEvents_modeled` |
| [Hive](../Sts2Model/Content/Encounters/Hive.lean) | 遭遇组成、怪物与事件 | [`hiveEncounterCounts`](../Sts2Model/Content/Encounters/Hive.lean#L139)、`hiveEncounterRoster_exact`、`allHiveEvents_modeled` |
| [Glory](../Sts2Model/Content/Encounters/Glory.lean) | 遭遇组成、怪物生命区间与事件 | [`gloryEncounterCounts`](../Sts2Model/Content/Encounters/Glory.lean#L122)、`gloryEncounters_nodup`、`allGloryEncounterMonsters_modeled`、`gloryEncounterRoster_exact`、`gloryEncounterHp_complete`、`allGloryEvents_modeled` |
| [Ancients](../Sts2Model/Content/Encounters/Ancients.lean) | 基础牌池下界 | [`scrollBoxes_basePools_sufficient`](../Sts2Model/Content/Encounters/Ancients.lean#L91) |
| [Encounters/PartyCombat](../Sts2Model/Content/Encounters/PartyCombat.lean) | 领域的战斗钩子 | [`allActDominions_haveCombatHooks`](../Sts2Model/Content/Encounters/PartyCombat.lean#L8) |
| [Quests](../Sts2Model/Content/Events/Quests.lean) | 任务事件计数与去重 | [`questEventEntries_length`](../Sts2Model/Content/Events/Quests.lean#L124)、`questEventEntries_nodup` |

## 出牌与选牌

[Model/Cost](../Sts2Model/Model/Cost.lean)、[Command/CardCmd](../Sts2Model/Command/CardCmd.lean)、[Command/CardPile](../Sts2Model/Command/CardPile.lean)、[Combat/EffectM](../Sts2Model/Combat/EffectM.lean)、[Combat/CardExec](../Sts2Model/Combat/CardExec.lean)。先区分支付、每段牌面、完成记录与整张牌归堆。

| 检索点 | C# 行号 | 先核对 |
|---|---|---|
| 费用 | `CardModel.cs:1998–2010`、`Hook.cs:1640–1660`、`CardEnergyCost.cs:94–133` | 局部修饰后负费用使 `ModifyEnergyCostInCombat` 早返，外层再钳到零。对照支付请求而非界面标价。 |
| 免费牌 | `FreeSkillPower.cs:14–63`、`FreeAttackPower.cs:14–63`、`FreePowerPower.cs:14–63`、`CardModel.cs:1998–2048,2049–2123` | 三种牌型分别在 Late 改 Hand / Play 中的费用；`BeforeCardPlayed` 消耗层数，不由最终支付额决定。 |
| 重复出牌 | `CardModel.cs:2049–2248`、`Hook.cs:727–741,1441–1459`、`DuplicationPower.cs:18–37`、`BurstPower.cs:19–42`、`OneTwoPunchPower.cs:19–42`、`KiVersePower.cs:19–41`、`SignalBoostPower.cs:15–31`、`EchoFormPower.cs:56–68`、`TagTeamPower.cs:19–43`、`ThrowingAxe.cs:27–63` | 先选归堆和段数；按段运行开始、牌面、完成与回调。重复牌面不是重新支付。 |
| 资源事件 | `BlackHolePower.cs:21–26`、`RightHandHand.cs:44–53`、`CardCmd.cs:99–130`、`IntimidatingHelmet.cs:24–30`、`IvoryTile.cs:26–32`、`ResourceInfo.cs:5–15`、`CardModel.cs:2064–2123,2159–2163` | `ResourceInfo`、实际支付与自动牌不能混用；核对最后一段与每段分别触发的监听。 |
| 手牌支付 | `PlayCardAction.cs:63–101`、`PlayerCombatState.cs:210–239`、`CardModel.cs:1998–2035`、`Hook.cs:583–590,1255–1262` | 一次确定两项价格。先捕获能量 X，付能量后必通知；再写耗星并扣星，正数才通知。[支付回调见证](../Sts2Tests/PowerWave6CTests.lean#L479)用 Mod 在中途加星，检验手牌读数、归堆和星 X。 |
| 预付自动牌 | `WhisperingEarring.cs:74–81`、`CardCmd.cs:99–130`、`CardEnergyCost.cs:134–142`、`FeralPower.cs:37–61` | 耳环代付后保留 X，但 `EnergyValue` 取回调后的余额。见[Skewer、Orbit、Feral 和 Ivory Tile 对照](../Sts2Tests/PowerWave6CTests.lean#L223)。 |
| X 与星费 | `CardModel.cs:1266–1301`、`Hook.cs:2192–2204`、`ChemicalX` | Eradicate、Heavenly Drill、Malaise、Skewer、Volley、Whirlwind、Stardust 查捕获值与修饰值，修饰不追扣资源。 |
| Replay | `CardModel.cs:482–511,1279–1287,2237–2248`、`Glam.cs:24–41`、`Spiral.cs:30–33`、`Transfigure.cs:27–44`、`CardSelectCmd.cs:653–679`、`SoldiersStew.cs:18–34`、`PlayerCombatState.cs:63–85` | 从基础次数、当回合增量到附魔，再到次数钩子；检查附魔何时禁用。 |
| 附魔与伤害 | `Adroit.cs:17–29`、`CardModel.cs:1337–1380,2123–2163`、`StretchPower.cs:35–111`、`Nimble.cs:20–22`、`Sharp.cs:15–21`、`Instinct.cs:13–19`、`Hook.cs:1379–1413,1552–1639`、`Corrupted.cs:20–31`、`CreatureCmd.cs:119–121,285–345`、`Momentum.cs:34–46`、`Vigorous.cs:18–37`、`Player.cs:813–821` | 附魔加算、乘算、牌面后格挡或自伤的次序不同；致死可能阻止完成记录。 |
| 附魔与克隆 | `Swift.cs:15–30`、`Sown.cs:13–27`、`CardPileCmd.cs:1016–1075`、`PlayerCmd.cs:29–41`、`CardModel.cs:1337–1380,2123–2163,2425–2446`、`Goopy.cs:25–46`、`Player.cs:813–821`、`BurningSticks.cs:44–53` | Swift / Sown 走抽牌与能量命令；Goopy 还需检查战斗实例是否有永久牌链接。 |
| 升级 | `RazorTooth.cs:13–29`、`CardType.cs:3–11`、`CardCmd.cs:279–309`、`Apotheosis.cs:22–36`、`PlayerCombatState.cs:63–85`、`Armaments.cs:23–38`、`CardSelectCmd.cs:746–792`、`CardModel.cs:887–909,2337–2367` | Razor Tooth 升级已出牌实例；Apotheosis 扫五堆，Armaments 基础版从手中选择。 |
| 等级 | `CardModel.cs:2340–2344,2368–2399`、`DingyDagger.cs:39–44,62–72`、`CalcifyPower.cs:15–29`、`CrushUnder.cs:37–52`、`CardCmd.cs:213–240` | Dingy Dagger 按新等级加伤；单次降级与移除全部升级分开。Calcify 另查攻击者是否为所持 Osty。 |
| 变形资格 | `Charge.cs:24–35`、`Seance.cs:26–38`、`Begone.cs:21–32`、`Guards.cs:23–35`、`CardSelectCmd.cs:266–313,653–680`、`CardModel.cs:843–860`、`CardCmd.cs:348–459,535–554`、`VitruvianMinion.cs:17–48` | 区分永久牌与战斗牌、抽牌堆与手牌的过滤和取消排队规则。 |
| 批量变形 | `Compact.cs:35–46`、`PunchOfJoy.cs:41–53`、`EcstasyPower.cs:33–47`、`CardCmd.cs:378–385,394–476,547–554`、`HexPower.cs:47–81`、`RingingPower.cs:34–59`、`SwordSagePower.cs:47–54` | 按原堆位置处理相邻实例；入战附着与克隆例外另查 Hex、Ringing、Sword Sage。 |
| 生成通知 | `CardFactory.cs:120–152`、`CardPileCmd.cs:280–312`、`CardCmd.cs:462–475,547–553`、`SoulboundPower.cs:35–43` | 工厂抽样、首次入堆、生成者通知是三个阶段；不能把含副作用的预览参数当作纯画面丢掉。 |
| 多人牌 | `Yoga.cs:27–43`、`PowerCmd.cs:36–51,71–92`、`BladeSymphony.cs:26–49`、`Shiv.cs:83–104`、`CardModel.cs:1225–1248` | 逐人生成与先固定参与者快照不同；区分施法者、接收者与生成者。 |
| 随机选牌 | `Cinder.cs:27–45`、`Rng.cs:300–309`、`CardCmd.cs:256–278`、`HiddenGem.cs:27–64`、`TrueGrit.cs:27–49`、`RunRngSet.cs:59–72` | 候选为空与单一候选的消耗不同；Hidden Gem 改实例 Replay，True Grit 的升级分支改选择方式。 |
| 恢复位置 | `CardSelectCmd.cs:266–353,653–746`、`Headbutt`、`Survivor`、`Dredge`、`Tutor` | 牌堆选择与手牌选择的取消策略不同。Tutor 的作答者可以不是动作所有者；回手也不等于抽牌。 |
| 阻塞选择 | `ToolsOfTheTradePower.cs:18–35`、`CardSelectCmd.cs:68–117,653–680,721–733`、`CardCmd.cs:172–205`、`KnowledgeDemon.cs:180–200` | Tools of the Trade 按答复顺序弃牌；Knowledge Demon 的选择在敌方动作内，不能由测试选择器的范围推断可跳过。 |
| 弃牌与 Sly | `CardCmd.cs:147–205,746–755`、`CalculatedGamble`、`Prepared`、`HiddenDaggers`、`MasterPlanner` | 按入堆前状态确定自动出牌；弃牌、补抽、自动出牌和造 Shiv 保持各自顺序。 |
| 自动出牌 | `CardPileCmd.cs:1162–1212`、`CardCmd.cs:51–130,279–309`、`Cascade.cs:17–24`、`Havoc.cs:19–26`、`TheDevil.cs:19–32`、`CardModel.cs:1474–1490,2337–2367`、`CardEnergyCost.cs:353–384` | 批量预留到 Play 后逐张执行；The Devil 用耗尽前的手牌快照，自动出牌不等于普通抽牌。 |
| 虚无 | `BansheesCry.cs:42–68`、`Hook.cs:329–349`、`HexPower.cs:26–36` | Banshee’s Cry 入场查历史，普通出牌后查当时关键词；Hex 可能改变结论。 |
| 药水 | `PotionModel.cs:264–299`、`UsePotionAction.cs:113–126`、`FairyInABottle`、`Ambergris`、`EntropicBrew`、`Sozu` | 区别使用者、受益者和施加者。自动死亡保护不走手动使用；额外回合、空槽生成另查能力和禁用条件。 |

### 按实例追查

同名类位于 `Models.Cards`、`Models.Relics`、`Models.Powers` 或 `Models.Potions`，可从[清单](model_behavior_inventory.json)查覆盖成员行号。下列分组指向需要区分的分支，不表示同组共用一个程序。

| 入口 | C# 类 | 排查条件 |
|---|---|---|
| 抽牌与直接入手 | `CardPileCmd.cs:1010–1069,1199–1208`、`Hook.cs:253–269`、`PagestormPower.cs:19–26`、`StratagemPower.cs:17–27`、`Fiddle.cs:23–45` | [额外抽牌只进入自身批次和完整历史](../Sts2Tests/PowerWave6DTests.lean#L627)。[重洗选牌](../Sts2Tests/PowerWave6DTests.lean#L663)不触发抽牌；后续监听读取选后的手牌，外层再检查容量。 |
| 同步效果与选牌 | `CardSelectCmd.cs:285–315,655–705`、`HellraiserPower.cs:42–71`、`Ashwater.cs:23–32` | [自动打击后洗牌](../Sts2Tests/PowerWave6DTests.lean#L702)不能跳过子动作或代答。[药水主动选零张](../Sts2Tests/PotionTests.lean#L243)消耗药水并同步答案，缺少答案不算完成。 |
| 造牌与分批 | Shiv、BladeDance、TheMoon、FanOfKnivesPower、Haze、GraveWarden、BoostAway、FightThrough、GunkUp、MightyShield、MightyWeapon、Overclock、Turbo、ArsenalPower、PillarOfCreationPower | 先分配整批还是逐张创建；满手溢出与生成监听的先后。 |
| 牌堆与手牌选择 | Hologram、Graveblast、Wish、SecretTechnique、SecretWeapon、LockedIn、CosmicIndifference、NeowsFury、Purity、Cleanse、Acrobatics、DaggerThrow、Brand、BurningPact、Scavenge | 选择前已结算的效果、候选上限、`CancelPlayCardActions` 与暂停后继续执行的位置。 |
| 弃牌与临时关键词 | Tingsha、ToughBandages、HandTrick、Sneaky、ShadowStepPower、DoubleDamagePower、MementoMori | 逐张弃牌回调，自动出牌目标和临时关键词清理。 |
| 费用与修饰窗口 | BulletTime、Enlightenment、ExpectAFight、KinglyKick、MomentumStrike | 绝对或相对修饰，X 费、临时星费与回合末清理。 |
| 动态基数 | AshenStrike、MindBlast、Bully、TimesUp、PerfectedStrike、CrescentSpear、PreciseCut、Mirage、NoEscape | `CalculatedVar.Calculate` 的输入取自牌堆、原价、目标或存活敌人。 |
| 历史筛选 | PullFromBelow、TearAsunder、HelixDrill、Radiate、Ftl、HarmonicShield、EvilEye、ForgottenRitual、DeathsDoor、GangUp、BeatIntoShape、Rend、Dominate | 比较回合印记、施加者、实际接收者；未完成出牌的支付和耗尽堆当前内容不能替代历史。 |
| 命中与击杀 | BlightStrike、Fisticuffs、Sunder、KnockoutBlow、Timber、BouncingFlask、MoltenFist、Spite | 按具体牌检查过杀是否计入、破盾、击杀与随机重取时机。 |
| 耗尽快照 | FiendFire、FlakCannon、SoulStorm、PactsEnd、SecondWind、FeelNoPainPower、CharonsAshes | 取快照的牌堆和时点、逐张耗尽回调、战斗结束后的命令守卫。 |
| 回合末 | Decay、Infection、BadLuck、Beckon、Orichalcum、FakeOrichalcum、CloakClasp、ScreamingFlagon、ObsidianVice、LunarPastry、ParryingShield | 主动打出与留手处理不同；注意 Plating 前后、弃手后与换边的区别。 |
| 房间与首回合 | Vajra、OddlySmoothStone、Anchor、FakeAnchor、HornCleat、CaptainsWheel、BagOfMarbles、BronzeScales、DataDisk、RedMask、TwistedFunnel、DiamondDiadem、Sai、FakeStrikeDummy | 进房、清格挡前后与第几次参与回合。 |
| 起手监听 | RingOfTheDrake、PaelsBlood、MachineLearningPower、PyrePower、EnergyNextTurnPower、RadiancePower、DrawCardsNextTurnPower、SummonNextTurnPower、ClarityPower、HibernatePower | 回合开始快照、重置后、起手修饰和抽牌后减层的区别。 |
| 批量加入与治疗 | NinjaScroll、FuneraryMask、BlessedAntler、RadiantPearl、BizarreLamp、BathTowel、BloodVial、FakeBloodVial、MeatOnTheBone、BurningBlood、BlackBlood | 起手前分配、首回合治疗、队友复活与胜利治疗的顺序。 |
| 球槽和被动 | Dualcast、MultiCast、Quadcast、Tempest、Barrage、Chill、CompileDriver、Darkness、TeslaCoil、LoopPower、Shatter、GoldPlatedCables、InfusedCore、RunicCapacitor、Metronome | 占用量与不同球种、物理首槽、激发时是否移除、是否重新抽目标。 |
| Osty 与 Soul | Dirge、Protector、Unleash、Squeeze、Rattle、BoneShards、Fetch、Snap、Flatten、RightHandHand、SentryModePower、SweepingGaze、Spur、LegionOfBone、NecroMasteryPower、CaptureSpirit、Reave、Severance | 召唤、治疗、原位复活与献祭；数攻击命令不同于数命中，Osty 承伤与玩家溢伤分开。 |
| 星星与锻造 | MiniRegent、Regalite、GalacticDust、SummonForth、TheSun | 首次花费、首次生成、跨战余额、回收或生成王剑。 |
| 玩家与目标 | RadiantTincture、FocusPotion、ReptileTrinket、HuddleUp、EnergySurge、Rally、Plot、GlimpseBeyond、SelfDeprecate | 使用者、牌主、施加者、受益者、生成者和活玩家列表。 |
| 数值与临时状态 | BloodPotion、BrightestFlame、Expose、HandDrill、SturdyClamp、HelicalDart、Hyperbeam | 治疗与生命上限、破盾与清除、临时属性到期各有触发端点。 |

## 回合与监听

[Combat/TurnLoop](../Sts2Model/Combat/TurnLoop.lean)、[Combat/Driver](../Sts2Model/Combat/Driver.lean)、[Command/HookEffects](../Sts2Model/Command/HookEffects.lean)、[Content/Relics/Opening](../Sts2Model/Content/Relics/Opening.lean)、[Content/Relics/CardFlow](../Sts2Model/Content/Relics/CardFlow.lean)。起手不是普通抽牌；计数器要同时看所有者、个人回合与复位时机。

| 检索点 | C# 行号 | 先核对 |
|---|---|---|
| 首手 | `RingOfTheSnake.cs:14–24`、`BagOfPreparation.cs:14–24`、`Hook.cs:802–816,1762–1794`、`CombatManager.cs:908–954`、`CardPileCmd.cs:1016–1074` | 两件遗物仅对持有者首手加牌；普通和 Late 修饰后回调，再移 Imbued 到底、其余 Innate 到顶。请求量不等于实际抽到的张数。 |
| 能量与球 | `PlayerCombatState.cs:176–191`、`Hook.cs:566–582,1848–1860,2499–2513`、`IceCream`、`DemesnePower`、`SpinnerPower`、`LightningRodPower` | 复位或累加先于重置后监听，监听先于起手；`NoEnergyGainPower` 限制效果增能，不是回合复位。 |
| 准备与空手 | `HellraiserPower.cs:42–73`、`UnceasingTop.cs:16–35`、`CombatManager.cs:799–845,894,1237–1241`、`RampartPower.cs:21–32`、`EntropyPower.cs:27–32`、`CardFactory.cs:171–212` | 侧回合设置暂停时不能重复派发；Hellraiser 可能嵌套自动出牌。Entropy 变形还受生成池过滤。 |
| 洗牌 | `CardPileCmd.cs:1016–1074,1082–1141,1162–1198,1204–1213`、`TheAbacus.cs:17–27`、`WhittlingKnife.cs:17–27`、`BiiigHug.cs:30–39` | 弃牌回收后先通知，再继续抽牌或预留自动出牌；监听可能再次改变牌堆。 |
| 抽牌监听 | `SpeedsterPower.cs:15–22`、`CorrosiveWavePower.cs:26–50`、`StratagemPower.cs:17–27`、`BiiigHug.cs:24–27`、`AutomationPower.cs:27–50`、`CacophonyPower.cs:20–38` | 区分起手过滤、逐张计数、个人与全队计数器；直接伤害不新建攻击命令。 |
| 混乱 | `ConfusedPower.cs:31–54`、`SneckoEye.cs:33–49`、`FakeSneckoEye.cs:31–39`、`SneckoOil.cs:43–65`、`RunRngSet.cs:139–142`、`Rng.cs:65–67,94–98`、`StringHelper.cs:139–151` | 核对 CombatEnergyCosts 流、抽到的实例和手牌筛选，不能用牌面标价推断 RNG 次数。 |
| 完成计数 | `Pocketwatch.cs:35–107`、`PanachePower.cs:44–75`、`Panache.cs:15–29` | 检查个人参与的回合切换；Panache 各实例独立，安装能力的那次出牌与后续计次不同。 |
| 攻击与技能计数 | `Shuriken.cs:90–113,123–129`、`Kunai.cs:90–113,123–129`、`OrnamentalFan.cs:90–113,123–127`、`Nunchaku.cs:59–72,88–100`、`Kusarigama.cs:39–43,87–122,132–138`、`Rng.cs:300–309`、`LetterOpener.cs:39–43,87–121,131–136` | 区分逐回合与跨战计数、单目标随机与全体直接伤害。 |
| 格挡触发 | `Permafrost.cs:33–52`、`TuningFork.cs:59–75,97–109`、`RippleBasin.cs:22–33`、`CombatHistoryEntry.cs:62–94`、`CardModel.cs:2159–2163`、`CreatureCmd.cs:875–919` | 区分每场首次能力牌、跨场技能计数与精确回合的出牌记录。 |
| 耗尽 | `DarkEmbracePower.cs:37–58`、`CombatManager.cs:1868–1895,1900–1933`、`NoDrawPower.cs:19–38`、`BurningSticks.cs:33–60`、`JossPaper.cs:60–74,102–149`、`ForgottenSoul.cs:16–29`、`CombatState.cs:439–466,582–638`、`Hook.cs:56–70,288–301` | `causedByEthereal` 不等于牌上有 Ethereal；延迟抽牌、复制与计数看触发实例及牌主。 |
| 回合末 | `CombatManager.cs:1635,1881–1904,1959–1965`、`Burn`、`Toxic`、`Doubt`、`Shame`、`RunicPyramid` | 先处理 Ethereal 和在手效果，后处理常规弃手；阻止弃手不能豁免自伤。 |
| 毒 | `PoisonPower.cs:31–39,55–80`、`EnvenomPower.cs:20–25`、`ConcoctPower.cs:21–34`、`CreatureCmd.cs:421–457`、`NoxiousFumesPower.cs:26–43`、`SneckoSkull.cs:19–29`、`PowerCmd.cs:123–131,231–239`、`Hook.cs:1226–1242` | 触发次数与逐次读取的毒层数分开；同一快照中前一个监听造成死亡，后续监听仍须复核存活。 |
| 嵌套抽牌 | `CardCmd.cs:172–205`、`CardPileCmd.cs:1037–1067,1133–1193`、`CreatureCmd.cs:421–457`、`CentennialPuzzle.cs:40–50`、`Hook.cs:253–269`、`HellraiserPower.cs:42–72`、`GremlinHorn.cs:24–30`、`ExplosivePower.cs:22–31` | 弃牌补抽、重洗与 Sly 分阶段；受击或死亡触发的抽牌也可在后续回执或清理前暂停。 |
| 开战属性 | `DelicateFrond.cs:12–22`、`TeaOfDiscourtesy.cs:36–64`、`KiWhip.cs:22`、`BottledSong.cs:40–55`、`Ocarina.cs:33–45` | 空槽、剩余场次、卡牌标签取自原生实例与覆盖成员，不从动画或 HUD 推断。 |
| 能力反应 | `ConstrictPower.cs:19–33` | Constrict 看回合末与死亡两条回调。反应、出牌流、池生成另见下方能力表。 |

按监听类型查 [Powers/Core](../Sts2Model/Content/Powers/Core.lean)、[Powers/Combat](../Sts2Model/Content/Powers/Combat.lean)、[Powers/Character](../Sts2Model/Content/Powers/Character.lean)、[Powers/Temporary](../Sts2Model/Content/Powers/Temporary.lean)、[Wave6Core](../Sts2Model/Content/Powers/Wave6Core.lean)、[Wave6Combat](../Sts2Model/Content/Powers/Wave6Combat.lean)、[Wave6CardFlow](../Sts2Model/Content/Powers/Wave6CardFlow.lean)、[Wave6Pools](../Sts2Model/Content/Powers/Wave6Pools.lean)；`powerEntries` 与临时属性映射分开，战斗注册不替代局外拾取。

## 伤害与死亡

[Hook/Pipeline](../Sts2Model/Hook/Pipeline.lean)、[Command/AttackCommand](../Sts2Model/Command/AttackCommand.lean)、[Command/CreatureCmd](../Sts2Model/Command/CreatureCmd.lean)、[Content/Relics/Combat](../Sts2Model/Content/Relics/Combat.lean)。命令、命中、接收者与回执组不是同一个计数单位。

| 检索点 | C# 行号 | 先核对 |
|---|---|---|
| 攻击绑定 | `PenNib.cs:53–65,94–166`、`RainShot.cs:63–76`、`VigorPower.cs:30–86`、`AimPower.cs:34–99`、`QuietusPower.cs:31–99`、`GigantificationPower.cs:28–84` | 对照预览、出牌、攻击开始与攻击结束。Pen Nib 绑定牌；Vigor、Aim、Quietus 核对命令和当时层数。 |
| 开始与攻后 | `Akabeko.cs:23–29`、`CreatureCmd.cs:751–773`、`SkittishPower.cs:56–86`、`PowerCmd.cs:124–143` | Akabeko 受首回合和参与者限制；Skittish 查同组第一个属于自己的回执。 |
| 溅射 | `Omnislice.cs:25–46`、`RainShot.cs:35–79`、`EchoingSlash.cs:23–34`、`AttackContext.cs:30–74` | 区分格挡、真实扣血与过杀；按实际接收者选择溅射对象，Cap 路径不重复叠加增伤。 |
| 回执分组 | `AttackCommand.cs:663–703,719–722`、`AttackContext.cs:55–59`、`SuckPower.cs:22–52`、`PainfulStabsPower.cs:24–58`、`CardPileCmd.cs:1237–1254` | Suck 按含非宠物正未格挡伤害的组数处理，不删除回执；Painful Stabs 另按实际命中生成牌。 |
| 生命损失 | `LavaLamp.cs:20–88`、`CreatureCmd.cs:303–354,421–457`、`CombatRoom.cs:222–227`、`DemonTongue.cs:19–36`、`BeatingRemnant.cs:35–82`、`CombatManager.cs:723–742`、`EmotionChip.cs:19,40–56`、`CombatHistoryEntry.cs:99–107`、`OrbCmd.cs:155–167` | Lava Lamp、Demon Tongue、Beating Remnant、Emotion Chip 对接收者、回合、穿甲和全挡有不同过滤。 |
| 转伤 | `CreatureCmd.cs:494–619`、`Hook.cs:1795–1847`、`BufferPower`、`TungstenRod`、`DieForYouPower` | 分别核对格挡前、未格挡量的目标改写，Osty 代伤与溢伤；只有改动实际整数损失的监听才进入相应通知。 |
| 直接命中宠物 | `CreatureCmd.cs:494–619`、`DamageResults.cs:24–39`、`ThornsPower.cs:16–22`、`ReflectPower.cs:19–24` | 主人也收到格挡回执，可触发 Reflect；不会重复归因。见[原始回执与格挡通知](../Sts2Model/Command/CreatureCmd.lean#L224)、[`directDamageResults_shared_block`](../Sts2Proofs/DamagePipeline.lean#L666)、`damageBlockStage_preserves_roster_hp` 和[宠物受击见证](../Sts2Tests/TimelineTests.lean#L1465)。 |
| Osty | `Poke.cs:30–38`、`AttackCommand.cs:238–244,535–564,702–703`、`SicEmPower.cs:24–31`、`OstyCmd.cs:77–81`、`CreatureCmd.cs:875–890,947`、`BoneFlute.cs:17–30`、`DieForYouPower.cs:40–51`、`Hook.cs:56–70,143–157` | 宠物攻击者与牌主分离；Sic ’Em 复活与 Bone Flute 计次均受攻击结算时序影响。 |
| 死亡清理 | `CreatureCmd.cs:735–793`、`AttackCommand.cs:538–564`、`MonsterModel.cs:448–469`、`CombatState.cs:263–317`、`DamageResults.cs:24–39`、`Creature.cs:679–691`、`Hook.cs:2626–2639`、`IllusionPower.cs:59–65` | 移除否决、死后回调、离场、能力清理和剩余次要敌人处理不可交换。 |
| Doom | `DoomPower.cs:30–102`、`BookRepairKnife.cs:22–31`、`CombatManager.cs:870–879,1847–1848,1904` | 按侧回合阶段发起整批，Fatal 需要核对整批结束后的原目标状态。 |
| 待败北与返还 | `CreatureCmd.cs:457,657–677,735–737,947`、`Hook.cs:56–70,2314–2334,2578–2602`、`SwipePower.cs:50–65` | 全队死亡触发待败北后，治疗、监听与回合否决条件改变；Swipe 按原牌主登记返还。 |
| 逃离 | `CreatureCmd.cs:820–856`、`CombatManager.cs:1454–1473,1506–1523`、`CombatState.cs:274–278`、`ArrowCmd.cs:261–266`、`EpicRetrieval.cs:42–47`、`FatGremlin.cs:50–79` | 逃离与死亡不同：先拔箭清理，再写逃离。敌方每次行动后检查终局，不能无条件继续执行后续怪物。 |

## 箭与旋律

[Command/ArrowCmd](../Sts2Model/Command/ArrowCmd.lean)、[Mechanics/Fool](../Sts2Model/Mechanics/Fool.lean)、[Mechanics/Melody](../Sts2Model/Mechanics/Melody.lean)、[Content/Cards/Fool](../Sts2Model/Content/Cards/Fool.lean)、[Content/Cards/Tokens](../Sts2Model/Content/Cards/Tokens.lean)。查箭要看目标与施加者；查旋律要看本回合的开始记录和重置记录。

| 检索点 | C# 行号 | 先核对 |
|---|---|---|
| 补箭槽 | `CardPile.cs:105–112`、`CardPileCmd.cs:487–518,854,1084–1103`、`Player.cs:817–826` | 战斗中加入 Shoot 牌与开战前克隆牌组不是同一时机。 |
| 射击 | `Fool.cs:47`、`PlayerCombatState.cs:138–153,181–185`、`Quiver`、`ArrowCmd.cs:63–70,97–156,164–198`、`RepeatShot.cs:31–44`、`CoveringFirePower.cs:23–35`、`WhistlingArrows.cs:32–37`、`AimPower.cs:34–99`、`QuietusPower.cs:31–99`、`HeavyShot.cs:52–54` | 尝试从最后一个可用槽取箭；`AfterArrowShot` 可能收到空槽。实际攻击和无槽响应分开。 |
| Impaled | `ImpaledPower.cs:27–43,63–126`、`CreatureCmd.cs:421–457,714–770` | 按目标、施加者维护队列；命中要求动力攻击、来源牌主匹配。计数归零拔队首，死亡另走整队回收。 |
| 附着与拔箭 | `ArrowCmd.cs:77–88,186–198,228–238,242–266`、`ExplosiveArrowsPower.cs:25–36`、`Twine.cs:24–32`、`YahPower.cs:22–29`、`EpicRetrieval.cs:42–47`、`Recall.cs:26–45`、`Uproot.cs:42–57`、`Wrest.cs:38–53`、`CardSelectCmd.cs:271–313,340–353` | 攻击后附着并通知；拔出时先出队、通知再归槽。Yah 按箭主获得能量；主动拔箭仍须核对目标和后续选择。 |
| 回执 | `RainShot.cs:35–79`、`CreatureCmd.cs:285–336,421–457,494–619`、`Hook.cs:2642–2698`、`AttackContext.cs:30–74`、`AttackCommand.cs:702–703`、`BlossomShot.cs:36–51` | Rain Shot 按首回执含过杀计算溅射；Blossom Shot 的 Stretch 要核对整组伤害与附着的先后。 |
| 成功分支 | `HobblingShot.cs:42–60`、`ArrowCmd.cs:122–156,186–198`、`TrickShot.cs:19–45`、`DivineShot.cs:23–45`、`SkyShot.cs:21–49` | 先检查占槽是否成功，再看施加减益、抽牌和默认归堆。 |
| Florescence | `Florescence.cs:21–32`、`PlayerCombatState.cs:73–85`、`CardCmd.cs:373–385,394–476`、`TheShot.cs:17–46` | 从手中选一张变为 The Shot；升级时先升级新牌。The Shot 为 Exhaust、基础伤害 20，升级加 5。 |
| Stretch | `StretchPower.cs:35–111`、`CreatureCmd.cs:857–919`、`BlockVar.cs:43`、`SovereignBlade.cs:53,232–250`、`Glitterstream.cs:30–36`、`ChoKi.cs:44–60` | `GainsBlock` 与实际获得动力格挡有别；Cho Ki 在格挡前快照层数，同一出牌可能多次获得格挡。 |
| 旋律集合 | `MelodyCmd.cs:38–66,101–145`、`MelodicShot.cs:32–62`、`KiRest.cs:56–64`、`WahBlast.cs:29–55`、`SteadyCadence.cs:38–44` | `MelodyCmd.Walk` 按出牌开始记录累计当前玩家的 Wah、Cho、Ki。Steady Cadence 写入 `MelodiesLost`，不是删除历史。 |
| 旋律减费 | `Coda.cs:33–59`、`ChoLimbs.cs:34–77`、`AllForOne.cs:29–46` | 以当前集合算费用，Coda 按标签种数，Cho Limbs 检查 Wah 或 Ki；弃牌堆查询也要走费用管线。 |
| 首次获得 | `LostLute.cs:23–36`、`LostLutePower.cs:25–48`、`CardModel.cs:2123–2163`、`Hook.cs:329–349`、`ViolentChordPower.cs:21–27`、`MelodyCmd.cs:52–61,101–121`、`ViolentChord.cs:16–31` | `IsFirstPlayOfMelody` 按出牌身份回读到该次开始；嵌套自动牌的开始或重置不能倒改外层的首次判定。 |
| 集齐与触发 | `LullabyPower.cs:39–69`、`PowerCmd.cs:111–160`、`Tune.cs:22–35`、`TunePower.cs:24–30`、`CombatManager.cs:1868–1895`、`MelodyCmd.cs:77–99` | Lullaby 区分多次集齐；Tune 在自己的 Ki 首次取得该旋律时借 `AfterCardPlayed` 加 Aim。 |

## 怪物与遭遇

[Combat/MonsterAI](../Sts2Model/Combat/MonsterAI.lean)、[Content/Encounters/Acts](../Sts2Model/Content/Encounters/Acts.lean)、[Content/Encounters/Slots](../Sts2Model/Content/Encounters/Slots.lean)、[Content/Monsters/Hooks](../Sts2Model/Content/Monsters/Hooks.lean)。差分时先区分开场阵型、已经公布的意图、实际行动与下一次取样；保留槽名和原始队列，不能从幸存者推回开局。

| 检索点 | C# 行号 | 先核对 |
|---|---|---|
| 公布与保留 | `MonsterMoveStateMachine.cs:44–78`、`MoveState.cs:27–36`、`CombatManager.cs:767–773,1515–1532`、`Creature.cs:563–569,727–736`、`ReattachPower.cs:52–64`、`DecimillipedeSegment.cs:152–165` | 普通玩家回合开始时检查待选招式。强制、临时招式与允许转出的招式不同；先前减员是否改变意图取决于公布时点。 |
| 随机分支 | `RandomBranchState.cs:115–128,130–167` | 按不可连用、仅一次、冷却条件过滤；静态和动态分支分别核对 MonsterAi 消耗。 |
| 召唤与眩晕 | `CombatState.cs:240–267,528–534`、`CombatManager.cs:748,767–772,1162–1175,1515–1519`、`PlatingPower.cs:41–55`、`Creature.cs:542–560,563–568`、`Ovicopter.cs:46,66–72`、`MonsterModel.cs:244–251`、`MonsterMoveStateMachine.cs:54–79`、`FlutterPower.cs:48–49` | 区分创建 ID、入场排序和眩晕后的意图；是否攻击看意图种类，不看是否造成伤害。 |
| [Encounters/Overgrowth](../Sts2Model/Content/Encounters/Overgrowth.lean) · [Monsters/Act1](../Sts2Model/Content/Monsters/Act1.lean) | `VantomBoss.cs:35–38`、`FuzzyWurmCrawlerWeak.cs:12–20`、`FuzzyWurmCrawler.cs:29–33,48–89`、`TunnelerWeak.cs:12–20`、`NibbitsWeak.cs:18–22`、`NibbitsNormal.cs:13–29`、`Nibbit.cs:70–93`、`ToadpolesWeak.cs:15–26`、`Toadpole.cs:69–85` | 生命区间和弱敌阈值；Nibbit 与 Toadpole 的初始招式按槽位或阵型索引决定。 |
| 缩小与潜地 | `ShrinkerBeetleWeak.cs:10–20`、`ShrinkerBeetle.cs:21–67`、`BeetleJuice.cs:19–35`、`ShrinkPower.cs:25–41,80–107`、`PowerCmd.cs:110–161,169–203`、`CreatureCmd.cs:751–773`、`BurrowedPower.cs:16–42`、`Creature.cs:524–543`、`MonsterModel.cs:425–430`、`Tunneler.cs:40–54,69–103,132–146` | 缩小区分永久与有限层及施加者；主动破盾和伤害破盾都要检查 Tunneler 的眩晕与后继。 |
| Plow | `CeremonialBeast.cs:55–59,192–197`、`PlowPower.cs:26–33` | 按人数、进阶与当前生命阈值核对 Ceremonial Beast 的眩晕和领域联动。 |
| [Encounters/Underdocks](../Sts2Model/Content/Encounters/Underdocks.lean) | `Underdocks.cs:15–48,68–112`、`ModelDb.cs:303–345`、`ActModel.cs:339–395,430–456,564–591`、`SeapunkNormal.cs:20`、`GremlinMercNormal.cs:48`、`LivingFogNormal.cs:33` | 首幕选择、解锁与首次发现；遭遇和召唤两条路径共同决定名册。 |
| [Monsters/Underdocks](../Sts2Model/Content/Monsters/Underdocks.lean) | `EncounterModel.cs:255–268`、`CorpseSlugsNormal.cs:19`、`CorpseSlugsWeak.cs:21`、`CorpseSlug.cs:93–110,138–148`、`TwoTailedRatsNormal.cs:28–43`、`TwoTailedRat.cs:117–144`、`ToadpolesWeak.cs:15`、`Toadpole.cs:69–85`、`PhantasmalGardenersElite.cs:36`、`LagavulinMatriarch.cs:179–200` | 同组起始偏移、前后排与具名槽位分别影响首招。 |
| [Powers/Underdocks](../Sts2Model/Content/Powers/Underdocks.lean) | `CorpseSlug.cs:87`、`FossilStalker.cs:45`、`GasBomb.cs:53`、`HauntedShip.cs:41`、`LivingFog.cs:61`、`PunchConstruct.cs:71`、`SewerClam.cs:29`、`SludgeSpinner.cs:38`、`Toadpole.cs:69`、`TwoTailedRat.cs:117`、`RavenousPower.cs:24`、`SmoggyPower.cs:22,39,47,64` | 开场招式、召唤、死亡反应，技能污染的入场、清除与出牌条件。 |
| 盗金与逃跑 | `GremlinMerc.cs:37–146`、`ThieveryPower.cs:15–29`、`SurprisePower.cs:18–45`、`HeistPower.cs:15–28`、`SneakyGremlin.cs:21–69`、`FatGremlin.cs:50–79`、`GremlinMercNormal.cs:53–69`、`CombatState.cs:240–253`、`Creature.cs:378–399,765–773`、`MultiplayerScalingModel.cs:32–39`、`CombatRoom.cs:235`、`EncounterModel.cs:65–102`、`RewardsSet.cs:225–230`、`GoldReward.cs:69–73` | 按席位保留盗取记录；死亡返还和逃跑影响普通金币是两条路径。检查创建与入场顺序以及 Niche 和 Rewards 两条流。 |
| 唤醒与伤害阈值 | `LagavulinMatriarch.cs:49–73,133–164,179–254`、`AsleepPower.cs:21–56`、`TerrorEel.cs:35–45,65–117`、`ShriekPower.cs:15–33`、`PhantasmalGardener.cs:36–50,93–152`、`SkittishPower.cs:56–87`、`SkulkingColony.cs:37–103`、`HardenedShellPower.cs:37–87` | 自然醒与破防惊醒；半血、首次命中、格挡与每侧损失上限单独核对。 |
| 首领阶段 | `SoulFysh.cs:50–74,120–218`、`WaterfallGiant.cs:69–99,204–325`、`SteamEruptionPower.cs:15–40` | Beckon 入堆和无实体循环；蒸汽累积、强制换招与引爆。 |
| [Encounters/Hive](../Sts2Model/Content/Encounters/Hive.lean) · [Monsters/Act2](../Sts2Model/Content/Monsters/Act2.lean) | `Hive.cs:17–51,71–109`、`ActModel.cs:339–395,430–456`、`BowlbugsNormal.cs:54–71`、`BowlbugsWeak.cs:27–34`、`ChompersNormal.cs:16–26`、`DecimillipedeElite.cs:35–49`、`DecimillipedeSegment.cs:120–178`、`TheInsatiable.cs:58–60` | 幕队列与遭遇成员次序；分节怪物的槽位不等同于抽签顺序。 |
| [Powers/Hive](../Sts2Model/Content/Powers/Hive.lean) | `SurroundedPower.cs:46–119`、`CrabRagePower.cs:31–40`、`DecimillipedeSegment.cs:123–178`、`ReattachPower.cs:30–108`、`PersonalHivePower.cs:23–42`、`VitalSparkPower.cs:25–98` | 朝向与背击、分节待机与再接合、晕眩牌生成和技能污染。 |
| 孵化与召唤 | `CreatureCmd.cs:39–72`、`CombatState.cs:240–253`、`Creature.cs:378–399,765–773`、`MultiplayerScalingModel.cs:32–44`、`Ovicopter.cs:82–96`、`TheObscura.cs:78–85`、`ToughEgg.cs:169–174` | 固定 HP 仍可能推进 Niche；核对直接抽生命与按场上已有生命去重的区别。 |
| 知识恶魔 | `KnowledgeDemon.cs:45–61,82–92,137–200`、`SlothPower.cs:22–51`、`DisintegrationPower.cs:19–26`、`CardModel.cs:1835–1838`、`Amnesia.cs:30–33`、`Disintegration.cs:25–28`、`MindRot.cs:25–28`、`Sloth.cs:25–28`、`WasteAway.cs:24–28`、`CardSelectCmd.cs:68–95`、`KnowledgeDemonDominion.cs:26–40`、`AmnesiaPower.cs:26–49`、`KnowledgeDemonBoss` | 状态牌的 `OnChosen` 与 `OnPlay` 不同；逐玩家作答，领域在首次抽牌前另有选择。 |
| 偷牌 | `ThievingHopper.cs:189–235`、`SwipePower.cs:50–78`、`SpecialCardReward.cs:86–104`、`FlutterPower.cs:27–56` | Swipe 的原实例按牌主进入奖励，领取才返还，逃跑不返还。另查 Flutter 和眩晕后继。 |
| 沙坑 | `TheInsatiable.cs:58–78,105–183`、`SandpitPower.cs:33–37,70–124`、`FranticEscape.cs:28–50`、`Hook.cs:1226–1242`、`CardPileCmd.cs:507–511` | 按玩家绑定，入堆走 Shuffle；到期、移除及 Frantic Escape 的实例费用分别处理。 |
| [Encounters/Glory](../Sts2Model/Content/Encounters/Glory.lean) · [Monsters/Act3](../Sts2Model/Content/Monsters/Act3.lean) | `Glory.cs:16–49,69–98`、`FabricatorNormal.cs:19–43`、`Fabricator.cs:24–35`、`ActModel.cs:261–268,339–395,430–441`、`RunManager.cs:808–831` | 幕队列、古神、发现顺序与双首领；直接成员外还要追召唤池。 |
| 机器人 | `Fabricator.cs:41–118`、`MonsterModel.cs:420–422`、`EncounterModel.cs:241–244`、`CreatureCmd.cs:54–75,735–768`、`CombatState.cs:240–253`、`Creature.cs:378–399,765–773`、`MultiplayerScalingModel.cs:32–46`、`Guardbot.cs:40–54`、`Noisebot.cs:44–64`、`CardPileCmd.cs:509`、`Stabbot.cs:25–53`、`Zapbot.cs:25–51`、`HighVoltagePower.cs:18–27`、`Axebot.cs:40–55,84–136`、`StockPower.cs:17–40`、`AxebotsNormal` | 召唤检查存活数、上次种类和首个空槽；Stock 替换要核对新实例、位置与剩余次数。 |
| 骑士及同伴 | `FrogKnight.cs:37–43,63–119`、`LivingShield.cs:30–78`、`RampartPower.cs:18–32`、`PowerModel.cs:510–513`、`MechaKnight.cs:48–56,78–140`、`SlimedBerserker.cs:45–95`、`SoulNexus.cs:26–32,78–116`、`FlailKnight.cs:42–64`、`SpectralKnight.cs:42–68`、`MagiKnight.cs:57–112`、`GlobeHead.cs:43–89`、`KnightsElite`、`GalvanicPower` | 核对生命阈值、独存分支、开场动作、状态牌入堆与附着。 |
| [Powers/Glory](../Sts2Model/Content/Powers/Glory.lean) · [Powers/GloryCards](../Sts2Model/Content/Powers/GloryCards.lean) | `TheLost.cs:21–60`、`TheForgotten.cs:20–67`、`PossessStrengthPower.cs:31–67`、`PossessSpeedPower.cs:31–67`、`PowerCmd.cs:129–161,233–252`、`CreatureCmd.cs:756–771`、`DampenPower.cs:41–70`、`HexPower` | Possess 只记实际负变化；死亡后归还属性与恢复 Dampen 原等级都依赖原实例和施加者。 |
| Test Subject | `TestSubject.cs:81–113,172–188,201–230,263–349`、`AdaptablePower.cs:24–60`、`CombatManager.cs:1506–1518`、`PainfulStabsPower`、`NemesisPower` | 死亡后的保留、复活阶段与可受击性；未格挡命中生成 Wound。 |
| 卷轴与裁判 | `ScrollOfBiting.cs:73–125`、`PaperCutsPower.cs:16–23`、`CreatureCmd.cs:1072–1099`、`OwlMagistrate.cs:95–146`、`EncounterModel.cs:255–267`、`ScrollsOfBitingWeak.cs:18–31`、`ScrollsOfBitingNormal.cs:16–33`、`SoarPower` | 开场轮转、各段穿盾后的生命上限损失、动力攻击减伤。 |
| Queen | `Queen.cs:129–168,175–256`、`TorchHeadAmalgam.cs:32–65`、`ChainsOfBindingPower.cs:33–98`、`QueenBoss` | 随从死亡能否中断已公布招式，Bound 如何限制手动与自动出牌。 |
| Aeonglass | `Aeonglass.cs:42–98,111–184`、`WitheringPresencePower.cs:46–58`、`Wither.cs:54–100`、`RunManager.cs:1418–1454,1535–1570`、`TheArchitect.cs:330–369` | Wither 数量、强度递增与手牌末伤害。首领战后另有 Architect 流程。 |

## 古神与遗物

[Content/Encounters/Ancients](../Sts2Model/Content/Encounters/Ancients.lean)、[Content/Relics/EventAncient](../Sts2Model/Content/Relics/EventAncient.lean)、[Content/Relics/Run](../Sts2Model/Content/Relics/Run.lean)、[Run/Expedition/Pickups](../Sts2Model/Run/Expedition/Pickups.lean)。已给定的访问选项、按种子生成的选项和实际拾取分开查。

| 检索点 | C# 行号 | 先核对 |
|---|---|---|
| 资格与池位 | `AncientEventModel.cs:165–185,259–276,299–357`、`Neow.cs:219–293`、`Kaleidoscope.cs:24–31`、`ScrollBoxes.cs:50–61`、`MassiveScroll.cs:19–22`、`RunManager.cs:808–817`、`ModelDb.cs:192`、`Darv.cs:151–202`、`Orobas.cs:86–120,214–235`、`TouchOfOrobas.cs:119–122`、`ArchaicTooth.cs:29–50,148–151`、`Tezcatara.cs:55–108,202–210`、`Tanx.cs:30–45,138–146`、`Vakuu.cs:41–95,245–248` | Neow 入场、冲突排除与牌池门槛；后续候选要看幕、解锁和牌组。 |
| 池抽取 | `AncientEventModel.cs:165–185,259–276,281–357`、`Pael.cs:25–78,171–191`、`Nonupeipe.cs:36–49,144–154`、`BeautifulBracelet.cs:31–37`、`EventModel.cs:241`、`Tezcatara.cs:57–109,202–210`、`Vakuu.cs:43–98,245–248` | 事件独立流、入场治疗、Pael 分池和 Nonupeipe 单池去重；展示位置不等于池索引。 |
| 选项抽样 | `Neow.cs:68–110,219–293`、`Tanx.cs:138–146`、`Nonupeipe.cs:144–154`、`Darv.cs:151–203`、`DustyTome.cs:51–56`、`Orobas.cs:213–235` | 按原池顺序检查抽取、洗牌与额外随机判定，单元素抽取也可能前进。 |
| 永久附魔 | `RelicCmd.cs:35–54`、`PaelsClaw.cs:32–42`、`Pael.cs:172–178`、`TriBoomerang.cs:23–33`、`PunchDagger.cs:24–32`、`GnarledHammer.cs:28–40`、`EnchantmentModel.cs:280–300`、`CardSelectCmd.cs:490–553` | 先获得遗物再执行拾取；展示门槛、候选筛选、固定配额和作用于全部合格牌分开。 |
| 降级后重施附魔 | `CardModel.cs:2373–2403`、`EnchantmentModel.cs:352–370`、`TezcatarasEmber.cs:17–20`、`DampenPower.cs:29–38` | 镜中倒影降一级、压制清空等级，均在保留等级重算后重施附魔，不重选目标。见 [实例身份](../Sts2Proofs/CardPiles.lean) `rebuildUpgradeLevel_preserves_card_identity` 和 [余烬费用](../Sts2Proofs/RoomInvariants.lean) `refreshEmber_zero_cost_and_eternal`。 |
| 降级保留成长 | `Claw.cs:65–69`、`Maul.cs:67–71`、`TheBall.cs:82–86`、`TheScythe.cs:81–94`、`KinglyPunch.cs:68–71`、`Rampage.cs:55–59`、`Thrash.cs:81–85`、`SovereignBlade.cs:180–184`、`GeneticAlgorithm.cs:77–91` | 升级造成的加值与实际赚取的伤害或格挡分开结算，见 [CardPiles](../Sts2Proofs/CardPiles.lean) `downgrade_keeps_earned_damage`。`ShowOff.cs:91–100` 的瞄准成长独立保存在实例上。 |
| 奖励与商店候选 | `FresnelLens.cs:23–73`、`Kifuda.cs:24–36`、`EggRelicHelper.cs:10–20`、`Hook.cs:1414–1440,1511–1538,1861–1871`、`CardPileCmd.cs:483–513`、`BeautifulBracelet.cs:31–44`、`WingCharm.cs:24–44`、`ListExtensions.cs:45–59`、`Glitter.cs:18–35` | 核对入组前修饰、指定选牌与随机附魔。不要把报价视为实际获得。 |
| 奖励批次 | `SilkenTress.cs:42–82`、`Hook.cs:742–756`、`SilverCrucible.cs:94–147`、`TreasureRoom.cs:34–47`、`OneOffSynchronizer.cs:79–95`、`TreasureRoomRelicSynchronizer.cs:96–116`、`LavaLamp.cs:20–88`、`CreatureCmd.cs:421–457`、`CombatRoom.cs:222–227` | `IsCardReward` 标志、计数消耗与房间受伤记录；宝箱生成另查同步器。 |
| 生命与场次 | `BathRobes.cs:46`、`BigMushroom.cs:24,36`、`ChosenCheese.cs:16`、`FakeMango.cs:19`、`RoyalPoison.cs:18`、`BoneTea.cs:50`、`EmberTea.cs:57`、`SwordOfJade.cs:21`、`TormentousCollar.cs:24`、`FakeHappyFlower.cs:83`、`FakeVenerableTeaSet.cs:43,53`、`FakeLeesWaffle.cs:19–22` | 拾取时治疗、上限变化、战后收益和限场效果各自有触发时机。 |
| 开战与出牌 | `DaughterOfTheWind.cs:18`、`Relics/LostWisp.cs:19`、`MrStruggles.cs:15`、`ThrowingAxe.cs:27–65`、`IronClub.cs:83`、`Crossbow.cs:17`、`CardFactory.cs:120–130`、`VelvetChoker.cs:43–71`、`SneckoEye.cs:25–49`、`SignetRing.cs:15`、`HandDrill.cs:21`、`Thumbscrew.cs:11`、`ForgottenSoul.cs:18`、`ObsidianVice.cs:21` | 回合计数、首次额外打出、攻击池生成和出牌限制；已有战斗钩子不替代局外登记。 |
| 永久选牌 | `ListExtensions.cs:22–31,45–59`、`CardModel.cs:2520–2573`、`SandCastle.cs:22–30`、`FragrantMushroom.cs:29–39`、`WarHammer.cs:19–33`、`PreciseScissors.cs:20`、`EmptyCage.cs:20`、`PrecariousShears.cs:26–30`、`BiiigHug.cs:26–40`、`CreatureCmd.cs:285–336,421–457`、`StoneHumidifier.cs:18–24` | 按实例选择、可移除门槛及升级目标洗牌；先升级还是先扣血取决于拾取程序。 |
| 固定给牌与代价 | `NeowsTorment.cs:19–23`、`PaelsHorn.cs:17–26`、`JewelryBox.cs:19–23`、`Storybook.cs:17–21`、`TanxsWhistle.cs:17–21`、`LoomingFruit.cs:45`、`CursedPearl.cs:19–23`、`BloodSoakedRose.cs:31–43`、`PreservedFog.cs:20–27`、`SereTalon.cs:31–40`、`CreatureCmd.cs:1072–1099`、`Creature.cs:493–500` | 按顺序核对加牌、诅咒、生命上限和金币，不能合并成最终牌组差值。 |
| 药水与混合奖励 | `PotionFactory.cs:45–53,77–96`、`PotionCmd.cs:28–49`、`Player.cs:635–660`、`AlchemicalCoffer.cs:20–30`、`PhialHolster.cs:26–33`、`DelicateFrond.cs:12–22`、`Sozu.cs:17–30`、`LostCoffer.cs:16–24`、`DreamCatcher.cs:16–25`、`CardFactory.cs:245–265`、`CardRarityOdds.cs:136–151`、`RewardsSet.cs:126–146` | 批次先抽后入槽；栏位不足与禁止获得不同。奖励生成顺序不等于展示顺序。 |
| 遗物奖励与计数 | `SmallCapsule.cs:13–20`、`BlackStar.cs:13–26`、`LavaRock.cs:21–64`、`RelicModel.cs:587–608`、`WongosMysteryTicket.cs:72–110`、`RelicFactory.cs:29–32,53–57`、`SwordOfStone.cs:40–51`、`RelicCmd.cs:74–82`、`PaelsTears.cs:34–60`、`SealOfGold.cs:17–32`、`PollinousCore.cs:59–71,88–121`、`TheBoot.cs:26–48` | 熔岩石读档保留领奖标记而非禁用图标；遗物袋前取、原位替换；余能、金币、抽牌和伤害下限的回调阶段。 |
| 给牌与奖励 | `ArcaneScroll.cs:19–28`、`HeftyTablet.cs:22–45`、`CardPileCmd.cs:476–544`、`BingBong.cs:12–21`、`LeadPaperweight.cs:18–35`、`GlassEye.cs:15–32`、`CardFactory.cs:90–109,215–265`、`CardCreationOptions.cs:124–126,162–165`、`CardReward.cs:118–119,153–166`、`DingyRug.cs:14–29` | 直接入组、可跳过选择、分组去重、稀有度与升级抽样分开核对。 |
| 永久变形 | `NewLeaf.cs:20–28`、`Astrolabe.cs:19–29`、`CardSelectCmd.cs:419–440`、`CardModel.cs:843–860`、`LeafyPoultice.cs:18–36`、`CreatureCmd.cs:1072–1099`、`PandorasBox.cs:18–30`、`CurseCardPool`、`StatusCardPool` | 可变形目标、替换牌池、升级与扣上限顺序；另见 `transformDeckCardsWithRng`。 |
| 战斗收益与叠加 | `MightyWings.cs:19–35`、`DivineDestiny.cs:16–24`、`Storyteller.cs:22–46`、`RelicCmd.cs:35–46`、`Circlet.cs:5–10`、`DeprecatedRelic.cs:8–13`、`FakeMerchant.cs:161`、`WelcomeToWongos.cs:133`、`FakeMerchantsRug`、`WongoCustomerAppreciationBadge` | 持有者或宠物、回合阈值与战斗房；可叠加拾取的袋处理不同。 |
| 定向变形与附魔 | `ElectricShrymp.cs:19–28`、`Imbued.cs:11–26`、`NutritiousSoup.cs:21–36`、`TezcatarasEmber.cs:19–30`、`Claws.cs:22–64`、`ArchaicTooth.cs:26–54,148–176` | Imbued 优先置底；替换实例时检查任务牌、附魔兼容与费用。 |
| 营火 | `PaelsGrowth.cs:20–27`、`PumpkinCandle.cs:52–91`、`Clone`、`MeatCleaver`、`CloneRestSiteOption`、`CookRestSiteOption`、`KindleRestSiteOption` | 复制、烹饪、点火的可选条件与持续场次；见 `restClone` / `restCook`。 |
| 路径与战斗标记 | `FishingRod.cs:42–60`、`MawBank.cs:43–69`、`WingedBoots.cs:47–93`、`TouchOfOrobas.cs:29–55,158–165`、`GoldenCompass.cs:30–56`、`GoldenPathActMap.cs:8–68`、`FurCoat.cs:39–178`、`ActMap.cs:82–95`、`CreatureCmd.cs:54–75` | 普通战胜场、主房进场、自由飞行与黄金路径；Fur Coat 区分当幕地图图标、按保存坐标判定的开场与增援。[局外投影](../Sts2Sim/RunProjection.lean)与[录制协议](../tools/Sts2Replay/protocol.py)只看本次检查点坐标，不沿用上一战的命中位。 |
| 固定拾取与新怪物 | `CallingBell.cs:27–64`、`ScrollBoxes.cs:32–105`、`CardCreationOptions.cs:124–126,162–165`、`DingyRug.cs:13–29`、`PhilosophersStone.cs:32–61`、`BrilliantScarf.cs:50–144`、`MusicBox.cs:51–102`、`JeweledMask.cs:17–37`、`TeaOfDiscourtesy.cs:56–64` | 加诅咒、遗物取袋、生成奖励的先后；新怪物监听与跨战计数要独立核对。 |
| 跨角色与多人池 | `Orobas.cs:213–235`、`SeaGlass.cs:66–85`、`CardSelectCmd.cs:137–184`、`PrismaticGem.cs:19–48`、`UnlockState.cs:63–89,121`、`Kaleidoscope.cs:22–49`、`ListExtensions.cs:22–60`、`CardFactory.cs:90–109,215–265`、`CardReward.cs:137–166`、`MassiveScroll.cs:18–46` | 其他角色的解锁、稀有度与升级抽样；多人拾取看接收者的个人流。 |
| 展示与献祭 | `Darv.cs:157–165`、`RelicFactory.cs:29–32,76–90`、`DustyTome`、`PaelsWing` | 展示可能推进 Rewards；领取另行升级。献祭与互斥奖励同步关闭。 |
| 移除与选择 | `DistinguishedCape.cs:30–54`、`NeowsSacrifice.cs:29–34`、`PotionCmd.cs:29–55`、`Guilty.cs:40–56`、`CardModel.cs:1835–1838`、`PaelsFlesh.cs:37–48`、`ToastyMittens.cs:31–42`、`ChoicesParadox.cs:27–49`、`Hook.cs:945–972`、`CombatManager.cs:908–954` | Guilty 的永久牌到期、能量的回合门槛、强制耗尽及 Retain 提案。 |
| 重抽与蜡制奖励 | `Driftwood.cs:14–25`、`CardReward.cs:115–119,153–170,328–338`、`PrayerWheel.cs:24`、`WhiteStar.cs:24`、`CombatRoom.cs:260–270`、`LastingCandy.cs:100–158`、`LargeCapsule.cs:23–54`、`RelicFactory.cs:29–32,53–57`、`RelicCmd.cs:35–56,85–93`、`CardFactory.cs:105–109`、`NeowsBones.cs:32–58`、`Neow.cs:51–110`、`ToyBox.cs:87–116`、`Player.cs:509–530`、`TheHunt` | 按原数量和来源重抽；嵌套拾取完成再回父奖励；首个有效蜡制品与熔毁状态分开。 |
| 未知点与寄存牌 | `DowsingRod.cs:19–22`、`Dowsing.cs:50–83`、`PlayerCmd.cs:291–294`、`CardCmd.cs:373–385,394–459`、`PaelsTooth.cs:81–114`、`CardSelectCmd.cs:573–611`、`SerializableCard.cs:73–88`、`SerializableEnchantment.cs:40–55` | 任务只计算相应顶层房间；战后返还看原实例、升级、序列化相等与玩家流。 |
| 自动购买 | `LordsParasol.cs:26–146`、`MerchantInventory.cs:127–158`、`MerchantEntry.cs:89–119`、`MerchantPotionEntry.cs:72–89`、`MerchantCardRemovalEntry.cs:46–82`、`MawBank.cs:52–69` | 按原货架顺序处理，选牌和嵌套奖励可暂停。移除、药水失败与零花费分别检查。 |
| 自动行动 | `HistoryCourse.cs:13–28`、`PaelsEye.cs:17–158`、`WhisperingEarring.cs:20–108`、`CardModel.cs:2463–2475`、`VakuuCardSelector` | 复制牌、早期耗尽与额外回合、首回合自动选择的顺序和资源来源各异。 |
| 宠物 | `Byrdpip`、`Byrdine`、`EvolveRestSiteOption`、`GodByrdPower`、`Relics/Wuppy.cs:19–165`、`WuppysLoyaltyPower.cs:10–66`、`RestoreRestSiteOption`、`Relics/PaelsLegion.cs:20–229` | 进化与恢复是局外动作；Wuppy 代伤、Pael’s Legion 按出牌绑定的格挡看战斗钩子。 |

## 任务与事件

[Hook/RunBehavior](../Sts2Model/Hook/RunBehavior.lean)、[Run/Expedition/EventEffects](../Sts2Model/Run/Expedition/EventEffects.lean)、[Run/Expedition/Events](../Sts2Model/Run/Expedition/Events.lean)、[Content/Enchantments](../Sts2Model/Content/Enchantments.lean)、[Content/Monsters/Generic](../Sts2Model/Content/Monsters/Generic.lean)。按类名找 `Models.Events` 下的文件，按页面检查资格、选择、效果、子房间及奖励。下表按 Lean 文件分组，不是各幕抽签概率表。

| 检索点 | C# 行号 | 先核对 |
|---|---|---|
| [Events/Quests](../Sts2Model/Content/Events/Quests.lean) | `ByrdonisEgg.cs:9–33`、`HatchRestSiteOption.cs:16–49`、`Player.cs:243–250`、`ByrdonisNest.cs:15–51`、`Byrdpip` | Byrdonis Egg 的营火孵化与事件宠物门槛。 |
| Lantern Key | `LanternKey.cs:8–38`、`TheLanternKey`、`WarHistorianRepy`、`MysteriousKnight`、`FlailKnight` | 任务强制事件受幕限制；核对交还、保留与开战路径。 |
| Spoils Map | `SpoilsMap.cs:13–157`、`OneOffSynchronizer.cs:79–123`、`TheLegendsWereTrue.cs:19–63` | 取得时机、入幕后的宝箱坐标与开箱同步。 |
| [Events/Overgrowth](../Sts2Model/Content/Events/Overgrowth.lean) | `EventModel.cs:241,250`、`Rng.cs:189–197`、`RelicGrabBag.cs:16–22,47–58`、`HealRestSiteOption.cs:103–110`、`CardCmd.cs:348–373`、`CardSelectCmd.cs:365–615`、`RelicFactory.cs:19–22`、`Sown`、`Slither`、`DenseVegetationEventEncounter` | 按事件流检查分支、入场、附魔和治疗。事件类：AromaOfChaos、DenseVegetation、JungleMazeAdventure、LuminousChoir、MorphicGrove、SapphireSeed、SunkenStatue、TabletOfTruth、UnrestSite、Wellspring、WhisperingHollow、WoodCarvings。 |
| [Events/Underdocks](../Sts2Model/Content/Events/Underdocks.lean) | `RewardsSet.cs:95–100`、`Spiral`、`Steady`、`PunchOffEventEncounter` | 多轮页面变量、战斗初始生命与附加奖励。事件类：AbyssalBaths、DoorsOfLightAndDark、DrowningBeacon、EndlessConveyor、PunchOff、SpiralingWhirlpool、SunkenTreasury、TrashHeap、WaterfallOfObviousSecrets、WaterloggedScriptorium、WuppyInTrouble。 |
| [Events/Hive](../Sts2Model/Content/Events/Hive.lean) | `PerfectFit`、`SoulsPower`、`Vigorous`、`Corrupted` | 入组和变形时的附魔兼容、降级与抽牌顺序。事件类：Amalgamator、Bugslayer、ColorfulPhilosophers、ColossalFlower、FieldOfManSizedHoles、InfestedAutomaton、LostWisp、SpiritGrafter、ZenWeaver。 |
| [Events/Glory](../Sts2Model/Content/Events/Glory.lean) | `Nonupeipe.cs:32–49`、`BattleFriendV1`、`BattleFriendV2`、`BattleFriendV3`、`BattlewornDummyTimeLimitPower` | 检查假人倒计时与子战斗奖励。事件类：BattlewornDummy、GraveOfTheForgotten、HungryForMushrooms、Reflections、RoundTeaParty、ShrineOfTheWarlord、ThermaeNonupeipe、TinkerTime、Trial。 |
| [Events/SharedA](../Sts2Model/Content/Events/SharedA.lean) | `PotionCourier.cs:36–45` | 一次展示多瓶药水不等于连续开多个奖励页。事件类：BrainLeech、DollRoom、MuseumOfTorture、PotionCourier、RoomFullOfCheese、SelfHelpBook、Symbiote、TeaMaster、ThisOrThat。 |
| [Events/SharedB](../Sts2Model/Content/Events/SharedB.lean) | `FakeMerchantMonster`、`FakeMerchantEventEncounter` | 检查工具点击、交易、事件战斗与返回。事件类：CrystalSphere、FakeMerchant、RanwidTheElder、RelicTrader、SlipperyBridge、StoneOfAllTime、TheFutureOfPotions、WelcomeToWongos。 |

## 回归入口

[测试入口](../Sts2Tests/Main.lean)中的用例可用来定位具体输入，不表示已遍历同类组合。一个例子：定位商店撤销问题，先对照 `MerchantInventory` 的商品编号，再查 `RoomDecision` 的报价和选牌，最后看以下用例的后继状态。

| 领域 | 直接打开相关用例 |
|---|---|
| 开局与地图 | [种子](../Sts2Tests/SeededRunTests.lean)、[原始路径](../Sts2Tests/RawMapTests.lean)、[定型](../Sts2Tests/MapFinalizationTests.lean)、[导航](../Sts2Tests/SeededNavigationTests.lean) |
| 队伍 | [房间](../Sts2Tests/PartyRoomTests.lean)、[战斗](../Sts2Tests/PartyCombatTests.lean)、[结算](../Sts2Tests/PartySettlementTests.lean)、[选择编号与取消](../Sts2Tests/RunDecisionTests.lean) |
| 怪物与遭遇 | [下水道开场](../Sts2Tests/UnderdocksWave3A1Tests.lean)、[下水道精英与首领](../Sts2Tests/UnderdocksWave3A2Tests.lean)、[下水道队列](../Sts2Tests/UnderdocksWave3A3Tests.lean)、[蜂巢能力](../Sts2Tests/HiveWave3B2Tests.lean)、[蜂巢遭遇](../Sts2Tests/HiveWave3B3Tests.lean)、[荣耀机器人](../Sts2Tests/GloryWave3C1Tests.lean)、[荣耀精英与首领](../Sts2Tests/GloryWave3C2Tests.lean)、[复活](../Sts2Tests/GloryWave3C2RevivalTests.lean)、[荣耀队列](../Sts2Tests/GloryWave3C3Tests.lean) |
| 古神与拾取 | [给定选项](../Sts2Tests/AncientWave4ATests.lean)、[原生抽签](../Sts2Tests/AncientWave7Tests.lean)、[拾取](../Sts2Tests/EventRelicWave4B1Tests.lean)、[永久选牌](../Sts2Tests/EventRelicWave4B2Tests.lean)、[给牌](../Sts2Tests/EventRelicWave4B3Tests.lean)、[混合奖励](../Sts2Tests/EventRelicWave4B4Tests.lean)、[选牌与变形](../Sts2Tests/EventRelicWave4B5Tests.lean)、[营火](../Sts2Tests/EventRelicWave4B6Tests.lean)、[跨角色](../Sts2Tests/EventRelicWave4B7Tests.lean)、[重抽](../Sts2Tests/EventRelicWave4B8Tests.lean)、[路线](../Sts2Tests/EventRelicWave4B9Tests.lean)、[商店](../Sts2Tests/EventRelicWave4B10Tests.lean)、[自动阶段](../Sts2Tests/EventRelicWave4B11Tests.lean) |
| 拾取后的行为 | [计数](../Sts2Tests/EventRelicWave4B4CombatTests.lean)、[入场](../Sts2Tests/EventRelicWave4B6CombatTests.lean)、[强制耗尽](../Sts2Tests/EventRelicWave4B7CombatTests.lean)、[任务](../Sts2Tests/EventRelicWave4B8QuestTests.lean)、[返牌](../Sts2Tests/EventRelicWave4B8ToothTests.lean) |
| 事件 | [任务](../Sts2Tests/EventQuestWave5ATests.lean)、[Overgrowth](../Sts2Tests/EventOvergrowthWave5BTests.lean)、[Underdocks](../Sts2Tests/EventUnderdocksWave5CTests.lean)、[Hive](../Sts2Tests/EventHiveWave5DTests.lean)、[Glory](../Sts2Tests/EventGloryWave5ETests.lean)、[共享 A](../Sts2Tests/EventSharedWave5FTests.lean)、[共享 B](../Sts2Tests/EventSharedWave5GTests.lean) |
| 能力与药水 | [基础反应](../Sts2Tests/PowerWave6ATests.lean)、[战斗与战后](../Sts2Tests/PowerWave6BTests.lean)、[牌流](../Sts2Tests/PowerWave6CTests.lean)、[生成与选择](../Sts2Tests/PowerWave6DTests.lean)、[药水](../Sts2Tests/PotionTests.lean) |
