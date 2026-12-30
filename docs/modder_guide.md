# 用 Lean 验证 Mod 规则

先在一场可重复的战斗里回答两个问题：自定义牌实际扣了多少资源？把队友的易伤提前，能否击杀？然后用[队伍重放](#队伍重放)从种子走到一次真实的选牌决策。前两个示例只运行 Lean 模型，不加载游戏、安装 Mod 或验证 Harmony 补丁。另有[局外遗物对照](#局外遗物对照)，需要本机原版。

在仓库根目录执行。第一行只构建两个[下游示例](../contrib/README.md)的依赖；改过示例后重跑相应的 `lake env lean` 即可。

```sh
lake build Sts2Proofs.HookSafety Sts2Proofs.CardPiles Sts2Model.Replay.Timeline
lake env lean contrib/examples/ModTemplates.lean
lake env lean contrib/examples/ReplayAnalyzerExample.lean
```

第一个文件通过时无输出；第二个打印命中记录、分支结果和出牌顺序。`theorem` 由内核检查；`#guard` 和 `#eval` 只执行给定场景。它们都不是原版实测数据，不能据此更新黄金文件。证据分类见[验证路线图](verification_roadmap.md)。

## 让一张自定义攻击牌结算

打开 [ModTemplates.lean](../contrib/examples/ModTemplates.lean)，从 `scenario` 看初态：玩家 ID 为 1，生物 ID 为 100，手里的牌实例为 99，目标为 200。**监听者比较生物 ID，支付查玩家，出牌查实例**，不要用手牌下标或模型名替代。

1. **先测边界。** `modBloodthirstBehavior` 只给持有者自己的动力攻击乘 1.5。对最大生命 80 的持有者，`preview` 在 40 HP 时把 10 变成 15，41 HP 时仍为 10；无动力伤害仍为 10。`modAegisWardBehavior` 在 Osty 分摊后限制持有者的单次损血。`wardCheck` 同时检查伤害回执为 5、生命从 80 降到 75。这个上限不约束后续监听者或整次多段攻击。
2. **把牌面接到执行器。** `modStarStrike` 是一个 [CardDef](../Sts2Model/Content/Types.lean)。`EffectM.attackWithSourceDamage` 读取本次实例的基础伤害，走攻击命令。`modEffectEnv` 从 [vanillaEffectEnv](../Sts2Model/Content/Registry.lean) 派生，只替换自己的行为、构造、升级和出牌查询，其他 ID 交还原版。构造出实例不等于注册了 `OnPlay`，也不会自动进入奖励池。
   卡牌定义的 `toCardUpgradeSpec` 同时供战斗内外查询。只对原版 `AfterDowngraded` 会恢复的成长标记 `growthOnDowngrade := .damage` 或 `.block`。例如爪击从 3 升到 4，再通过出牌成长到 16，压制后变为 15；普通打击的临时加伤则随降级清除。
3. **看结算后的状态。** `strikeCheck` 调用 [execPlayCardHeadless](../Sts2Model/Combat/CardExec.lean)。40 HP 时打出星击消耗 1 能量、2 星，实例进入弃牌堆；目标从 50 降到 29（14 × 1.5），升级后降到 23（18 × 1.5）。试把示例副本里的升级增量从 4 改成 6：升级分支应先报错；按新设计算出目标剩 20，再修改该示例的预期。
   检查某一击时，`attributions` 中的 `modifiedDamage` 是 `BeforeDamageReceived` 之前已经算好的数值，也是 `modifyPreBlockDamageTarget` 收到的数值。它不是生命差：格挡、转移和随后治疗都能改变最终结果。一次命中可有多个按接收者排列的回执；真正的零伤害仍有归因，出手前已死亡的攻击者则没有。见[逐击示例](../Sts2Tests/TimelineTests.lean#L1357)。
   例如直接打 Osty 5 点，主人有 3 格挡和反射：Osty 扣 2 HP，主人也收到 3 点格挡的回执，攻击者被反射 3 点。两张回执的 `blockedDamage` 都是 3，按命中统计应读归因里的 3，不能相加成 6。
4. **分清拒绝、错误和暂停。** `rejectionCheck` 对比星数不足（`accepted = false`，无错误）与拿原版环境执行未知牌（`error` 有值）；这两种预检失败都不扣费。`cardEffect` 返回 `none` 是缺失程序，已确认的空行为才用 `emptyPlaySpec`。有 `pending` 时保留状态与续体，按选择协议恢复，不要再付费出牌。

`AfterEnergySpent` 即使花费为零也会触发。这时牌仍在手中，能量 X 已写入，星数还没扣。若一张星 X 牌按 5 星报价，这个回调再给 2 星，接下来仍然花 5 星，剩 2 星。`AfterStarsSpent` 只在花星时触发。自动牌的 `EnergyValue` 也不是牌面效果的 X：耳环代付 4 点后若 Orbit 返 2，Skewer 打 4 次，Ivory Tile 看到 2 而不返能。

`modStarStrike_pile_and_resource_safe` 复用 [CardPiles](../Sts2Proofs/CardPiles.lean)：预检通过时所需资源不超余额；在实例 ID 原本唯一且移动成功的前提下，纯 `moveCard` 保持总数与唯一性。它不证明出牌过程中没有抽牌、生成或耗尽。战斗中移动已有实例用 `moveCombatCard`，生成新牌用 `EffectM.addGeneratedCard`，免得绕开入堆处理。

### 免费打出不一定是零费牌

钩子若按实际扣除的能量触发，查 `play.energySpent`；若原版查 `Resources.EnergyValue`，用 `play.resourceEnergyValue`。例如蒸馏混沌自动打出的打击不扣能量，但费用值为 1。此时再打出 `FERAL`，本回合第一张零费攻击仍能回手。若自动打出的是 `SLICE`，回手名额已经用掉。

首次施加要回查本人的当回合出牌。只有回合中途的快照、没有此前历史时，执行器在扣费前拒绝这次出牌。已持有该能力时叠层沿用原计数；进入本人的下一回合后也不再需要缺失的那段历史。见[正反对照](../Sts2Tests/PowerWave6CTests.lean)。

## 拼池和订阅是两套规则

对照 [ModHelper.lean](../Sts2Model/Hook/ModHelper.lean) 的两个注册表与示例末尾的 `registrationCheck`：

- **内容池按添加顺序。** 先 `addModelToPool`，再 `concatModelsFromMods`。结果是原池在前、追加项在后，不按 Mod ID 排序或去重。保存返回的新注册表：即便此前没有追加项，该 `poolKey` 也已冻结。之后对它添加会返回 `.error`（原版抛 `InvalidOperationException`），不是静默忽略；其他池仍可添加。
- **钩子按订阅 ID。** 局内与战斗订阅分别维护。`subscribeCombatHooks` 按 ID 排序，同 ID 后来的订阅被忽略，单个订阅内模型顺序保留。`modComposition_safe` 证明交换两个**不同 ID** 的注册顺序不改变订阅表，不代表钩子效果可交换。`flattenCombat` 只产生订阅列表；需要时传给接受 `modSubscribers` 的管线，不能代替给生物挂能力或给玩家装备遗物。

原版对照：在同版本 `sts2.dll` 重建的本地 `reference/sts2/` 下查 `MegaCrit.Sts2.Core.Modding/ModHelper.cs`、`MegaCrit.Sts2.Core.Hooks/Hook.cs`、`MegaCrit.Sts2.Core.Models/CardModel.cs` 和 `MegaCrit.Sts2.Core.Commands/CreatureCmd.cs`。反编译表达式不明确时核对同一 DLL 的 IL；程序集和反编译产物不入库。参见[源码与定理溯源](traceability.md)。

## 用分支复盘检验估算

[ReplayAnalyzerExample.lean](../contrib/examples/ReplayAnalyzerExample.lean) 给两位玩家安排同一组牌。P2 先打双重打击和升级打击，P1 最后打痛击，34 HP 的敌人剩 7。`analyzeMissedVulnerable` 只看首次施加易伤**之前的事件**，不把痛击自身算进去。三次命中从 5、5、9 估为 7、7、13，合计多 8。这是格挡前估算，遇到封顶、转移或其他监听者时不能用它断言击杀。

`branchCounterfactual` 用 [seek 和 forkTimeline](../Sts2Model/Replay/Timeline.lean) 比较实际重放结果。分叉位置是保留的事件数，`0` 表示从初态替换全部事件。把痛击移到第一张，敌人剩 0，生命差为 −7。`findLethalActionOrder` 用出牌结果的 `victory` 判断胜利：深度 2 无解，深度 3 找到 `1001 → 2001 → 2002`。它只排列给定的固定目标动作，每项至多一次；遇到缺行为或交互选择会报错，不当作无解，也不搜索完整联机队列。

要查看外部 v1 Trace 的指定位置，可用自带样例：

```sh
mkdir -p .agent_works
lake exe sts2sim --export-sample-trace .agent_works/sample_trace.json
lake exe sts2sim --inspect .agent_works/sample_trace.json --verify --viewer 2 --seek 2
```

`--seek 2` 显示前两个事件之后的状态；`--viewer` 用玩家 ID。未知卡牌会在第一次尝试出牌时中止回放，不从面板伤害或格挡猜测效果。`--verify` 检查给定的校验点，注意 `checked` 和 `mismatches`。FNV 校验只覆盖选定字段，不证明所有状态一致。`opaqueStep` 是输入提供的增量，不是模型推导出的效果。v1 Trace 不是局存档；原生录制、差分和证据审计见 [Sts2Replay](../tools/Sts2Replay/README.md)。

## 局外遗物对照

有些遗物仅改变某次机会的候选、价格、次数或库存，不能从“持有过它”推定触发。[RunRelicComparison](../contrib/examples/RunRelicComparison.lean) 在仓库根运行，使用[原生无头宿主](../tools/Sts2Replay/README.md#无头原生-oracle-差分tier-3)的游戏安装配置。

```sh
lake build Sts2Model.Content.Encounters.SeededRun Sts2Model.Replay.TraceCodec.Wire Sts2Model.Run.RoomDecision.Domain
dotnet build tools/Sts2HeadlessOracle/Sts2HeadlessOracle.csproj --nologo
lake env lean --run contrib/examples/RunRelicComparison.lean
```

示例现场调用 `--probe-run-relics`，要求原生检查通过。Lean 端用 `prepareRunRequest` 和原始种子 `RELIC155` 开普通 A0 铁甲战士局，不走会把 `I` 变成 `1` 的大厅输入规范化。对每个 ID 从同一不可变起点分别算“不持有”和“获得一件”，不把原生掉落、商店或牌组作为模型输入。两边都要匹配，且两组必须有区别。

检查的是 16 件遗物的特定触发点，不是 16 条自然路线。比如商店比较商品、价格或整店收购与删牌后的库存；局末奖励比较金额、遗物、药水、卡牌顺序、升级、附魔和重掷资格。非重掷奖励不保留来源赔率标签，故不比较 `odds` 名称。`DINGY_RUG` 检查加入无色池的规则，不证明每一次随机抽取。战斗胜利、进店等触发条件由实验指定，不计入整局匹配或 L6。

## 判断遗物在某房间是否生效

给局外遗物配置 `.markCombatRooms count` 后，`nav.markedCombats` 中的每组 `CombatRoomMarks` 分别保存 `owner`、`relic`、`actIndex` 和 `coords`。组装存档时保留成对坐标，不能把列和行分开查找。用 `nav.isMarkedCombatAt playerId relic coord` 查询，普通观察传 `nav.currentCoord`，加载中的房间传存档目的地。

以毛皮大衣为例，打完标记战斗，在奖励页和地图页仍命中原坐标，走进未标记事件时才变为未命中。获得幕限制图标再生成，不限制坐标判断。不能把战斗监听用的 `counter` 当作剩余次数。见[换幕与进房见证](../Sts2Tests/EventRelicWave4B9Tests.lean)。

## 从幕队列抽事件

单人到达事件房、还没有抽取内容时，用 `Expedition.enterNextActEvent env s rooms`。后续同时使用它返回的冒险状态和幕队列，不能把旧队列传给下一次抽取。多人由 `travelParty` 完成同一次抽取，不能让各席位各抽一次。

- 实现 `EventSpec` 时，普通约束放 `isAllowed`，依赖解锁角色或可交易遗物的条件放 `isAllowedWithEnv`。二者读取同一份抽取前状态。多人要每个席位都满足；例如巨花要求每人至少 19 HP。
- 如果自己驱动 `ActRoomSet.pullNextEvent`，传入 `runState`、事件注册表和 `EventSpec → Except String Bool` 判定器。单人用 `s.eventAllowed env`。不再只传生命和袋子是否为空。未知事件、缺少个人遗物袋和空队列会报错。
- 原版最多筛一圈，再执行任务替换并记录最终 ID。一整圈都不合格时仍使用绕回的槽位，不能无限重抽，也不能在入房后重新判定。按名字请求 `.enterEvent` 没有经过抽取，仍须满足入池条件或本幕的强制任务条件。

参见[房间与结算](traceability.md#房间与结算)及[逐项证据的边界](fidelity_v01150.md#怎样阅读逐项证据)。

## 对照抽牌返回值与历史

[抽牌见证](../Sts2Tests/PowerWave6DTests.lean#L627)里，牌堆从顶到底是虚无牌 20、防御 21、痛击 22、防御 23。起手请求两张，Pagestorm 见到 20 又抽一张。要修改**这次请求抽到的牌**，遍历 `drawFor` 的返回值 `[20,22]`；要统计**实际抽牌次数**，读历史里的 `20 起手 → 21 额外 → 22 起手`。Stratagem 在重洗后选入手牌的卡不算抽牌，选满手时后续抽牌停止。

自定义洗牌监听直接返回 `chooseDrawToHand`，无需另设交互标志。有手选或自动牌时用 `setupPlayerTurnResumable` 或 `execPlayCardHeadless`，把 `pending` 交给 `resumeCardPlay`。不要从头重放整个批次。

**同步还是暂停？** 已知全部答案时，`runEffectM env cs (some pid) cid effect` 和 `execUsePotionHeadless env cs pid slot target` 都返回 `Except String HeadlessCardResult`。用 `choiceStream` 传答案，用 `sync` 传现有选择编号；成功后从结果读取 `combat`、`history`、`attributions`、`stream` 和 `sync`。不要再按元组解构或调用旧的 `EffectM.runSync`。缺答案时返回错误，不提供半结算的状态。需要展示药水候选时用 `execUsePotionResumable`。例如 [Ashwater](../Sts2Tests/PotionTests.lean#L243) 允许选择零张，但仍须提交 `.cards []`；什么都不提交表示仍在等待。

## 队伍重放

`lake exe sts2sim --seeded-replay 种子 [选项] 动作文件 角色...` 从 Neow 开始，用**原版环境**重演动作文本，不加载上面的 `modEffectEnv`。种子为非空 ASCII，去首尾空白、转大写并将 O/I 换成 0/1。按席位给 1–4 个角色，默认全解锁、已发现；换位会改变个人随机流。标准模式默认 A0，`--ascension N` 取 0–10，`--a10` 等价于 `--ascension 10`；`--dread` 固定 10，`--blitz` 取 0–5。选项放在动作文件之前，`-` 表示标准输入。

```sh
lake exe sts2sim --seeded-replay FJCF0ZF4J1M1 --dread - SILENT FOOL <<'ACTIONS'
0 ancient 0
0 leave
1 ancient 0
1 leave
travel 1,1 1,1
battle
0 play 36
ACTIONS
```

1. 只保留前四行时，两席都回到地图，`next` 给出可投票的坐标。两人都投 `1,1`，进入战斗房后用 `battle` 开战。
2. 席位 0 打出实例 36（Survivor），`combat.pending` 显示 `player: 1`、`choice: 0`，要求选一张牌。对应关系查 `players[].slot` 与 `players[].player`。在 `ACTIONS` 前追加 `0 answer 0 cards 30` 和 `0 play 28 103` 两行，再运行：选牌清空，敌人 103 剩 44 HP。此时还可用 `0 end`、`0 undo`；队友尚未结束回合才有撤销窗口。
3. 换种子时先用空文件看 `players[].phase`，逐行追加并从头重放。看 `deck`、`hand` 和 `combat.enemies` 取对应实例或生物 ID；不要把永久牌 ID、战斗牌 ID、下标和玩家 ID 混用。`ledger` 记录逐席金币变化，`rng` 和 `players[].rng` 是随机流计数。输出是观测结果，不是下一次调用的输入。

只查入幕前的队伍和房间队列用 `--seeded-start 种子 [选项] 角色...`；只预览地图用 `--seeded-map 种子 幕号 [选项] 角色... [--path 列,行 ...]`。CLI 幕号从 1 开始，Lean `generateMap` 从 0 开始。预览路径包含起点，不结算此前奖励。上例第一幕从 `3,0` 起步；重放已自动进入 Neow，不要为起点再投票。

### 动作语法

每行一条，参数用空格分隔，忽略空行和整行 `#` 注释。席位、槽位、选项、奖励及分支从 0 开始。下表中 `[]` 表示可选，`|` 表示择一，`...` 表示可重复，不要输入这些标记。非法动作、选错人或缺票时在首个失败行停止，输出行号并返回 2。解析见 [Main.lean](../Sts2Sim/Main.lean) 和 [PartyReplay.lean](../Sts2Sim/PartyReplay.lean)。

**团队动作不加席位。** 每次投票按席位顺序每人一票，票内不加空格。

- `travel 列,行 ...` 移动；`vote 选项[,牌ID,...] ...` 处理共享事件；`open` 开箱后用 `treasure 下标[,牌ID,...] ...`，跳过票写 `-`。
- `battle` 开战，胜负确定后自动结算。胜利后各席处理奖励并 `done`。`advance` 切幕或进入建筑师，在 `final_event` 再用一次确认胜利。双首领之间仍要投票移动。

**个人动作先写席位和空格。** 例如 `1 ancient 0`。可选的永久牌 ID 列表省略表示不传手动选择；当规则要求手选时须给足不同的合格实例。

- 古神与事件：`ancient 选项 [牌ID ...]`、`event 选项 [牌ID ...]`、`pick 下标或-`、`bundle 下标`、`grid [下标 ...]`、`tool small|big`、`click x y`、`subroom monster|elite|boss`、`leave`。`grid` 按本次展示顺序，不按永久牌组排序。先结清后续选择，再离房。
- 战斗：`play 牌ID [目标]`、`use 药槽 [目标]`、`discard 药槽`、`end [玩家ID,选择号,结果 ...]`、`undo`、`answer 选择号 结果`。`answer` 结果用 `cards [牌ID ...]`、`index 下标`、`creature 编号` 或 `skip`。`end` 随附的每个答案用紧凑格式，如 `1,0,cards:30+31`，结果可为 `cards:`（空列表）、`cards:N+M`、`index:N`、`creature:N` 或 `skip`。
- 奖励：`gold|potion 奖励 [分支]`、`card 奖励 选项 [分支]`、`remove 奖励 牌ID [分支]`、`relic|sacrifice 奖励 [分支 [牌ID ...]]`、`skip|reroll 奖励`、`done`。战斗外也可 `discard 药槽`。
- 商店：`buy-card|buy-potion 槽位`、`buy-relic 槽位 [牌ID ...]`、`purge 牌ID`。闪击用 `buy-blitz 槽位 [牌ID ...]`，读取 `players[].merchant.slots` 的原编号与 `choices_remaining`，而非把已选项移除后重新编号。营火：`heal`、`mend 队友席位`、`smith 牌ID`、`lift`、`dig [牌ID ...]`、`cook 牌ID 牌ID`、`clone`、`kindle`、`evolve`、`restore`、`hatch`。用 `leave` 离开。

### 在 Lean 中恢复同一次选择

运行过上面的 `lake exe` 后，可直接执行以下命令。`PartyBattle.act` 接受席位，但答复携带原选择者和选择号，不是队列动作号。保留整个 `waiting`，只保存 `combat` 会丢掉挂起队列。宿主已推进自动阶段，不要再手动派发回合钩子。

```sh
lake env lean --stdin <<'LEAN'
import Sts2Model.Content.Encounters.PartyCombat
open Sts2Model.Content

#eval show Except String (List Nat) from do
  let env := vanillaEffectEnv
  let seed ← prepareSeededRun "FJCF0ZF4J1M1" ⟨.dread, 10⟩ ["SILENT", "FOOL"]
  let mut run ← seed.begin
  for slot in [0, 1] do
    run ← run.choose env slot (.chooseAncientRelic 0)
    run ← run.choose env slot .leaveRoom
  let battle ← startPartyCombat (← travelParty run [⟨1, 1⟩, ⟨1, 1⟩])
  let waiting ← battle.act env 0 (.playCard 36)
  let [(_, c)] := waiting.pending | throw "expected one pending choice"
  let resumed ← waiting.act env 0 (.answerCardChoice c.chooser c.choiceId (.cards [30]))
  let played ← resumed.act env 0 (.playCard 28 (some 103))
  return played.combat.enemies.map (·.currentHp)
LEAN
```

输出 `Except.ok [44, 50]`。直接用 Lean 时动作失败返回 `.error`，保留前一个成功状态即可修正输入；战斗结束后由调用方执行 `battle.settle`。完整入口见 [SeededRun](../Sts2Model/Content/Encounters/SeededRun.lean) 和 [PartyCombat](../Sts2Model/Content/Encounters/PartyCombat.lean)。
