# `Sts2Replay` — 录制解析、原生 Lean 差分与时间线查看器

统一工具包，只使用 Python 标准库（经 `uv run python ...` 运行）。支持 `Sts2StateRecorderMod` v2 的 `.sts2rec`（`sts2.rec.v2`：`FRM2` 实时流、`BLK2` 分块归档与 `IDX2` 尾部索引，自动合并 `combat_dynamic` 紧凑快照），并向后兼容 v1 的 `.full.ndjson`、`.delta.ndjson.gz` 与 `.full.ndjson.xz`。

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

Worker 协议为 `sts2.replay-input.v4`。步骤使用独立的 `stepId` 与可选 `checkpointSeq`，支持多人交互、Dread 局、已建模附魔/费用修饰、纯局外遗物、暂停与逆序恢复、`GenericHookGameAction` 选牌；缺少必要字段、未知模式、未建模的每日修饰符或未知内容会显式报错或标记 `unsupported`。 单战与单步输入的 `gameMode` 取 `Standard`、`Dread`、`Blitz`、`Daily`，与 `ascensionLevel` 一同校验。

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

遗物的显示计数、激活状态和是否耗尽分别比较。例如石制日历第七回合隐藏数字但仍激活，回合末触发后恢复普通状态；Wuppy 生命耗尽时为 `Disabled`，不等于 `is_used_up`。跨战计数的遗物（如钢笔尖）可在胜利后保持激活。情绪晶片的指示只在实际收到未格挡伤害的回调后亮起，不等同于下一回合触发球效果的历史条件。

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

`inputs`（`sts2.run-input.v2`） 只含起始种子、角色、难度、账号进度、玩家动作及检查点位置。Lean 自行生成遭遇、洗牌顺序、事件、商店货架与价格、宝箱遗物和战后奖励，不从下一场快照恢复。`frames` 按录像顺序对照这些结果、战斗动作、永久牌组、生命、金币、遗物、药水及随机流。选项回调早于实际生效，事件结果在下一次选择或地图投票时对照。排查先看 `first_divergence.seq` 和 `differences`；后续推演失败仍保留已生成的帧。

商店检查点是库存生成后、进房遗物触发前的状态。满栏药水可以稍后重试；因遗物禁止入栏时，奖励已结清。取消锻造仍占用选择编号。以上结果由 Lean 模型决定，录制只提交选择和观察时点。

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

`uv run python -m tools.Sts2Replay.headless --calibrate-recordings reference/state_recordings --calibration-combats 1`

按原始种子、角色和进阶启动独立自然局。从开局 `canonical_serializable_run.players[0].unlock_state` 读取全解锁老档的纪元、已见遭遇、历史局数与累计 Wongo 点数；不注入生成的幕、房间、战斗结果或 RNG 状态。仅恢复玩家 `UnlockState`，并非复制整个用户档案。缺少开局证据或共同事件不是完整快照时不认证。校准用 `ui_unlock_state` 只适用于不指定首幕的自然局；带此输入的导出不能作为普通 Campaign 场景的可信样本。

依录制的事件选择、地图投票、卡牌网络编号、目标、药水槽、回合与选牌结果驱动原生 worker。投票和移动均走原生队列，直接比较动作号、顺序和暂停状态。仅比较同一程序集下的共同事件帧；检查实例 ID 一一对应、校验游标和补丁账本；不比较进程私有摘要、封装层 FNV 和存档副本。TestMode 跳过 UI 校验器；ScrollBoxes 固定选第一包，GodotTimerTask 使用墙钟而非场景计时器，均不代表 UI 等价。

`frames_matched` 和 `first_divergence` 始终按严格比较统计。`presentation` 分列意图动画缓存、卡牌 `CalculatedDamage.preview` 和攻击历史显示文本的差异次数及两端首例；`presentation_only_frames` 只计没有其他差异的帧。`first_unexplained_divergence` 继续查找同帧及后续帧中的其他差异，包括实际伤害、动作队列和 RNG。即使只剩展示差异，仍为 `diverged`，命令退出非零。

只收原始 RecorderMod 录屏，不收无头导出。无单人样本为 `unknown`；不支持的奖励操作、证据不全或差异都不能判通过。默认比较整份录屏；`--calibration-combats N` 明确限定到第 N 次 combat_ended（含），不是整局通过。跨战领取、重掷、跳过奖励若无等价 worker 输入，报告 `unsupported` 并保留已完成前缀。

录制要求：v0.115.0 / 5b7e59a8，仅启用当前 RecorderMod，`STS2_RECORDER_SNAPSHOT_MODE=full`、默认 v2 压缩；单人 Standard、无修改器、全解锁老档、新开局、推荐 A0。能设种子且仍为 Standard 时用 `AUDIT001`，否则保留游戏生成种子。首份 Silent 打 Survivor 手选弃牌；再录 Defect 充能/激发、Fool 射箭/回收、Necrobinder 召唤、Regent 星费、Ironclad 连续两战。可选补网格空选与多选、败北、药水。不要裁剪或从存档中途继续，正常结束录制后提交原始 `.sts2rec`；不必手删首战后事件。

## 批量实机记录生成、结构化 Fuzzing 与 OMP DeepSeek 协作（Tier 4–5）

采用**确定性执行器 + LLM 只产场景与归因**的 Harness-Agnostic 架构：

```bash
# 1. 零 LLM 多进程确定性结构化 Fuzzer（自动产出 summary.json、coverage_report.json 与去重分歧）
uv run python -m tools.Sts2Replay.batch_oracle --fuzz 200 --fuzz-seed 20260401 --workers 2 \
  --keep-traces diverged_and_novel --out-dir .agent_works/fuzz_run_01

# 2. 按覆盖缺口切分 OMP DeepSeek 任务分片（每片 15 条目，自带 C#/Lean 文件线索与 Prompt）
uv run python -m tools.Sts2Replay.omp_shards --make-shards --kind cards \
  --coverage .agent_works/fuzz_run_01/coverage_report.json --shard-size 15 \
  --out-dir .agent_works/omp_cards_wave1

# 3. 静态校验 DeepSeek 生成的 ScenarioSpec（拦截杜撰 ID / 非法 draw_order）
uv run python -m tools.Sts2Replay.omp_shards --validate-specs .agent_works/omp_cards_wave1/specs \
  --clean-out .agent_works/omp_cards_wave1/validated_specs.jsonl

# 4. 多进程执行校验后的 ScenarioSpec 并与 Lean 差分对拍
uv run python -m tools.Sts2Replay.batch_oracle --specs .agent_works/omp_cards_wave1/validated_specs.jsonl \
  --workers 2 --keep-traces diverged_and_novel --out-dir .agent_works/omp_cards_wave1/batch_out

# 5. 将分歧按签名聚类，生成给 OMP DeepSeek 批量定位根因的诊断包
uv run python -m tools.Sts2Replay.omp_shards --triage-divergences .agent_works/omp_cards_wave1/batch_out \
  --out-dir .agent_works/omp_cards_wave1/triage
```

每个并发 worker 进程内常驻 1 个 `Sts2HeadlessOracle --worker` 与 1 个 `sts2sim --worker`，免除单场景重启开销；`--keep-traces` 支持 `diverged`（默认省空间）、`diverged_and_novel`（保留分歧与新增覆盖度样本）及 `all`。

`MAD_SCIENCE` 由 `TINKER_TIME` 事件配置。`deck` 和 `draw_order` 按实例指定，例如 `{"entry":"MAD_SCIENCE","upgraded":true,"tinker_time_rider":"WISDOM"}`。附加效果唯一确定牌型：攻击 `SAPPING/VIOLENCE/CHOKING`，技能 `ENERGIZED/WISDOM/CHAOS`，能力 `EXPERTISE/CURIOUS/IMPROVEMENT`。不能用裸卡名或预览用的 `NONE`。回放读取实录属性，不从场景请求推断缺失的牌型。

历史录像若牌型和附加效果均为 `None`，即使整场没打出该牌，回放也会拒绝。重新审计会分别报告录像配置和请求错误，不覆盖历史批次的可信标记。

`results.jsonl` 的 `status` 是原始差分结果，`audit` 独立报告请求兑现、原生执行和录像完整性。构造牌组在领取遗物前检查，强制抽牌顺序在实际重排后检查；选择按预留编号和实际范围验证。原生测试模式自动选包须有完成凭据。即使 MATCH，任何未通过审计的录像也会保留供排查，且不计入 `trusted_status_counts`。该审计仅涵盖所记录的边界，不证明无头宿主与 UI 完全等价。

`max_steps` 是整场战斗的动作上限，`explore_steps` 是其中使用探索策略的步数（`0..max_steps`）。内置 fuzz 默认探索 12 步，插件默认取 12 与总步数一半向上取整的较小值，手写场景默认保持原策略。之后按合法动作收尾，每回合最多出三张牌，优先攻击低血量目标；显式脚本仍优先。收尾阶段只剩一步时，回答已有选择，否则结束回合，不再打牌或用药。该动作若仍引发选择或未结算，照常标记截断，不追加步数。入战前最多处理 32 次选择与 8 次导航，不消耗战斗动作，所有阶段共用超时。

内置生成器按角色分别轮换策略和自然遭遇的地图。带拾取钩子的构造场景保留 `prefer_entries`，让原版洗牌，避免约束已经变形或移除的牌。手写的 `draw_order` 仍是硬约束。拾取奖励会建立地图历史，战斗使用与房型匹配的原生坐标。
单人生成器不请求仅允许多人的 Massive Scroll，也不把它算作已覆盖。Archaic Tooth 必须有可变形的起始牌；缺少时生成器用对应角色的起始牌替换一张填充牌，不修改显式请求。
内置生成器不会给 Sozu 安排入战前新领的药水。随机初始血量至少比拾取伤害总和多 1：Fragrant Mushroom 扣 15，Precarious Shears 扣 16，两者同场时最低 32。手写请求不改血量、不删药水，实际拾取致死会在入战前报错。构造 Dusty Tome 时，无头宿主按 Darv 的流程调用原版 `SetupForPlayer`，由角色的 Rewards 随机流选牌，拾取时加入升级牌。`--diff-smoke` 检查致死边界及重置后的血量和牌组。

回放区分需要暂停动作的 `answer` 和在敌方动作内完成的阻塞选择。后者放在同一 `advance_turn` 的 `choices`，按玩家和预留编号消费。必选项的跳过、错误编号和剩余输入都不是成功回放。

用 `nav_steps`、`finish_steps`、`stop_reason` 和汇总 `stop_reason_counts` 分析产出。`terminal` 表示有原生结算事件且无待选项，不代表 Lean 一致；`missing_terminal` 表示已离开可操作状态但缺结算，`max_steps` / `pending_choice` 表示截断。旧数据缺失标记为 `unknown`。对拍是否完整仍看 `MATCH`。

## 持久化长程 Fuzzing 档案库与可编程插件（`campaign.py` + `plugin_loader.py`）

`scenario_spec`、`scenario_fuzz`、`scenario_policy`、`scenario_execution` 分管规格、生成、续玩与执行。批次以 `batch_worker` 为子进程入口，`batch_coverage`、`batch_evidence`、`batch_report` 分别处理覆盖、证据和报告。持久化工作由 `campaign_store`、`campaign_ingest`、`campaign_generators`、`campaign_tasks` 和 `campaign_recheck` 处理；CLI 仍从 `batch_oracle` 和 `campaign` 启动。

用于跨多轮、跨会话（含 OMP 方式 1 + DeepSeek 夜间长跑）持续积累实机验证资产，并将目录锁定到 `game_version + assembly_sha256 + patch_ledger_hash`：

```bash
# 1. 初始化版本锁定的持久化档案库（支持 --exist-ok 断电续跑）
uv run python -m tools.Sts2Replay.campaign init --dir .agent_works/campaigns/v01150 --exist-ok

# 2. 校验并注册 LLM 编写的生成+续玩策略插件（接口校验 + 2x 确定性自检 + 样本合法性校验，无 AST 沙箱限制）
uv run python -m tools.Sts2Replay.campaign check-generator --dir .agent_works/campaigns/v01150 \
  .agent_works/campaigns/v01150/generators/gen_example.py --install

# 3. 按权重调度已注册插件跑真实 Oracle + Lean 差分，并自动入库更新计分板
uv run python -m tools.Sts2Replay.campaign run-generators --dir .agent_works/campaigns/v01150 \
  --count 60 --seed 20260402 --workers 2 --scenario-timeout 30

# 4. 将任意 batch_oracle 输出入库（实时过滤冗余 MATCH 录像，仅留分歧/新颖/红队录像）
uv run python -m tools.Sts2Replay.campaign ingest --dir .agent_works/campaigns/v01150 \
  --batch-out .agent_works/fuzz_run_01

# 5. 生成下一批给 OMP DeepSeek 的任务 Prompt（支持 plugin / red-team / triage 三种模式）
uv run python -m tools.Sts2Replay.campaign next-tasks --dir .agent_works/campaigns/v01150 --mode plugin --max-tasks 3
uv run python -m tools.Sts2Replay.campaign next-tasks --dir .agent_works/campaigns/v01150 --mode red-team --max-tasks 2
uv run python -m tools.Sts2Replay.campaign next-tasks --dir .agent_works/campaigns/v01150 --mode triage --max-tasks 4

# 6. 查看修复证据，再用当前构建复验未关闭签名的所有样本（不启动 .NET）
uv run python -m tools.Sts2Replay.campaign repair-status --dir .agent_works/campaigns/v01150
uv run python -m tools.Sts2Replay.campaign recheck --dir .agent_works/campaigns/v01150

# 7. 查看档案库紧凑仪表盘
uv run python -m tools.Sts2Replay.campaign status --dir .agent_works/campaigns/v01150 --pretty
```

`batch_oracle.py` 同时支持 2 种确定性内置续玩策略（`basic_combat` / `seeded_random`）与插件自定义的 `choose_action(rng, obs, legal_actions, mem)`、`--scenario-timeout` 单场景超时熔断与重启，以及 15 项显式边界状态标记 + 怪物招式 + 遗物计数变化 + `unplayed_targets` 反馈。可直接交由 OMP 主控 Agent 阅读执行的运行手册见 [`docs/omp_fuzz_runbook.md`](../../docs/omp_fuzz_runbook.md)。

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
