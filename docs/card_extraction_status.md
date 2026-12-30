# 卡牌程序与内容目录

基准：STS2 `v0.115.0`（`5b7e59a8`）。下表统计的是 **Lean 中的定义或注册项**。源码清单回答“有哪些类”，目录定理回答“登记了哪些 ID”，运行时查找回答“这个实例有无程序”。三者都不能证明任意局面与 C# 等价。具体调用链与反例边界见[溯源表](traceability.md)，差分与录制证据见[验证说明](verification_roadmap.md)。

核查具体条目时，在[逐项证据表](fidelity_v01150.tsv)按 `family` 和 `entry` 定位。`presence` 只说明见过；`matched` 中的 `base` 和 `upgraded` 才是匹配区间内的出牌。没有重写 `OnPlay` 的牌要看 `signals`、`mechanisms` 和单独的 `isolated` 探针，不能把它们计作未打出的升级牌。各列限制见[还原度报告](fidelity_v01150.md)。

## 如何核对一张牌

1. 在[源码清单](model_behavior_inventory.json)按 `kind = Card` 和 `id` 找到 `source`、`directBase` 与 `overrides`。先看构造、`OnUpgrade`、`OnPlay`，再追 `CardModel.OnPlayWrapper`、命令及监听。未覆盖方法可能从基类继承。
2. 在对应牌池的 [CardDef](../Sts2Model/Content/Types.lean) 核对费用、目标、标签、升级上限与程序。[cardPools](../Sts2Model/Content/Cards/Verify.lean) 的池顺序为 [Ironclad](../Sts2Model/Content/Cards/Ironclad.lean)、[Silent](../Sts2Model/Content/Cards/Silent.lean)、[Defect](../Sts2Model/Content/Cards/Defect.lean)、[Necrobinder](../Sts2Model/Content/Cards/Necrobinder.lean)、[Regent](../Sts2Model/Content/Cards/Regent.lean)、[Fool](../Sts2Model/Content/Cards/Fool.lean)、[Colorless](../Sts2Model/Content/Cards/Colorless.lean)、[Tokens](../Sts2Model/Content/Cards/Tokens.lean)、[Special](../Sts2Model/Content/Cards/Special.lean)。实例钩子另见 [Cards/Hooks](../Sts2Model/Content/Cards/Hooks.lean)。
3. [注册表](../Sts2Model/Content/Registry.lean)中的 `instantiateCard` 按牌名、所有者与实例号造牌；`lookupCardUpgrade` 返回上限与升级指令。`vanillaCardEffect` 校验类别、ID 和能量 X 标志，再按 `upgradeLevel > 0` 选择程序。未知 ID 返回 `none`，不是空效果。`inheritsEmptyOnPlay` 表示显式继承空牌面，不会绕过可打出性、支付、关键词或归堆。

在仓库根目录运行 `lake exe sts2sim --audit-card-programs`。[审计器](../Sts2Sim/Main.lean)对每个定义构造一个非规范实例，分别用等级 0 和 1 查 `vanillaCardEffect`；缺失项按 `base`、`upgraded` 或 `both` 报告。它**不执行升级或出牌**，也不判断每张牌能否升到 1 级。[`allCardDefs_allModeled`](../Sts2Model/Content/Cards/Verify.lean#L324) 的结论仅为 `∀ d ∈ allCardDefs, d.onPlay.isSome = true`。

## 目录与断言

| 口径 | 数量 | 应查的定义或定理 |
|---|---:|---|
| 卡牌 `CardDef` | 718 | [Cards/Verify](../Sts2Model/Content/Cards/Verify.lean)：`allCardDefs_length`、`allCardDefs_nodup`、`allCardDefs_modeled_length`；分池见`ironcladCards_length` 等定理。 |
| 遗物 | 316 | [目录](../Sts2Model/Catalog/Verify.lean)：`allRelics_count`、`allRelics_nodup`。[局外注册](../Sts2Model/Content/Relics/Run.lean)：`allCatalogRelics_perm`、`allCatalogRelics_modeled`。战斗监听另查 `relicEntries`，不能把两表相加。 |
| 能力 | 303 | [目录](../Sts2Model/Catalog/Verify.lean)：`allPowers_count`、`allPowers_nodup`。[注册表](../Sts2Model/Content/Registry.lean)：`powerEntries_length`（281）与 [临时属性映射](../Sts2Model/Content/Powers/Temporary.lean)（22），合并后 `allCatalogPowers_perm`、`allCatalogPowers_modeled`。 |
| 药水 `PotionDef` | 68 | [Potions/Verify](../Sts2Model/Content/Potions/Verify.lean)：`allPotionDefs_length`、`allPotionDefs_nodup`。自动触发的 Fairy in a Bottle 另有[死亡保护钩子](../Sts2Model/Content/Potions/Hooks.lean)，不另算一种药水。 |
| 怪物 `MonsterDef` | 114 | [Monsters/Verify](../Sts2Model/Content/Monsters/Verify.lean)：`allMonsterDefs_length`、`allMonsterDefs_nodup`、`allMonsterDefs_wellFormed`。其中 112 个 ID 与 122 个原版类同名，含普通遭遇池的全部 102 个 ID；另两个是合成示例 `COOP_GUARDIAN`、`CULTIST`。宠物等无独立蓝图的实体及招式证据见[报告](fidelity_v01150.md)。 |
| 普通与共享事件 | 62 | [注册表](../Sts2Model/Content/Registry.lean)：`vanillaEventEntries_length`、`vanillaEventEntries_nodup`。跨池事件按 ID 去重；古神单列。 |
| 幕遭遇 | 80 | [Overgrowth](../Sts2Model/Content/Encounters/Overgrowth.lean) 22、[Underdocks](../Sts2Model/Content/Encounters/Underdocks.lean) 20、[Hive](../Sts2Model/Content/Encounters/Hive.lean) 20、[Glory](../Sts2Model/Content/Encounters/Glory.lean) 18。两种首幕是备选，不能把表长当作一次旅程的房间数。 |
| 古神 | 8 | [`ancientSpecsForAct_exact`](../Sts2Model/Content/Encounters/Ancients.lean#L243) 列出三幕候选；Darv 跨幕去重。`ancientPickups_registered` 核对拾取登记。 |
| 角色池 | 6 | [Characters/Verify](../Sts2Model/Content/Characters/Verify.lean)：`allCharacterPoolData_length`、`allCharacterPoolData_nodup`、`allCharacterRelicPools_valid`、`allCharacterClassPotions_valid`；战斗生成另看 [CombatPools](../Sts2Model/Content/CombatPools.lean) 的解锁、模式与生成过滤。 |
| 钩子名录 | 155 | [`hookCatalog_total`](../Sts2Model/Hook/Registry.lean#L111) 统计 `allHookEntries` 的长度，不是 155 个已证明等价的派发路径。 |

## 版本复核

[Sts2VersionAudit](../tools/Sts2VersionAudit/Program.cs) 的 `--inventory` 从本地 `reference/sts2/` 生成源码清单，`--diff old.json new.json` 比较两份清单。清单的模型类别只有 Card、Relic、Power、Potion、Monster；不要由它推断遭遇、事件或命令的行为覆盖。版本变化后须重新核对方法体与调用链，不能只比目录数量。当前待核实问题见[交接清单](handoff.md)。
