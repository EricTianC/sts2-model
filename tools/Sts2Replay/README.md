# `Sts2Replay` — 录制解析、原生 Lean 差分与时间线查看器

统一工具包，只使用 Python 标准库（经 `uv run python ...` 运行）。支持 `Sts2StateRecorderMod` v2 的 `.sts2rec`（`sts2.rec.v2`：`FRM2` 实时流、`BLK2` 分块归档与 `IDX2` 尾部索引，自动合并 `combat_dynamic` 紧凑快照），并向后兼容 v1 的 `.full.ndjson`、`.delta.ndjson.gz` 与 `.full.ndjson.xz`。

按输入选择：[原始战斗](#战斗差分) · [整局录制](#单人连续回放) · [原生与 Lean 同步决策](#连续决策差分) · [多人](#多人同局对照) · [独立战斗采集](#批量独立战斗) · [版本复验](#档案与换版)

战斗差分与单步差分需要已构建的原生 Worker：

```bash
lake build sts2sim
```

Python 回归从仓库根目录运行：

```bash
uv run python -m unittest discover -s tools/Sts2Replay -t .
```

`replay_worker.driver` 复用一个已构建的进程。`combat_steps` 翻译录制动作，`protocol_restore` 与 `protocol_projection` 负责快照和投影，`replay_step` 构造单步，`replay_compare` 比较结果。`differential` 负责报告、见证和 CLI；`run_replay` / `run_projection` 对应连续整局。验证器身份保留 `protocol_sha256` 和 `differential_sha256` 的原有含义，另用 `processing_sha256` 记录各处理模块。

## 时间线查看器

```bash
uv run python tools/Sts2Replay/server.py --dir reference/state_recordings --port 8765
```

服务维护一个线程安全的常驻 `sts2sim --worker` 进程，按战斗按需读取事件，提供：

- `GET /api/recordings`：录像列表（带缓存头部元数据）。
- `GET /api/recording?id=...`：版本信息与战斗目录。
- `GET /api/combat?id=...&combat=N`：仅读取指定战斗的事件摘要。
- `GET /api/step?id=...&seq=K`：单事件摘要与队列。
- `GET /api/analyze?id=...&combat=N`、`GET /api/witness?id=...&combat=N`、`GET /api/raw?id=...&seq=K`。

## 战斗差分

```bash
uv run python tools/Sts2Replay/differential.py <file> --combat 1 --out report.json
uv run python tools/Sts2Replay/differential.py <file> --combat 1 --witness --out case.json
uv run python tools/Sts2Replay/differential.py case.json --verify-witness
```

`--witness` 对照不可更改的录制检查点，只缩短模型输入。它不证明原版也执行了删减后的路线。整局反例用[双端缩减](#连续决策差分)，单战提取不再删除已通过双端复验的命令。

Worker 协议为 `sts2.replay-input.v4`。步骤使用独立的 `stepId` 与可选 `checkpointSeq`，支持多人交互、Dread 局、已建模附魔/费用修饰、纯局外遗物、暂停与逆序恢复、`GenericHookGameAction` 选牌；缺少必要字段、未知模式、未建模的每日修饰符或未知内容会显式报错或标记 `unsupported`。单战与单步输入的 `gameMode` 取 `Standard`、`Dread`、`Blitz`、`Daily`，与 `ascensionLevel` 一同校验。

从队列执行的出牌会再次判定是否可打。若原版取消，保留 `cancelled_play` 检查点；模拟器不接收取消结果。触发动画期间，先验证 HUD 显示阈值与 Normal 状态，再按实录私有计数对照逻辑余数和待触发状态，避免用一秒的动画持续时间推断出牌数量。

手动或卡牌强制结束回合后，全员就绪的动作停在 `BeforeFlush` 之后。录像已排入 `ReadyToBeginEnemyTurnAction` 时，对拍此处的手牌、以太牌消耗及钩子结果；独立的 `advance_turn` 再执行弃牌、换边与下一回合。它不是玩家输入。旧录像应重新提取步骤，不直接复用 v2 请求。

首回合进入出牌阶段前就可能获胜。`CombatManager.cs:843–865` 在自动出牌后先判胜，只有战斗仍继续才发布 `TurnStarted`。录像须有 `combat_began`、首回合玩家侧 `Start` 或 `AutoPrePlay` 期间的 `is_ending`、`combat_won` 和 `combat_ended`。此时直接比较 `begin` 的终局，不补玩家动作或虚构回合检查点。只有胜利标记、缺失过程帧或已经进入 `Play` 均不能免除回合证据。

自动阶段中，已预留但无需玩家回答的 Hook 由 `resume_auto` 按原选择者和编号恢复。它不接受答案，也不计作外部输入。开场自动结束时保留 `turn_started` 检查点，再按实际切边生成一次 `advance_turn`；无需额外的 `end_turn`。

牌堆按 `[combat_card_index, entry, current_upgrade_level]` 逐项比较。出牌和选牌也使用网络编号，而非手牌位置或 Lean 内部实例号。整场从开场登记表连续重放，即使原牌被移除也不复用旧编号。

能力按原生监听顺序逐实例比较名称和层数，多实例还比较实例模式、施加者和目标，不比较进程私有编号。炸弹保留各自的伤害，环形坚韧保留修正后的格挡（十进制尾数和小数位数），不从剩余回合数推算。`FUR_COAT` 按存档中成对的列、行和当前房间坐标恢复，不使用显示计数。更新后请 `lake build sts2sim`，从原录像重新生成请求、差分报告与见证（`sts2.differential.v2`、`sts2.witness.v2`）。

整场检查点另比对有序卡牌的基础/局部费用、临时星费、关键词、标签、附魔、苦难与重放；球槽容量、顺序与实际被动/激发值（含暗球蓄力）、箭槽、金币、药水、遗物状态与显示值、主卡组、逃跑实体、怪物招式与有序意图类型、能力私有状态和跳过持续时间位。比较九条战斗流、玩家四条独立流和怪物私有 RNG 的计数及四个状态字。战斗中无法还原对象身份的进行中选牌/打牌字典不作相等推断。旧 compact 帧没有当帧主卡组会被拒绝，不能用开场牌组代替。

战斗牌堆比较当前有效关键词（含 Hexed 的虚无和幻影刀刃的保留），不把临时授予的关键词写回永久牌组。Momentum 的额外伤害以原生 `custom_fields.extraDamage` 为准；缺失不能当作零。锻造生成的君王之剑无星费，基础值是 `-1`，不同于零星费。

偷取力量和敏捷按死亡时应返还的正值逐目标比较，原生记录必须是负的属性变化量。天鹅绒项圈按持有者本回合已经开始的出牌计数，包含尚未完成选牌的出牌。

胜利只剥离清场销毁的牌堆、格挡、能力、离场死者与阵营；保留能量、星、回合数和局外持久态。球槽始终参与比较；战斗结束时保留蓄积值，但不再应用集中或 Infused Core 等战斗钩子。败北走 PendingLoss，不按胜利裁剪或重置遗物激活状态；玩家侧末日造成的待败在普通换边、敌方格挡清理后消费。已出手的怪物保留最后公布的 NextMove；敌方回合新召唤且尚未公布招式的怪物保持 `UNSET_MOVE`，不把初始分支当作招式。

遗物的显示计数、激活状态和是否耗尽分别比较。例如石制日历第七回合隐藏数字但仍激活，回合末触发后恢复普通状态；Wuppy 生命耗尽或南瓜蜡烛熄灭时为 `Disabled`，不等于 `is_used_up`。跨战计数的遗物（如钢笔尖）可在胜利后保持激活。情绪晶片的指示只在实际收到未格挡伤害的回调后亮起，不等同于下一回合触发球效果的历史条件。 熔岩石在首幕首领后保存 `HasTriggered`。读档会恢复普通图标，但不会再次发奖；战斗快照则保留当时的图标状态。

开场以快照覆盖关键词/标签。遗物扫描：42 个无参 `[SavedProperty]` 类，另有条件保存的 JossPaper。还原 WasUsed、茶具蓄能、Wuppy 生命、ToyBox 累计战数、宝箱与攻击等计数；显示取模不代替存档总数。Byrdine、Byrdpip 和 Pael’s Legion 外观不参与判定。

`combat_setup` 后按房间栈区分主房间与子房间，处理 Maw Bank 的购买标记和金币修正。胜利结算包括 Fishing Rod 的普通战计数与升级、Toy Box 的蜡制遗物融化、Wongo’s Mystery Ticket 的累计战数，以及 Pael’s Tooth 按存牌顺序用持有者的 Rewards 流抽取、升级、返牌。存牌摘要缺失或与显示数量不符时拒绝回放。原录制的 `SerializableCard` 摘要只有 ID、实例和升级等级，不能还原未记录的附魔或私有属性。终帧不预发奖励，LavaRock、SilkenTress 和奖券的奖励生成仍属于局外流程。

## 单人连续回放

```bash
lake build sts2sim
uv run python -m tools.Sts2Replay.differential <file.sts2rec> --mode run --out run.json
uv run python -m tools.Sts2Replay.differential <new.sts2rec> --mode run --resume <saved.sts2rec> --out run.json
```

从 `v0.115.0` 新开单人局的 Neow 起算，到 `run_cleanup` 为止。标准 A0–A10 和恐惧 A10 使用同一配置入口。支持跨幕古神与建筑师终局、事件内奖励、取消锻造、药水栏满时领取失败。`match` 仅表示该路线的检查点一致，不覆盖未选分支。

`--resume` 接同一局战斗中退出后重新进房的一份续录。保留退出前的动作和检查点，不结算中断战斗；重用投票后的进房起点，重置会话编号，重新推演同一战斗。存档快照只作对照，不回填状态。`combats` 统计战斗房间，`attempts` 还计入放弃的尝试。`seq` 为连续序号，`source_file`、`source_seq` 定位原记录。不能单独从存档起算。

短录像若在战斗胜利、生成奖励后关局，缺少 `reward_selected` / `reward_resolved`，连续模式会拒绝，不能自行补成跳过。只检查已结束的战斗可用[战斗差分](#战斗差分)。单战从战斗快照重建，不能据此断言进房或后续领奖也匹配。完整路线和短录像的[实测区别](../../docs/fidelity_v01150.md#能否从桌面录像直接检验-lean)按同一批原始文件列出。

`inputs`（`sts2.run-input.v2`） 只含起始种子、角色、难度、账号进度、玩家动作及检查点位置。Lean 自行生成遭遇、洗牌顺序、事件、商店货架与价格、宝箱遗物和战后奖励，不从下一场快照恢复。`frames` 按录像顺序对照这些结果、战斗动作、永久牌组、生命、金币、遗物、药水及随机流。选项回调早于实际生效，事件结果在下一次选择或地图投票时对照。排查先看 `first_divergence.seq` 和 `differences`；后续推演失败仍保留已生成的帧。

商店检查点是库存生成后、进房遗物触发前的状态。满栏药水可以稍后重试；因遗物禁止入栏时，奖励已结清。取消锻造仍占用选择编号。以上结果由 Lean 模型决定，录制只提交选择和观察时点。

## 连续决策差分

从仓库根执行。先按[原生宿主](#无头原生-oracle-差分tier-3)的说明构建，再执行 `lake build sts2sim`。以下命令在本地创建新报告，不覆盖同名录像。

```bash
mkdir -p .agent_works
D=$(mktemp -d .agent_works/decisions.XXXXXXXX)
play() { uv run python -m tools.Sts2Replay.run_differential --out-dir "$D" "$@"; }
play --id normal --seed ABC122 --character IRONCLAD --ascension 0
play --id dread --seed DLL15QA22R --character SILENT --game-mode Dread
play --id blitz --seed ABC122 --game-mode Blitz --ascension 5
play --id custom --seed ABC122 --modifier DRAFT --modifier CHARACTER_CARDS:FOOL
play --id daily --daily-date 2026-01-02
play --id standard-win --seed KA2HZ6TMHNGT --character DEFECT --ascension 0 \
  --policy search --policy-seed 3714684086004835426 --max-nodes 4800 --max-depth 160
play --id same-input --replay "$D/normal.json"

# 同一自订 A10 开局，两种不同的检验：复现固定输入 / 自主选牌、走图和战斗。
play --id double-boss --replay contrib/examples/DoubleBossA10.json
play --id auto-boss --seed CLAW0025 --character DEFECT --ascension 10 \
  --modifier SEALED_DECK --modifier SPECIALIZED --modifier FLIGHT --modifier VINTAGE \
  --policy search --max-nodes 10000 --max-depth 160
```

- 标准局 A0–A10，恐惧固定 A10，闪击 A0–A5。`--custom` 是独立开关，不是第四种可选难度；重复 `--modifier` 会自动打开它。自订开局先按原版菜单排序并检查互斥组。每日挑战只给服务器日期，角色、进阶、修饰符和种子由两端各自计算，不能另传种子或角色。
- 默认使用完整解锁账号。`--profile FILE` 读取 `number_of_runs`、`unlocked_epochs`、`encounters_seen`、`wongo_points`；部分进度还要提供 `discovered_acts`。遭遇和幕使用带类别的原生 ID。新档的两个数为零、三个列表为空。不能用缺失进度冒充已解锁。
- `--recording FILE [--resume FILE]` 把 UI 实录翻译成玩家命令，在全新的无头宿主和 Lean 工作进程中同步执行。只要离线检查点，改用[单人连续回放](#单人连续回放)。`--replay REPORT` 只复用建局输入和命令，不信任原报告的结论。
- 自动策略有 `survival`、`random_legal`、`coverage_guided`、`adversarial`、`search`。`--policy-seed` 与游戏种子独立；`--limit` 限制整局命令数。生存策略只读取可见信息，如卡面费用、公开地图和修饰符，不预知问号房间。
- `search` 在单人战斗入口用模型状态规划，不是盲打。每场战斗的 `--max-nodes` 由所有分支和加宽搜索共享，`--max-depth` 限制单条路径的动作数。只有从原始战斗状态重放至胜利才执行该方案。局外和未求解战斗改用生存策略。检查 `search.fights` 中每场的状态和证书；整局 `MATCH` 不等于每场都找到了胜线。
- `--worker-timeout` 限制单次 Lean 请求的秒数，默认 30。高节点预算下，一次整场求解可能比普通动作慢得多；例如 `--max-nodes 8000 --max-depth 160 --worker-timeout 150`。超时仍记为 `UNTRUSTED`，不等于耗尽节点预算；保留旧报告，用新 ID 重新采集。
- 每一步比较可操作集合、房间状态、牌与实例、资源、进度和随机流。挂起的交易先比较预留编号与可选项，完成后再比结算结果。看 `first_divergence`、对应 `frames[step]` 和 `audit.issues`；前缀一致不算整局成功。状态与覆盖口径见[证据分级](../../docs/verification_roadmap.md)。
- 战后点“继续”只打开地图或进入跨幕投票，不等于已经放弃未领奖励。`0.5.1-spirehost` 在这段间隔以 `oracle_audit.room_exit_reward_id` 标记原生同步器仍持有的集合，操作域不再提供领取。真正离房时以 `rewards_set_skipped` 核对同一组奖励实例及领取状态。非终态奖励页仍在按下跳过时结算；重载不算离房。闪击或返回父事件可能在同一条命令内离房。
- 选择套包时 `option_indices` 指整个包，不是包内牌的位置。水晶球分 `sphere_tool` 与 `sphere_click` 两种动作，点过的中心不能再点。差分会核对隐藏物件，但自动策略只看格子、工具和次数，不读物件位置。
- `play_cards` 复现一组在队列中连续提交的出牌。可选的 `end_turn_after` 是原生战斗历史序号（正整数），不是脚本下标。它用于恢复动作尚未结束时插入的结束回合；不能把它拆成结算后的单独命令。
- 事件选牌使用打开提示时的全牌组位置。前序效果可能已经加入诅咒，但未提交的变化还没有写回外层状态。`TRIAL` 再次拒绝时，无头端按关闭放弃确认框处理；这不是确认放弃。自动策略不靠反复打开弹框推进事件。

### 连续采集和晋升

```bash
uv run python -m tools.Sts2Replay.run_batch --seed 20261230 --count 20 --round-size 10 --workers 3 \
  --out-dir "$D/batch" --campaign "$D/archive"
uv run python -m tools.Sts2Replay.run_campaign summary --dir "$D/archive" --no-coverage
uv run python -m tools.Sts2Replay.run_campaign recheck --dir "$D/archive" --id run_20261230_00000
```

每 66 局覆盖六角色 × 十一档标准进阶。指定 `--campaign` 后，每局独立重验一次，结果同时用于归档和覆盖；不可信记录单独保留，不计分。归档可先于轮次完成，反馈只在整轮结束后更新，因此工作进程的完成次序不影响后续选择。

使用同一方案和目录续跑，可以改变进程数，但不能更换验证器或轮次反馈。采集期间不要在同一目录重建可执行文件。批次的 `summary.json` 统计六种状态、可信结局和实际进入的第三幕首领。`matched_decisions` 只数可信前缀中两端都执行且结果一致的动作，`matched_phases` 按动作后的阶段拆分；不计初始观察、失败动作和未受信的对局。`coverage.json` 与 `priorities.json` 分别记录覆盖与下一批优先级。

单独复跑 `coverage_guided` 时，从 `plan.json` 取该局的配置和 `policy_seed`，再把该轮**开始时**的权重传给 `run_differential --coverage`。例如每轮 25 局，编号 `00356` 使用 `feedback/350.json`，不是最终的 `priorities.json`。这会重新选择动作；若只想核对当时实际提交的前缀，用 `--replay`。

对确有首差的报告执行 `run_reduction reduce REPORT --out DIR`，随后用 `run_reduction verify DIR/witness.json --out NEW_DIR` 双端复验。对符合条件的归档执行 `run_campaign promote --dir ARCHIVE --id ID`。此处及下文的模块短名均以 `uv run python -m tools.Sts2Replay.` 为前缀。修复后的前缀保留原停止点，不改写旧失败。

投影字段变更后，旧报告仍能按原摘要、原生事件、决策位置和合法动作核对输入，但旧结果标为 `STALE`，不给当前覆盖或晋升计分。同一原生版本和补丁账本下，`run_campaign recheck` 用原配置和输入重跑两端。比较原生结果时，按现行规则从封存的旧录像重新提取观察值，避免把字段口径变化认作 `NATIVE_CHANGED`；同一口径下实际状态变化仍会阻止晋升。账本或程序集变更则另建归档，不改旧锁。

重放 `TSPZLQCG1MEA` 一类免费回手组合时，区分合法动作和自动策略。`survival`、`coverage_guided`、`adversarial`（及 `search` 回退到生存策略时）在估计格挡已足后，不再优先重复同回合打过的零费、无可见伤害的非攻击防御牌。用战斗牌实例号跟踪，不依赖手牌槽。脚本仍可继续叠盾；不改变 `random_legal` 的采样域。直接调用 `run_policy.choose` 时，`history=` 传入本局已经提交的命令序列，不要传快照或未来动作。

### 多人同局对照

```bash
uv run python -m tools.Sts2Replay.party_differential --seed PARTY13 \
  --characters IRONCLAD SILENT DEFECT --ascension 0 --policy attack \
  --out "$D/party.json" --trace "$D/party.ndjson"
uv run python -m tools.Sts2Replay.party_differential --seed PARTY13 \
  --characters IRONCLAD SILENT --game-mode Blitz --ascension 5 --out "$D/blitz-party.json"
uv run python -m tools.Sts2Replay.party_differential --daily-date 2024-02-29 \
  --player-count 3 --out "$D/daily-party.json"
uv run python -m tools.Sts2Replay.party_differential --seed PARTY13 \
  --characters IRONCLAD SILENT --modifier SEALED_DECK --out "$D/sealed-party.json"
```

`--characters` 按座位给出 2–4 个角色。`--script` 允许显式重放带座位的行动，`--policy pass` 用于观察无人出牌的交接。每名玩家有自己的命令、投票和选择编号，整队共享地图、敌方回合、战利品和同步流。每日只给服务器日期和人数；不要再传种子或角色。自订、闪击与恐惧沿用单人建局规则。输出文件必须是新路径。

原生主机为每个客席启动独立进程，通过本地测试传输层转交序列化数据包。对拍检查各端校验和、同步状态与 Lean 投影。它能暴露结算和跨席乱序问题，但不能替代真实网络的断线、延迟和 UI 录制。

一席倒下不代表整队败北。伤害结算时先停用该席资源，若该席正在结算卡牌或药水，移动牌堆要等最外层效果返回。其他席位可继续操作，复活后再恢复监听。

## 单步差分

```bash
uv run python tools/Sts2Replay/differential.py <file> --mode step --limit 10
```

使用 `sts2.step-input.v3` 对一个已完成的 `PlayCardAction` 边界独立出牌，输出 `match` / `mismatch` / `unsupported` / `incomplete`。

旧录像若缺少 `next_combat_card_index`，单步仍可比较已有卡牌；需要预测新卡编号时返回 `unsupported`。此时请从开场做战斗差分，不能用局中可见的最大编号推算游标。

## 批量扫描

```bash
uv run python tools/Sts2Replay/differential.py --batch reference/state_recordings \
  --max-combats-per-file 3 --out .agent_works/batch.json
```

复用单个 Worker，在 `--out` 中汇总按 `version_match` 分组的 `match / diverged / unsupported / incomplete` 统计、Top 错误与首个分歧摘要。

## 无头原生 Oracle 差分（Tier 3）

需要本机合法安装 STS2（默认自动查找 Steam 目录或通过 `STS2_DATA_DIR` / `--data-dir` 指定）并已构建 `Sts2HeadlessOracle` 与 `sts2sim`：

```bash
dotnet build tools/Sts2HeadlessOracle/Sts2HeadlessOracle.csproj --nologo
dotnet run --no-build --project tools/Sts2HeadlessOracle/Sts2HeadlessOracle.csproj -- --info
dotnet run --no-build --project tools/Sts2HeadlessOracle/Sts2HeadlessOracle.csproj -- --probe-micro Sts2Tests/Data/micro_v01150.tsv
uv run python -m tools.Sts2Replay.headless --verify-determinism --seed PHASEB001
uv run python -m tools.Sts2Replay.headless --diff-smoke --seed PHASEB001 --out-dir .agent_works/phase_b_traces
uv run python -m tools.Sts2Replay.headless --calibrate-recordings reference/state_recordings
```

`headless.py` 经 JSON-lines 协议驱动 `Sts2HeadlessOracle --worker`（支持全 6 角色 Natural Run 与合法 API Constructed Scenario，含 `draw_order` / `keep_starting_relics` / 选牌暂停恢复），导出原生 `sts2_ideal.recorder.v2`（`.sts2rec`）后交给 `differential.py` 与预构建的 `.lake/build/bin/sts2sim --worker` 执行差分。缺帧、乱序、重复帧或多余帧不能判为 `MATCH`。

`constructed_combat` 的 `reset` 不保证已经入房。先处理 `pending_choice`：此时仅允许 `answer_choice`，牌组选择使用 `option_indices`，也可以在允许时跳过。多件遗物会依次等待，`draw_order` 针对领取完成后的牌组。指定遭遇走原版调试入房路径，首个房间有地图历史，`total_floor` 为 1。`in_combat=false` 不等于战斗已结束；`combat_ended` 仅在收到原版结算事件后为真。

构造 `SEA_GLASS` 时必须同时给出 `sea_glass_character`（例如 `IRONCLAD`），对应 Orobas 提供的角色选项，不能用原版控制台报错后的默认角色。`pending_choice.source` 标识实际选牌入口；两种网格按顺序传输完整索引列表（含 `[]`），可跳过的 `FromChooseACardScreen` 才用 `[-1]`。审计核对输入位置、候选数量、选择上下限和同步结果；仅有 `native: true` 不能证明选择合法。

`--diff-smoke` 还验证中断重置、连续领取 Claws / Gnarled Hammer、非法重复选择后的恢复、变牌后的抽牌顺序、Sea Glass 选两张及空选后的主牌组和原生败北结算。未结算、审计不可信、差分不匹配或补丁失败均返回非零。切换游戏版本后须用目标版本的 `STS2_DATA_DIR` 重新构建，不能用旧二进制验证新行为。

审计 v2 在 `combat_ended` 核对从本局 reset 起的网络、线程、延迟任务、错误日志、未观察异常与原生 Godot 调用增量。启动身份中的累积计数只供诊断。补丁账本包括选择观察器，必须能从条目重算哈希。缺少终局增量的旧录像可用于历史对照，但不能从旧 `MATCH` 推导 v2 的 `TRUSTED`。

## 单人 UI 校准

```bash
# 首战筛查；不是全路线验收
uv run python -m tools.Sts2Replay.headless --calibrate-recordings reference/state_recordings --calibration-combats 1
# 直接比较桌面录制与新开的原生无头局，不经过 Lean。短录像在 --route 前。
uv run python -m tools.Sts2Replay.ui_fidelity --output "$D/desktop" "$SHORT" \
  --route "$START" "$RESUME" --route "$OTHER_RUN"
```

一个 `--route` 是一条连续路线，可附一个续录文件。每条路线保存 `frames.jsonl`，`summary.json` 按实际帧位置、状态、RNG 和事件载荷分别统计。核对输入摘要后，先查首个非展示差异及缺帧，再区分“同一位置状态有别”和“事件本身不同步”；后者的 RNG 不应拿来计算同位命中率。非零退出时仍保留诊断。

`unexplained_episodes` 在每条路线内统计连续的非展示差异段。`lengths` 是长度直方图；`followed_by` 区分严格匹配、仅展示差异、缺帧和录像结束。`positions` 按事件种类、战斗号、战斗步号三元组区分原序相同、仅三元组重排、只剩事件种类及各自次数相同、事件次数不同。不会为凑出匹配而移动帧，也不把缺帧或录像结束算作恢复。

用 `ignoring_presentation.same_position_state_fields` 查同位槽内**全部**有差异的状态字段，避免只看首差漏掉同时变化的字段。数组下标合并为 `[]`，列表长度或对象缺键记在容器上。每个字段每槽最多计一次，一槽可涉及多个字段，所以不能直接相加当作差异槽数。`frames.jsonl` 在对应槽写出排序后的 `same_position_state_fields`，可按整组字段分桶，再用 `ui_seq`、`oracle_seq` 回查原值。错位、缺帧、仅载荷或仅展示差异不会进入该直方图，仍计入各自的严格结果。

按原始种子、角色和进阶启动独立自然局。从开局 `canonical_serializable_run.players[0].unlock_state` 读取全解锁老档的纪元、已见遭遇、历史局数与累计 Wongo 点数；不注入生成的幕、房间、战斗结果或 RNG 状态。仅恢复玩家 `UnlockState`，并非复制整个用户档案。缺少开局证据或共同事件不是完整快照时不认证。校准用 `ui_unlock_state` 只适用于不指定首幕的自然局；带此输入的导出不能作为普通 Campaign 场景的可信样本。

依录制的事件选项、地图投票、卡牌网络编号、目标、药水槽、回合与选牌结果驱动原生 worker。投票和移动均走原生队列，直接比较动作号、顺序和暂停状态。仅比较同一程序集下的共同事件帧；检查实例 ID 一一对应、校验游标和补丁账本；不比较进程私有摘要、封装层 FNV 和存档副本。无头端恢复 `ScrollBoxes` 选包和跳过的同步，不默认选第一包。TestMode 仍跳过 UI 校验器，计时与调度也不是场景树的真实帧时序。

`frames_matched` 和 `first_divergence` 始终按严格比较统计。`presentation` 分列意图动画缓存、卡牌 `CalculatedDamage.preview` 和攻击历史显示文本的差异次数及两端首例；`presentation_only_frames` 只计没有其他差异的帧。`first_unexplained_divergence` 继续查找同帧及后续帧中的其他差异，包括实际伤害、动作队列和 RNG。即使只剩展示差异，仍为 `diverged`，命令退出非零。

只收原始 RecorderMod 录屏，不收无头导出。无单人样本为 `unknown`；不支持的奖励操作、证据不全或差异都不能判通过。默认比较整份录屏；`--calibration-combats N` 明确限定到第 N 次 combat_ended（含），不是整局通过。跨战领取、重掷、跳过奖励若无等价 worker 输入，报告 `unsupported` 并保留已完成前缀。

录制要求：v0.115.0 / 5b7e59a8，仅启用当前 RecorderMod，`STS2_RECORDER_SNAPSHOT_MODE=full`、默认 v2 压缩；单人 Standard、无修改器、全解锁老档、新开局、推荐 A0。能设种子且仍为 Standard 时用 `AUDIT001`，否则保留游戏生成种子。首份 Silent 打 Survivor 手选弃牌；再录 Defect 充能/激发、Fool 射箭/回收、Necrobinder 召唤、Regent 星费、Ironclad 连续两战。可选补网格空选与多选、败北、药水。不要裁剪或从存档中途继续，正常结束录制后提交原始 `.sts2rec`；不必手删首战后事件。

### 决策前状态与规则边界

先按上节运行 `ui_fidelity`。它因真实差异退出非零时，仍可单独分析留存目录：

```bash
uv run python -m tools.Sts2Replay.ui_alignment "$D/desktop" --output "$D/alignment.json"
jq '.total, .excluded' "$D/alignment.json"
jq '.captures[] | {sources, endpoints: .outcome, cuts: .rule.boundaries.findings}' "$D/alignment.json"
```

在原工作目录执行，保留原录制路径。分析器不启动游戏、无头进程或 Lean。它核对源文件和 `oracle.ndjson` 摘要、运行时、版本、原生健康记录、重载偏移和清单，并重新生成逐槽账本与 `frames.jsonl` 逐字节摘要核对。缺少 `same_position_state_fields` 的旧版账本需另目录重采，不能用旧汇总猜测。输出 `sts2.ui-alignment.v1` 不覆盖已有文件。未经测量的输入列在 `excluded`；任何排除、`different` 或 `unknown` 都使总命令退出非零，**不改变各项各自的结论**。

| 项 | 如何读 `captures[]` |
|---|---|
| `runtime` | 原始共同协议按槽严格比较。即使只差动画缓存也不相等。`episodes` 给出每个连续差异段两端起始 `seq`、位置序列、动作类和字段。 |
| `rule` | `events` 在每次启动或续录内，按战斗号和事件种类核对第 n 次载荷与同一动作实例的前驱；不按值找配对。`order` 查全局事件和历史游标顺序，仅把入队与执行完成通知从这一列分离。`history_rng` 检查每条同序战斗历史的已登记流。`boundaries` 查开局、房间、投票、奖励、战斗、回合、玩家动作执行前、选牌与终局等边界的完整共同状态。`events.findings`、`boundaries.findings` 可逐个回查。 |
| `decision` | 对照无头命令**之前**的 `run_decision`，`menus` 比全部可选输入，`resources` 比点击前的资源和实体；两者均相同才算一次匹配。分母为非终局菜单数，非点击数。缺帧、只录到已选结果或没有相应局外菜单均为未知。 |
| `outcome` | `combats` 比遭遇、胜负证据和 `combat_ended` 的共同状态；`run` 比双方 `run_ended` 的胜负和共同状态。中断不计败北；一个终点吻合不能覆盖中途分歧。 |

要取桌面菜单，请在启动游戏前设置 `STS2_RECORDER_DESKTOP_DECISIONS=1`、`STS2_RECORDER_SNAPSHOT_MODE=full`，见[录制器说明](../Sts2StateRecorderMod/README.md#17-单人桌面决策见证可选)。战斗见证按启动段、战斗号、席位、入队动作号与实际输入关联；选择见证按同一范围内的预留选择号关联。仅 `FromCombatPile` 用战斗卡编号消除显示排序；按位置应答的网格保留原下标。数量按候选数截断上限，取消与零张确认分开。一次 `play_cards` 仅有一张命令前菜单，不能拿它证明后续点击；多出的桌面见证列在 `unpaired_desktop`。资源投影不含抽牌顺序、牌面文案或完整费用钩子，不能当作策略输入或完整 UI 的证明。

遇到同时存在差异和证据缺失的情形，先报 `different`，并分项保留 `unknown`。各分母有交集，不相加。具体依据和同批录像结果见[规则等价复验](../../docs/fidelity_v01150.md#规则等价复验)。

## 批量独立战斗

按场景指定遭遇、初始牌组或物品，适合验证某张牌和目标组合。不替代从牌组初始状态出发的自然局。

```bash
uv run python -m tools.Sts2Replay.batch_oracle --fuzz 200 --fuzz-seed 20260401 --workers 2 \
  --keep-traces diverged_and_novel --out-dir .agent_works/fuzz_run_01
```

自备规格用 `--specs FILE.jsonl` 替代 `--fuzz` 和 `--fuzz-seed`。切分覆盖缺口、校验外部规格、调度可编程生成器见[采集手册](../../docs/omp_fuzz_runbook.md)。

每个并发 worker 进程内常驻 1 个 `Sts2HeadlessOracle --worker` 与 1 个 `sts2sim --worker`，免除单场景重启开销；`--keep-traces` 支持 `diverged`（默认省空间）、`diverged_and_novel`（保留分歧与新增覆盖度样本）及 `all`。

`MAD_SCIENCE` 由 `TINKER_TIME` 事件配置。`deck` 和 `draw_order` 按实例指定，例如 `{"entry":"MAD_SCIENCE","upgraded":true,"tinker_time_rider":"WISDOM"}`。附加效果唯一确定牌型：攻击 `SAPPING/VIOLENCE/CHOKING`，技能 `ENERGIZED/WISDOM/CHAOS`，能力 `EXPERTISE/CURIOUS/IMPROVEMENT`。不能用裸卡名或预览用的 `NONE`。回放读取实录属性，不从场景请求推断缺失的牌型。

历史录像若牌型和附加效果均为 `None`，即使整场没打出该牌，回放也会拒绝。重新审计会分别报告录像配置和请求错误，不覆盖历史批次的可信标记。

`results.jsonl` 的 `status` 是原始差分结果，`audit` 独立报告请求兑现、原生执行和录像完整性。构造牌组在领取遗物前检查，强制抽牌顺序在实际重排后检查；选择按预留编号和实际范围验证。即使 MATCH，任何未通过审计的录像也会保留供排查，且不计入 `trusted_status_counts`。该审计仅涵盖所记录的边界，不证明无头宿主与 UI 完全等价。

定向场景设置 `"strict_script": true`：`action_script` 中有一步不合法或战斗提前结束导致没有执行完，报告失败，不让自动策略代打后冒充脚本成功。探索场景可以跳过不可用动作；检查 `script_matched` 与 `script_skipped`，不要从请求清单推断实际触发。

`max_steps` 是整场战斗的动作上限，`explore_steps` 是其中使用探索策略的步数（`0..max_steps`）。内置 fuzz 默认探索 12 步，插件默认取 12 与总步数一半向上取整的较小值，手写场景默认保持原策略。之后按合法动作收尾，每回合最多出三张牌，优先攻击低血量目标；显式脚本仍优先。收尾阶段只剩一步时，回答已有选择，否则结束回合，不再打牌或用药。该动作若仍引发选择或未结算，照常标记截断，不追加步数。入战前最多处理 32 次选择与 8 次导航，不消耗战斗动作，所有阶段共用超时。

内置生成器按角色分别轮换策略和自然遭遇的地图。带拾取钩子的构造场景保留 `prefer_entries`，让原版洗牌，避免约束已经变形或移除的牌。手写的 `draw_order` 仍是硬约束。拾取奖励会建立地图历史，战斗使用与房型匹配的原生坐标。
单人生成器不请求仅允许多人的 Massive Scroll，也不把它算作已覆盖。Archaic Tooth 必须有可变形的起始牌；缺少时生成器用对应角色的起始牌替换一张填充牌，不修改显式请求。
内置生成器不会给 Sozu 安排入战前新领的药水。随机初始血量至少比拾取伤害总和多 1：Fragrant Mushroom 扣 15，Precarious Shears 扣 16，两者同场时最低 32。手写请求不改血量、不删药水，实际拾取致死会在入战前报错。构造 Dusty Tome 时，无头宿主按 Darv 的流程调用原版 `SetupForPlayer`，由角色的 Rewards 随机流选牌，拾取时加入升级牌。`--diff-smoke` 检查致死边界及重置后的血量和牌组。

卡牌、受击抽牌和敌方施加的强制选择都可能暂停。按预留编号和玩家回复；不能把“必选一个”当成可跳过，或把尚未消费的回复留给后续战斗。

用 `nav_steps`、`finish_steps`、`stop_reason` 和汇总 `stop_reason_counts` 分析产出。`terminal` 表示有原生结算事件且无待选项，不代表 Lean 一致；`missing_terminal` 表示已离开可操作状态但缺结算，`max_steps` / `pending_choice` 表示截断。旧数据缺失标记为 `unknown`。对拍是否完整仍看 `MATCH`。

## 逐项证据与盲测

从仓库根执行。先构建同一版本的两个工作进程；采集与核验之间不要替换可执行文件、移动工作目录或混用其他版本的旧报告。`D` 指向可写的新目录；只提交去路径的统计与索引，不提交录像、安装文件或账号进度。

```bash
for group in directed relic-pairs relic-combat; do
  uv run python -m tools.Sts2Replay.fidelity_probes --group "$group" --out "$D/$group.jsonl"
  uv run python -m tools.Sts2Replay.batch_oracle --specs "$D/$group.jsonl" \
    --keep-traces all --workers 2 --out-dir "$D/$group"
done
uv run python -m tools.Sts2Replay.fidelity --batch "$D/directed" --pairs "$D/relic-pairs" \
  --combat-probes "$D/relic-combat" --native-probes --workers 2 \
  --out "$D/ledger.json" --matrix "$D/index.tsv"
```

`fidelity` 从原始轨迹复验，拒绝混合身份和重复轨迹。`--run` 可重复传单人报告或只含报告的目录；`--party REPORT NDJSON` 接一对联机证据；同一输入独立重采两次用 `--repeat FIRST SECOND`，不要再把这一对传给 `--run`。`--native-probes` 直接验证原版钩子或标记，不给 Lean 增加匹配数。TSV 每行一个 ID，只有一个示例定位；整个分支集和所有见证要看 JSON。只用上面三组定向输入不能重建完整发布样本。

- `party_coverage --pair REPORT NDJSON --out NEW` 可重复给 `--pair`。按席位区分出牌者、作答者、收牌者、选包与跳过。
- `mode_matrix collect --seed ABC122 --out-dir NEW` 采集单人模式。`mode_matrix audit REPORT... --out NEW` 还接受同名 `.ndjson` 陪同的多人报告。每日、自订及账号样本不填充普通难度格。
- `event_paths REPORT... --out NEW` 区分展示、锁定、选择与结算。按 `untried` 条目的原报告、步号和选项下标，运行 `event_paths REPORT --fork STEP:INDEX --fork-dir NEW_DIR --out NEW`。只有走到结算的访问才算路径；换一个条件或继续点下一页可能发现新路径。
  `claims[].picked.alternative` 表示跳过、重掷等动作，不是取得一张牌；以本次命令前的原生菜单为准。一次 `confirm_victory` 会产生零至多句对白再加一个 `PROCEED`，这些按钮要按顺序验证，但不计为玩家分支。普通事件一次选择仍只允许一条回执。

以上短名均用 `uv run python -m tools.Sts2Replay.<短名>`。独立验收分四步，不允许先试跑然后重抽：

```bash
H="$D/holdout"
uv run python -m tools.Sts2Replay.holdout --out "$H" freeze
# 各步先在目录外记录上一阶段输出的 SHA-256，再传给下一步
uv run python -m tools.Sts2Replay.holdout --out "$H" draw "$DESIGN_SHA"
uv run python -m tools.Sts2Replay.holdout --out "$H" execute "$INPUTS_SHA" --workers 4
uv run python -m tools.Sts2Replay.holdout --out "$H" verify "$RESULTS_SHA" --workers 4
```

`freeze` 默认锁定 2,000 战和 330 局的抽样方案、运行库、二进制和比较代码；`draw` 只抽一次随机数，保留完整输入。`execute` 不适应本轮结果；`verify` 重建计划并重新送检原始战斗录像与整局决策。新抽样不是原样复验；失败、截断、缺证据和无法执行都保留在原分母里。

## 档案与换版

独立战斗用 `campaign`，连续决策用 `run_campaign`。完整采集与分歧修复步骤见[采集手册](../../docs/omp_fuzz_runbook.md)和[修复手册](../../docs/omp_repair_runbook.md)。插件会在本机执行代码，先审查来源；确定性自检不提供隔离。

版本变化时保留旧档和两份行为清单。向 `version_impact DIFF.json ARCHIVE` 传入 `Sts2VersionAudit --diff --json OLD NEW` 的输出，先看受影响条目和候选见证，再用 `--execute NEW_DIR --target-manifest decompilation.json` 在目标版复验。使用 `--limit` 只可抽查，不能代替全体受影响见证。

`coverage_report.json` 顶层是原版执行覆盖，`tiers.reached` 是比较到的前缀，`tiers.verified` 截止首个分歧之前的最后一致检查点。它们表示事件所在区间的可见状态通过比较，不证明单独的 Hook 或私有状态完全等价。`status` 的 `coverage_counts` 按入库批次累计，历史未分层数据不补猜。`recheck --all-traces` 单独重算留存样本覆盖。只在同一档案内串行操作，同批 `results.jsonl` 重复入库不重复计数。修复权限、签名分组、逐样本判定与退出码见 [修复手册](../../docs/omp_repair_runbook.md)。

`tiers.trusted` 在一致前缀上再要求采集证据完整、原生结算成功。用 `uv run python -m tools.Sts2Replay.campaign audit --dir "$C"` 只读补审原批次，需保留原始请求清单。历史录像缺少必要证据时只供诊断，不自动提升可信度。

归因提交 `triage/reports/<sig_id>.json`，`repair-status` 按责任层和证据状态分流。`recheck` 只给出 `verified` 录像结论；主控审核正反例和写入路径后，才可通过 `accept-repair` 整组结案。

## 录制索引、还原与 v2 重打包 / 迁移

```bash
uv run python tools/Sts2Replay/recording.py run_example.sts2rec --index
uv run python tools/Sts2Replay/recording.py run_example.sts2rec --seek 1 --count 2
uv run python tools/Sts2Replay/recording.py export-ndjson run_example.sts2rec restored.full.ndjson [--recover]
uv run python tools/Sts2Replay/recording.py repack run_example.sts2rec repacked.sts2rec
uv run python tools/Sts2Replay/migrate_v1.py run_example.delta.ndjson.gz migrated.sts2rec [--repack]
```

原始文件不会被覆盖；输出路径只接受新文件。`repack` 与 `migrate_v1.py --repack` 生成自带 `IDX2` 尾部索引的 `BLK2` 分块归档，`migrate_v1.py` 写入后逐事件做 SHA-256 字节无损校验；v1 文件的随机访问索引缓存存放在 `.agent_works/timeline_viewer_cache/`。
