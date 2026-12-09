# 猎手单人训练环境

本仓库交付下述核心模型，不交付训练器。下文的 JSONL 程序是已有的下游参考示例，不是完整游戏环境或稳定训练协议。

`lake exe sts2sim --silent-rl <course.json>` 启动一个进程内 JSONL 环境。每行一条请求、一条响应：

```jsonl
{"op":"reset","seed":"43"}
{"op":"step","revision":0,"action":0}
```

种子是原版内部的十进制 `UInt64`，不是游戏界面的种子字符串。`reset` 创建新猎手和全新的随机流，不读取任何牌组、战斗或存档快照。`actions[i]` 是当前动作描述；`legalMask[i]` 表示能否提交这个索引，`blocked[i]` 解释被屏蔽的动作。每次成功转移更换 `revision`。失败响应只有 `ok: false` 和错误说明，没有后继状态；同一版本仍可继续提交合法动作。只有角色在战斗中实际死亡，才返回 `outcome: "defeat"`。

观测包含当前幕地图、永久牌、已公开的牌堆、当前敌方意图、生命、金币和当前房间已揭示的选项。抽牌堆仅给张数；不输出随机状态、未来遭遇或尚未生成的奖励。战斗牌 `id` 与它引用的 `permanentId` 不同。

## 当前范围

- **A0、单人猎手**：`Silent.cs:34–60` 的 70 生命、99 金币、12 张起始牌、蛇之戒。已解析的涅奥选项中可选金珍珠（获得时 +150 金币）；其余选项标记未建模。开战仍通过 Expedition 和原版战斗解释器。
- **原有 JSONL 示例的卡牌**：猎手打击、防御、`Neutralize`、`Survivor`、`Backflip`、`Dagger Throw`、`Deadly Poison`、`Dagger Spray`、`Slice`，含升级。该示例的遗物只支持蛇之戒、金珍珠；没有药水、附魔、其余开局选项或状态恢复。下方的核心回放范围不受此示例清单限制。
- **遭遇**：`SEAPUNK_WEAK`、`SEAPUNK_NORMAL`、`CULTISTS_NORMAL`、`DEVOTED_SCULPTOR_WEAK`。敌人生命按原版 Niche 流抽取，共用独立 Shuffle 和 Monster AI；出战结束回写生命、永久牌、遗物与已消耗的战斗随机流。
- **房间**：地图合法边、普通战斗、领取/跳过金币和卡牌奖励、已解析标价的商店卡牌购买和永久删牌、营火休息/升级/跳过。普通单次营火和每店一次删牌；删牌价格按跨店次数增长。未建模房间不提供合法进入动作。
- **原版开局与商店**：`resetNative` 可从已揭示 Epoch 初始化猎手的奖励候选及两套遗物袋，`stockSilentMerchant` 在商店开架时生成报价。遗物袋先共享后个人，共消耗 10 次 UpFront；跨店持续推进 Shops，不改变战斗奖励赔率。可买有精确构造与程序的卡、已支持药水和 White Beast Statue；缺失商品行为不删报价。`lake exe sts2sim --replay-silent-native-shops` 核验从原版起始牌组到两间商店的结算。
- **从起始牌组进入 Overgrowth 首领房**：核心 `Expedition.startFuzzyWurmCrawlerWeak` 支持弱遭遇。CLI 固定短地图从原版新开局开始，经金珍珠、Fuzzy Wurm Crawler、奖励领取或跳过、商店购牌或删牌，分别进入 Vantom；跳过奖励的分支继续验收到败局。跨战保留同一牌组、生命、金币和命名流。短地图、商品和奖励是已解析输入，不是自动生成的原版地图。
- **连续首幕普通战斗**：`Expedition.startNibbits` 支持单只及前后双只的已解析 Overgrowth 遭遇，`Expedition.startShrinkerBeetleWeak` 支持单只甲虫。CLI 从起始牌组击败 Fuzzy Wurm Crawler，领牌和 Fire Potion 打赢 Nibbits Weak，再领 Beetle Juice 打赢 Shrinker Beetle Weak。永久牌实例、金钱、生命、药水及命名随机流跨战保留。
- **核心药水奖励**：Beetle Juice、Block、Dexterity、Energy、Explosive Ampoule、Fire、Poison、Strength、Vulnerable 可领取或跳过。满槽可在战斗外丢弃指定槽再领取，其他槽不移动。Sozu、Belt Buckle 和战斗外用药不在范围内。
- **原版普通奖励抽取**：单人 A0 普通战和前两幕首领按共用 Rewards 流抽取金币、药水和三张牌，跨战保留概率状态。猎手候选池可从已揭示的六个 `SilentRewardUnlocks` 标志构建，保留原版顺序与所有合法候选。White Beast Statue 强制掉落但不重抽、不改补偿。卡牌在报价阶段记录原 ID 和升级，缺精确实例或行为的奖励可跳过、不可领取；精英遗物和奖励替换尚未覆盖。
- **原版掉落到下一战**：种子 `43`、六个 Epoch 全开时，首战可领取 Acrobatics、Flechettes 或 Slice，并带走 Explosive Ampoule。三条分支不手填卡牌，使用营火升级永久实例，然后在双 Nibbit 战斗中验证抽牌后暂停与弃牌、按手牌技能数攻击、零费攻击，以及药水命中双方并耗槽。
- **一幕首领**：`Expedition.startVantomBoss` 支持 A0 Vantom（173 HP、开局 8 层 Slippery、原版四步循环及 Wound）。可以提交已填充奖励或启用普通首领奖励抽取。首领获胜后可换幕，但不宣告整局胜利。JSONL 示例未加入首领场景。
- **二幕核心模型**：已解析 Pael 在二幕开图后入场才回血，普通为缺失量的 100%，Weary Traveler 为 80%（结果向下取整）。按原版三池验证选项；Claw 全量附魔符合条件的永久 Defend，Blood 每个本人回合多抽一张。未建模的选项拒绝领取，不能跳过选择继续走图。
- **二幕普通战斗**：`Expedition.startTunnelerWeak` 支持单只 Tunneler（非 Dread），覆盖进阶 8/9 的生命、格挡及伤害阈值；未破盾连续攻击，破盾后眩晕一轮再回 Bite。固定 CLI 路径从 Vantom 获胜经 Pael 到下一战，独立分支打到二幕普通房奖励或败局。
- **二幕首领**：`Expedition.startInsatiableBoss` 支持非 Dread 的 The Insatiable；固定牌组验收到期败局、胜利领取和换三幕。
- **三幕古神**：`Expedition.step (.enterNonupeipe offers)` 校验已解析的单池三选项，再用共同治疗和领取规则。支持 Diamond Diadem、Blessed Antler、Beautiful Bracelet、Glitter；其余候选可显示，但选中时明确拒绝。
- **三幕首领与终局**：`Expedition.startAeonglassBoss` 支持标准非 Dread 的 Aeonglass、Withering Presence 和 Wither。CLI 连续夹具从已解析的二幕首领房开始，赢过 Insatiable 后走 Nonupeipe → Aeonglass → 空奖励页 → Architect。末幕没有默认金币、药水或卡牌掉落，金币、永久牌和随机流在 Proceed 时不重置。通用入口仍可处理调用方明确传入的特殊奖励；特殊奖励自动生成不在此范围内。
- **从开局到整局胜利**：`lake exe sts2sim --replay-silent-victory` 使用种子 `43`、原版起始牌组及固定动作。顺序为 Fuzzy Wurm Crawler → Nibbit → Shrinker Beetle → Vantom → Tunneler → The Insatiable → Aeonglass → Architect。经共用执行器打出 Accelerant、Bouncing Flask、Bubble Bubble、Adrenaline、Afterimage 等牌；永久牌只能通过奖励、商店和营火变化。验证药水领取、跳过及跨战消耗，营火休息与升级，换幕持久化、命名随机流和战斗牌实例。这是单条无 UI 模型回放，不是训练接口。

课程配置是固定世界输入，不是存档，也不声称由同一原版种子生成。顶层是 `acts`，各幕包含 `start`、`boss` 坐标及 `nodes`；点的公共字段是 `at:[列,行]`、`type`、`to:[[列,行],…]`。`neow` 带 `relics`；`monster` 带 `encounter` 和 `rewards`（`gold` 的 `amount` 或三张 `cards`）；`shop` 带 `stock`（`card` ID 与 `price`）；`rest` 无额外字段。配置在进程启动时由环境提供，不随观测发给策略。可运行的分支夹具见 [`scripts/check_silent_rl.py`](../scripts/check_silent_rl.py)。

**不能当原版全局胜率环境。** 已验收一条从原版起始牌组到胜利的固定路径，以及起始牌组进入一幕首领败局的分支。地图、古神候选与已揭示 Epoch 仍由场景提供。七战夹具使用已填充奖励与商店，完整猎手奖励池及跨店生成另经 CLI 验收。不能把拒绝输入当作败局，也不能将这些路径当成任意原版种子的回放。

## 原版依据

行号对应本仓库固定的 `reference/sts2/` 解包版本。

| 规则 | C# 入口 |
|---|---|
| 开局、涅奥、蛇之戒 | `Silent.cs:34–60`、`Neow.cs:219–293`、`GoldenPearl.cs:15–20`、`RingOfTheSnake.cs:12–24` |
| 命名随机流、跨战洗牌、敌人生命 | `RunRngSet.cs:139–143`、`PlayerRngSet.cs:38–52`、`CombatManager.cs:480–490`、`Creature.cs:371–383` |
| 领奖和离开 | `GoldReward.cs:75–79`、`NRewardsScreen.cs:567–609` |
| 药水领取、满槽、弃置和消耗 | `PotionReward.cs:76–101`、`PotionCmd.cs:28–60`、`Player.cs:635–713`、`PotionModel.cs:301–307` |
| 商店上架、购买和删牌 | `MerchantEntry.cs:89–119`、`MerchantCardEntry.cs:114–148`、`MerchantCardRemovalEntry.cs:24–82` |
| 营火、换幕和最终事件 | `HealRestSiteOption.cs:87–109`、`SmithRestSiteOption.cs:28–52`、`RunManager.cs:1394–1424` |
| Overgrowth 弱遭遇及行动 | `Overgrowth.cs:71–95`、`FuzzyWurmCrawlerWeak.cs:12–20`、`FuzzyWurmCrawler.cs:29–33,48–89` |
| Nibbits 的阵位和行动 | `NibbitsWeak.cs:18–22`、`NibbitsNormal.cs:13–29`、`Nibbit.cs:28–38,70–118`、`CombatState.cs:512–517` |
| Shrinker Beetle、Beetle Juice 和 Shrink | `ShrinkerBeetleWeak.cs:10–20`、`ShrinkerBeetle.cs:21–67`、`BeetleJuice.cs:19–35`、`ShrinkPower.cs:25–41,80–107` |
| Vantom 的生成、开场与行动 | `VantomBoss.cs:35–38`、`Vantom.cs:60–81,101–105,124–205`、`CombatManager.cs:617–625`、`SlipperyPower.cs:19–38`、`CardPileCmd.cs:1229–1254` |
| 末幕奖励与双首领出口 | `RewardsSet.cs:85–100,154–165`、`NRewardsScreen.cs:575–589`、`RunManager.cs:1394–1427` |
