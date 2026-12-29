# 单场战斗差分探索手册

用 `batch_oracle` 采集原版录像、与 Lean 对拍，用 `campaign` 保存批次和归因。先选对证据范围：

| 要检验什么 | 入口与边界 |
| --- | --- |
| 指定构筑、抽牌顺序或遭遇下的战斗 | `constructed_combat`。构造成功不证明该局面能在自然流程中到达。 |
| 从新局走到首战 | 单场 `ScenarioSpec` 的 `natural_run`。入战前自动导航，差分只比较第一场战斗；`--natural-ratio` 只调整此类样本的比例。 |
| 跨房间、奖励、商店、换幕或整局决策 | 见 [回放与整局工具](../tools/Sts2Replay/README.md)。原生 `reset` 仅在 `natural_run` 显式设置 `continuous: true` 时开启连续模式，不接受构筑或 `act1` 覆盖。单场执行器不转发这个开关。整局用 `run_differential`、`run_campaign`，可共用版本锁，`whole_runs/` 证据与单场账本分开。 |

## 1. 打开或恢复档案

在仓库根目录操作。探索只写指定的本地档案，不改源码、裁判、参考文件或原始录像，不构建、不提交。先按[工具说明](../tools/Sts2Replay/README.md)准备匹配的原版数据、已构建的 `Sts2HeadlessOracle` 和 `.lake/build/bin/sts2sim`。同一档案只允许一个写入者，批次串行；每个 worker 各占用一个原版进程和一个 Lean 进程。

```bash
C=.agent_works/campaigns/v01150
uv run python -m tools.Sts2Replay.campaign init --dir "$C" --exist-ok &&
  uv run python -m tools.Sts2Replay.campaign status --dir "$C" --pretty
```

`init` 会启动原版宿主。核对 `game_version`、`game_commit` 与目标版本；续用时工具校验游戏版本、程序集 SHA-256 与补丁清单哈希。身份不符时查明环境或另建档案，不跳过校验。非默认游戏目录可在 `init`、`batch_oracle` 和 `run-generators` 上指定同一 `--data-dir`。

中断后先恢复账本，再决定是否重跑。`status` 可能完成挂起的入库并同步归因报告。已有完整 `summary.json`、`results.jsonl` 和对应留存文件时，直接对原批次重试下节的 `ingest`；相同 `results.jsonl` 按内容去重。批次不完整时保留现场，另选新目录。不要把原始批次当缓存清掉，补审还要读其中的请求。

## 2. 采集一批并入库

以下为小批次示例。沿用上面的 `C`，每批换新目录和种子。`mkdir` 失败时不要覆盖已有批次。

```bash
B="${C:?}/rounds/seed_041"
mkdir "$B" &&
  uv run python -m tools.Sts2Replay.batch_oracle --fuzz 8 --fuzz-seed 41 \
    --workers 1 --scenario-timeout 30 --keep-traces diverged_and_novel --out-dir "$B"
```

先看 `summary.json`，再按 `id` 查 `results.jsonl`。`batch_oracle` 遇到 `INVALID` 证据、`ORACLE_ERROR` 或 `LEAN_TIMEOUT` 可在写完报告后返回 1；返回 0 也可能有分歧或非法输入。核对版本、场景数和异常原因，保留失败记录，不手工删行。

```bash
uv run python -m tools.Sts2Replay.campaign ingest --dir "${C:?}" --batch-out "${B:?}"
```

`--keep-traces` 控制批次留存；入库还会筛选进 `corpus/traces/` 的录像。即使批次选 `all`，之后复验留存语料也不等于重放所有历史请求。

## 3. 先看采集证据，再读差分

**可信整场匹配**看批次 `trusted_status_counts.MATCH` 或档案 `status` 的 `totals.trusted_match`，不是原始 `MATCH` 或帧匹配率。`TRUSTED` 要求 v2 审计的 `trusted` 为真、三项检查均通过，且 `stop_reason` 为 `terminal`。

| `audit` 维度 | 通过条件与异常排查 |
| --- | --- |
| `scenario: SATISFIED` | 角色、种子、进阶和请求的构造实际兑现。核对拾取前的牌组与重排后的抽牌顺序，不把偏好当成已出牌证据。 |
| `oracle: VALID` | 核对补丁与提取器健康、选择预留与回复、自动完成凭据、奖励结算和终局健康计数。游戏报错、未观察任务异常、网络尝试、跨线程续体、丢失的延迟调用或非许可的 Godot 调用都要排查。 |
| `recording: COMPLETE` | 查事件顺序、完整快照、实例身份、RNG 与原生 `combat_ended`。不能凭零血量、胜利提示或退出动作循环补终帧。 |

- `evidence_counts` 的 `INVALID` 查逐行 `audit.issues`，`UNKNOWN` 表示证据不足，`NO_TRACE` 先查留存策略、请求和执行错误。对原档运行 `uv run python -m tools.Sts2Replay.campaign audit --dir "${C:?}"` 可只读补审，不调用 Lean，不回填历史结论。证据仍不足时重采。
- `stop_reason_counts` 解释采集停止原因，不判定差分。`missing_terminal` 查原生结算与录制，`pending_choice` 查暂停点，`max_steps` 查战斗动作预算。`explore_steps` 在预算内给收尾让步，显式脚本优先；收尾不额外加步。
- `INVALID_SCENARIO` 修输入；`ORACLE_ERROR` 查请求和宿主；`LEAN_TIMEOUT` 查 Lean worker。`DIVERGED` 从首个不同检查点查起；`UNSUPPORTED` 核对不支持的步骤或协议；`INCOMPLETE` 不算整场通过。

去掉 `status` 的 `--pretty` 可看 `coverage_counts`：`oracle` 为原版观察，`reached` 为比较到的前缀，`verified` 为首个差异前的一致前缀，`trusted` 只取可信采集的一致前缀。它们是入库累计值，`replayed` 是另行复验的留存快照。前缀通过只说明已比较的可见状态一致，不证明每个钩子、私有状态或 UI 行为等价。

## 4. 针对缺口追加样本

优先用内置生成器或纯数据场景。`campaign next-tasks` 输出任务说明 `prompt_md` 和交付路径 `expected_output`，不会自行执行任务。先确认路径属于当前档案且不会覆盖仍需使用的输入。

```bash
uv run python -m tools.Sts2Replay.campaign next-tasks --dir "${C:?}" --mode red-team --max-tasks 1
```

**定向场景。** 对照 C# 与 Lean 设计边界条件，只写 `ScenarioSpec` JSONL，不写预期状态。将 `S` 设为任务交付文件，`V` 设为档案内全新的清洗输出文件：

```bash
uv run python -m tools.Sts2Replay.omp_shards --validate-specs "${S:?}" --clean-out "${V:?}"
```

即使有错误也可能写出合法子集。核对 `invalid_count` 为零、`valid_count` 非零且与计划相符，并检查清洗后的策略。对外来场景仅允许内置 `basic_combat`、`seeded_random` 或省略策略。将第 2 节的 `--fuzz 8 --fuzz-seed 41` 换为 `--specs "${V:?}"`，在新目录采集并入库。

**可选 Python 插件。** 仅在需要自定义生成器或续玩策略时将任务模式换为 `plugin`。任务会参考可信前缀缺口、同钩子竞争和 `unplayed_targets`。插件只用传入的 RNG，不读写外部状态，不访问网络或启动进程。

1. **先人工审查源码、导入和策略路径。** `check-generator` 即使不加 `--install` 也会导入并执行 Python，没有沙箱。JSON 中的 `policy.mode=plugin` 也能让 worker 导入 `policy.plugin` 指向的文件；静态校验、注册哈希和超时都不是安全边界。不得直接运行未经审查的插件或照抄任务中的注册命令。
2. 对已批准的文件使用 `campaign check-generator --dir "$C" "$P" --install`（`P` 为插件路径）。检查覆盖接口、同种子两次 `generate` 的输出和样本合法性，不保证 `choose_action` 确定性。变更后重新审查和注册。
3. 用 `campaign run-generators --dir "$C" --gen "$G" --count 8 --seed 42 --workers 1 --scenario-timeout 30` 指定已审查的注册名 `G`。两条命令的 `campaign` 均指 `uv run python -m tools.Sts2Replay.campaign`。省略 `--gen` 会在启用的插件中分配预算。该命令自动入库，非零退出也先查 `ingested`、`generator_errors` 和逐行 `plugin_errors`、`plugin_fallbacks`，不要盲目再跑。

## 5. 交接首个分歧

```bash
uv run python -m tools.Sts2Replay.campaign next-tasks --dir "${C:?}" --mode triage
uv run python -m tools.Sts2Replay.campaign repair-status --dir "${C:?}"
```

按[修复手册](omp_repair_runbook.md)核对整组样本、填写任务模板，再查 `route` 和 `report_error`。交接档案、批次、身份、可信匹配和停录原因，附候选签名、首个分歧、录像路径和待补采项。归因只是假设；没有新增签名不等于已覆盖。探索不签发修复、不改模型、不结案。
