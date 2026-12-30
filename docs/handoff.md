# 维护者入口：下一步做什么

当前规则基线是 STS2 `v0.115.0`（`5b7e59a8`）。[README](../README.md) 说明环境、目录和回归基线。**从可复现的分歧或缺少证据的分支选题，不从目录数量推断还有哪些规则要写。** 按改动查[开发与验收清单](collaboration.md)。

[封版报告](fidelity_v01150.md)区分桌面校准、原生与 Lean 的差分、定向反例及独立盲测。用[逐项索引](fidelity_v01150.tsv)的 `missing` 找未见分支，优先处理会改变资源、候选、下一次随机调用或结局的差异。查第一处不一致时同时保留两端上一步，不能从已分歧的状态继续累计“独立错误”。

## Wave 15.5 收尾边界

四轮原始判定均保留，最后一轮 D 有一场 `FERAL` 分歧。**本阶段交付审计和定向修复，不签发全局等价结论。** 维护时先用[短复现命令](fidelity_v01150.md#快速复跑四轮的反例与一条胜局)确认历史反例。需要独立验收新构建时，另定样本和停止条件；不要抽到全绿才挑一批报告。

证据最薄弱的是人工操作与无头之间的中间状态、多人桌面同步、深层胜局和低频联动。最后一轮的 330 局只有 9 局进入第三幕，唯一胜局来自搜索策略。优先收集能改变结算、选择或下一次随机调用的具体反例，而不是重复相同的首幕。

## 六个转换域的结构审计

先看[九条录像的规则等价复验](fidelity_v01150.md#规则等价复验)。实机与原生宿主的时序问题不能靠修改 Lean 消除。**结构分叉不等于已证实的原版行为错误**。优先复用命令已经算出的事实，不建第二套世界状态，也不把[整局 Transition](architecture.md#对局执行边界)倒灌给战斗层。

| 语义域 | 可收拢的位置 | 必须分开的边界 |
|---|---|---|
| 移牌、生成、归堆与身份 | [CardPile](../Sts2Model/Command/CardPile.lean#L23) 已有普通插入和首次登记；[CardCmd](../Sts2Model/Command/CardCmd.lean#L70) 组织生成和变换。 | 批量物化、生成历史、入堆和通知有先后。移动、初始牌序与新入战登记不是同一动作，不能按实例号推网络编号。 |
| 伤害、格挡、生命、死亡 | [单次命中](../Sts2Model/Command/CreatureCmd.lean#L221) 已把修正值交给[归因](../Sts2Model/Combat/EffectM.lean#L442)，不再重跑监听器。 | 合法零格挡仍可能触发监听；主动清盾、破盾不同。HP 归零不是确认死亡，回执后置反应和批次死亡不能提前。 |
| 能力施加、叠层、移除 | [PowerCmd](../Sts2Model/Command/PowerCmd.lean#L321) 已区分新实例与叠层。优先核对直接赋值、减时、自动过期与完整移除通知。 | `PowerCmd.cs:105–203,219–255`：新施加与零偏移叠层的记史条件不同，不能把请求量当作实际增量。 |
| 能量、星数与费用捕获 | [quoteCardPlay](../Sts2Model/Command/CardCmd.lean#L630) 在决策和实际执行时分别报价。同步与可暂停出牌共用 `beginPaidPlay`。 | 能量回调看见旧星数和新能量 X。回调改变余额后，仍扣之前定下的星费；[耳环代付](../Sts2Tests/PowerWave6CTests.lean#L224)后自动出牌不再扣款。 |
| 抽牌、选牌、暂停恢复 | [逐张入手与记史](../Sts2Model/Command/CardPile.lean#L125)在洗牌监听结束后重读牌堆。[普通命令与可恢复抽牌](../Sts2Model/Command/CardCmd.lean#L385)共用同一批次循环和监听顺序。 | [返回批次不含嵌套抽牌，历史包含](../Sts2Tests/PowerWave6DTests.lean#L627)。选入手牌不算抽牌。独立效果和药水须[完成全部选择](../Sts2Model/Combat/CardExec.lean#L1096)才算同步成功；[主动空选不等于没有答复](../Sts2Tests/PotionTests.lean#L243)。 |
| 回合与终局 | [Driver](../Sts2Model/Combat/Driver.lean#L100) 管跨席汇合，[TurnLoop](../Sts2Model/Combat/TurnLoop.lean#L457) 管清手、换边和终局检查。 | `CombatManager.cs:1640–1701,1881–1904` 有明确屏障。检查自动出牌致死时同批监听的尾部、待败和额外换边，不改成每条命令后立即结算。 |

### 单次命中的转换边界

`CreatureCmd.cs:285–344,421–457` 每个实际命中只取一次修正伤害。`BeforeDamageReceived` 前的 `GetDamageResults` 用于表现，之后才按反应后的格挡、生命和重定向结算。`DamageHit.basis` 留下前者使用的输入和修正值，不缓存预览回执。死亡攻击者在批次开始前短路，仍返回空伤害回执，但不触发监听、记史或归因；反伤中途击杀不能撤回已开始的批次。

[普通命中](../Sts2Model/Combat/EffectM.lean#L1010) 在批次后置反应前观察生命；[CORRUPTED 自伤](../Sts2Model/Combat/CardExec.lean#L301) 在自伤结算完成后观察。两者共享同一归因函数。核对[命中证明](../Sts2Proofs/DamagePipeline.lean#L617)、[逐击见证](../Sts2Tests/TimelineTests.lean#L1357)及[暂停恢复](../Sts2Tests/PowerWave6DTests.lean#L437)，不能只比最终 HP。

例：Osty 主动攻击荆棘怪，反伤直接命中 Osty，**先记宠物，再记主人**，即使主人零格挡也保留通知。敌方攻击玩家、Osty 替主人承伤则是另一条路径，先记主人再记宠物。两者不能根据最终 HP 推回。

## 按手头材料选工作

| 手头材料 | 下一步 | 能交付什么 |
|---|---|---|
| 只有 Lean 和本地 `reference/sts2/` | 从[源码与定理索引](traceability.md)选一个转换，查原版调用者与不触发的路径。对照下方现有见证，先确定哪条性质还没有被断言。 | 一个有 C# 依据的边界反例、规则修正或不变量证明。Lean 自检不是实机证据。 |
| 有同版游戏和录制条件 | 按[录制说明](../tools/Sts2StateRecorderMod/README.md)保留完整新开局。优先补恐惧 A10 的入幕、换幕加咒，或多人同场的投票、选牌暂停与逐席结算。 | 标明模式、席位、动作、可对照的检查点和工具尚不能消费的部分。多人实录不能交给单人校准器判通过。 |
| 有本地连续对局档案 | 按[差分工具指南](../tools/Sts2Replay/README.md)用 `run_campaign` 区分历史结果和当前构建复验。看 `run_coverage` 的 `missing_branches`，例如同一张牌的基础与升级用法，或同一事件的另一条路径；用 `run_policy` 引导下一局。 | 指出前后新增的原生执行及一致前缀，附来源和位置。策略偏好、候选出现和实际执行分开算；不要混合整局与构造战斗的统计。 |
| 有可信分歧 | 用 `run_differential` 的 `first_divergence` 找首个差异；整局用 `run_reduction` 从原种子和动作重验，不能独立复现的战斗保留必要前缀。构造战斗档案则按[探索手册](omp_fuzz_runbook.md)审计、归因。 | 可重复的触发路径、首个字段差异及相反条件。签名是线索，不是修复授权；模型派单另走[修复手册](omp_repair_runbook.md)。 |
| 要跟进新版本 | 分开保留新旧源码、清单和程序集身份。用 [Sts2VersionAudit](../tools/Sts2VersionAudit/) 的 `--diff --json` 对比两个版本，再用 [version_impact](../tools/Sts2Replay/version_impact.py) 选择受影响的历史样本。 | 分开报告源码变化、目标版原生变化、目标版与 Lean 的差异，以及缺失或无法重现的分支。选中重验不等于通过。 |

## 从现有见证定位第一处差异

- **开局或路线不同**：看 [SeededRun](../Sts2Model/Content/Encounters/SeededRun.lean)。`prepareSeededRun` 假设全解锁、全发现，抽好房间后尚未入幕；地图预览不消费房间。`begin` 才进入首幕。已有地图的 `toExpedition` 只接标准单人，不能据此验证恐惧领域。实录和实时对照都用 `prepareRunRequest` 并显式传入 `RunAccount`；缺少探索证据时不得改用全解锁。
- **选项、价格或同步编号不同**：从 [DecisionPoint](../Sts2Model/Run/Decision.lean) 查同一席位当时的合法动作，再对照[房间决策](../Sts2Tests/RoomDecisionTests.lean)和[战斗决策](../Sts2Tests/CombatDecisionTests.lean)。例如[双人恐惧见证](../Sts2Tests/DecisionTests.lean)用 `05MF1ERX5VEU`、`SILENT FOOL`，席位 0 在 Neow 取 `PRECISE_SCISSORS`：等待期间牌组不变，队友不能代答，正确应答只提交一次。角色和开局构造见 [RunFixture](../Sts2Tests/Fixtures/RunFixture.lean)。
- **战后账目或进度不同**：分别比较 `PartyRun` 的共享世界、`RunSession` 的同步器、`PartySeat` 的个人进度。沿[结算见证](../Sts2Tests/PartySettlementTests.lean)和[提交约束](../Sts2Proofs/PartySettlement.lean)查写入点；不要在 `RunReplay` 补金币、生命、选牌编号或满栏奖励。分段执行与连续执行的关系见[决策证明](../Sts2Proofs/Decision.lean)。

## 哪些结论仍缺证据

[标准单人桌面录像](fidelity_v01150.md#桌面与无头直接比较)共 6 条短录像和 3 条完整路线。可按本地录制中的种子定位：`MJHXZR7MVPYZ`（故障机器人 A5）含嵌套奖励、取消出牌和首幕首领败北；`UDAY7FP3EKAR`（静默猎手 A5）含续录重进、两次换幕、建筑师与胜利清场。**种子不是动作脚本**。优先用[决策前见证](../tools/Sts2StateRecorderMod/README.md#17-单人桌面决策见证可选)补录稳定出牌与手选，保留所有未选候选；之后再比较快速连点与换回合时可提交的动作。不能用旧录像证明其他选择、多人或恐惧整局等价。

**进度或模式不同**：先查 `prepareRunRequest`，再看 [RunModeTests](../Sts2Tests/RunModeTests.lean)、[教学奖励](../Sts2Model/Content/Encounters/Tutorial.lean)与[闪击商店](../Sts2Model/Run/Expedition/BlitzMerchant.lean)。解锁 Underdocks 不代表到访过；缺少到访记录且无法由遭遇证明时必须补录 `discovered_acts`，不能猜。每日局比较服务器日期、人数与两端独立抽到的配置。自订局先核对修饰符的实际顺序及角色参数。

同一份大厅输入可用[多人驱动](../tools/Sts2Replay/README.md)运行。先查各席位原生校验和，再查第一个分歧动作。若仅终局格挡不同，区分战胜清场和战败回调。无头单机、本地多进程、真实 UI 和公网联机的证据不能相互替代。优先补齐缺失分支和第一处分歧，不重复抄录持续变化的测试总数。
