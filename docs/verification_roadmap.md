# 验证边界与证据晋升

当前参考版本：STS2 `v0.115.0`（`5b7e59a8`）。查一条规则时先区分三个问题：Lean 在哪些前提下证明了它？原生运行实际走过哪个分支？两端是否在相同输入下给出了相同结果？三者不能互相替代。

## 选择验证入口

| 要回答的问题 | 入口 | 结论的范围 |
|---|---|---|
| 对所有满足前提的状态是否成立？ | `Sts2Proofs/`、内容目录定理，`lake build` | 纯 Lean 4.36.0 内核；以定理的假设和结论为限 |
| 具体边界是否回归？ | `lake test` | 离线确定性的单元、见证和活跃语料；不需要游戏安装 |
| 一个原生动作在哪里偏离？ | [战斗与单步差分](../tools/Sts2Replay/README.md#战斗差分) | 从录制恢复战斗与卡牌身份，按执行检查点比较；不证明进战前的路线 |
| 建局、决策和终局是否一致？ | [连续决策](../tools/Sts2Replay/README.md#连续决策差分) | 两端从同一建局输入独立前进；原生快照不能替换 Lean 中间状态 |
| 无头结果能否代表玩家实际看到的行为？ | [单人 UI 校准](../tools/Sts2Replay/README.md#单人-ui-校准) | 用真实录制的同一账号进度与选择校准；无头自洽不等于 UI 等价 |
| 如何扩大覆盖、固定反例？ | [采集手册](omp_fuzz_runbook.md)、[修复手册](omp_repair_runbook.md) | 区分独立战斗、自然局、复验和重复输入；不要把检查点相加当成样本量 |

## 黄金语料不是一张总分表

默认的 881 条活跃向量包括：

- **625 条原生 Micro**：`Sts2Tests/Data/micro_v01150.tsv`，同目录的 `micro_v01150.provenance.json` 保留导出身份。`MicroProbe` 只读核验同版原生行为。费用向量把 `HasEnoughResourcesFor` 的可支付性和一次性战斗中 `SpendResources` 的索取值分开；无法支付时，索取值不是实际扣款，也不证明出牌合法。
- **196 条 InternalContract**：模型内部契约。可用于回归，不能计作原生旁证。
- **60 条 QUEUE_SET**：队列矩阵，不由游戏引擎生成，不能与 Micro 混称原生向量。

另有只读 `v0.113.1` 历史向量 2,205 条。`lake exe sts2test --legacy` 单独诊断，不能计入默认通过数。发现差异应核对同版 C# 和原生运行，禁止用 Lean 结果覆盖黄金值。

## 原生可信边界

`Sts2CoreExtractor` 是录制 Mod 与无头宿主共享的状态提取器。宿主只读加载本机游戏程序集和配套 `GodotSharp.dll`；不改写磁盘 DLL。`NullGodot`、补丁账本和调度方案源自 [SpireNet](https://github.com/YuuLuo/spirenet) 的 `SpireHost`，许可见 [上游声明](../tools/Sts2HeadlessOracle/LICENSE.upstream-spirenet)。

- 记录游戏版本、提交、程序集哈希、补丁集合与验证器身份。原生行为替代补丁、补丁失败、网络尝试、未观察异常和健康检查失败都不能当作有效匹配。换二进制或处理脚本后，不得把旧批次当作同版本续跑。
- `TestMode.IsOn` 跳过场景树。宿主仅恢复已核对的原生分支（如商店价格 RNG 和自然战败回调）。任务调度、呈现、计时和网络不是由单机轨迹证明的。多人使用独立的原生进程和本地测试传输，校验各端同步状态，不覆盖公网时序。
- 既有四条 UI 路线：A0 铁甲战士 40、A10 静默猎手 383、A5 故障机器人 280、A5 静默猎手 800 个回放检查点。共 1,503 个检查点，包含跨幕、重进与通关；按玩家可操作边界重放是另一种计数，不能与之相加。

## 连续差分与覆盖

只有可信的原生 `OnEnded`、非放弃结局、清理完成、两端状态和可选动作一致，才记整局 `MATCH`。失败在第一处分歧停止。`DIVERGED` 是可比结果不同；`UNSUPPORTED` 是缺少可执行语义；`ORACLE_ERROR` 是原生执行或采集失败；`TRUNCATED` 是预算或输入用尽；`UNTRUSTED` 是身份、健康或证据链未通过。中断前缀即使逐步吻合也不是完整通关。

`run_coverage.py` 的 **L0** 是目录，**L1** 是有实现，**L2** 是观察到执行或效果，**L3** 是位于连续匹配前缀。**L4**（已声明分支）、**L5**（同一步联动）、**L6**（独立复现）分别细化 L3，并非逐级蕴含；重复一条路线不证明所有分支。策略只能使用当时的合法选项；显式搜索策略可以读取模型战斗状态，必须单列，不与仅用玩家可见信息的策略混报。

缩减以首差类别、路径、触发动作和前后语境为约束。保留原始失败、命令、原生轨迹和复验证据。修复后的相同前缀可晋升回归见证，不会自动成为胜局。战斗搜索只为交给独立检查器并可重放至胜利的动作序列背书；超预算、剪枝、求解失败都不是无解证明。

## 固定输入的阶段验收

先按[工具指南](../tools/Sts2Replay/README.md#连续决策差分)构建原生宿主与 `sts2sim`，确认版本和补丁账本。以下命令从仓库根执行，整局和独立战斗分开留档。初次试采可以在另一个新目录把数量分别改为 `20` 和 `100`；试采不叠加到正式样本。

```bash
mkdir -p .agent_works
D=$(mktemp -d .agent_works/acceptance.XXXXXXXX)
uv run python -m tools.Sts2Replay.run_batch --seed 20261231 --count 500 --round-size 25 \
  --workers 7 --out-dir "$D/many500" --campaign "$D/archive500"
uv run python -m tools.Sts2Replay.batch_oracle --fuzz 5000 --fuzz-seed 20261231 --natural-ratio 0.25 \
  --workers 4 --keep-traces all --out-dir "$D/battle5000"
```

- **整局**：检查 `many500/summary.json` 的 `complete`、六种状态、可信结局与分歧签名。五种策略各 100 局，覆盖六角色 × 标准 A0–A10 的 66 种组合。`MATCH` 可以是胜利，也可以是败北。另跑[标准胜线和自订 A10 双首领](../tools/Sts2Replay/README.md#连续决策差分)，不把定向搜索的战绩合并到这 500 局。
- **独立战斗**：检查 `battle5000/summary.json` 的 `trusted_status_counts` 和 `frames_matched / frames_total`。这一配置包含 1,250 次自然首战、3,750 次构造战斗。按[单场手册](omp_fuzz_runbook.md#2-采集一批并入库)入库。复验时用 `--specs "$D/battle5000/generated_specs.jsonl"` 替换生成参数，输出到新目录。
- **两批能比较什么**：相同 `plan.json` 建局项固定角色、难度、游戏和策略种子，不固定策略之后看到的局面。覆盖引导还取决于先前轮次；保留 `feedback/`。验证某次修复时，先以 `--replay` 核对原动作前缀，再单列同一策略重新探索的结果。绝不把重新探索到的另一条路径当作旧失败已经消失的依据。
## 换版时先找受影响的见证

用 `Sts2VersionAudit --inventory` 分别生成两个版本的清单，`--diff --json` 输出变化。`tools.Sts2Replay.version_impact` 按命中内容选取战斗和自然局证据，公共引擎变化扩大复验范围。执行前用目标 `decompilation.json` 绑定新源码与程序集；新报告写到新目录。未执行、受限抽样、缺少对应证据或未再次经过目标行为都不能声称整批通过。详见[版本迁移入口](handoff.md)。

旧投影可以保留复验输入，不能充当新结论。旧档的原生事件、操作顺序和合法域仍须一致；新版本的状态、搜索见证和结局必须重算。
