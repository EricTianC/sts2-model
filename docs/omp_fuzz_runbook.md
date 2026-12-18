# OMP 长程自动化 Fuzzing 执行手册（Agent Runbook）

本文档直接面向 OMP 主控 Agent。用户只需指示主控阅读本文件即可自动启动或断电续跑 STS2 `v0.115.0` 的长期差分探索任务，无需粘贴长提示词。

- **默认档案库目录**：`.agent_works/campaigns/v01150`（若用户指定了其他目录，以用户指定为准）
- **核心工具**：`tools/Sts2Replay/campaign.py`、`tools/Sts2Replay/batch_oracle.py`、`tools/Sts2Replay/omp_shards.py`
- **子 Agent 协作原则**：不要把大段规范复制到子 Agent 消息里；只需把 `campaign.py next-tasks` 生成的任务文件路径（`prompt_md`）传给子 Agent，让子 Agent 自行阅读任务文件、参考源码并写入指定输出路径。

---

## 1. 不可违背的红线

1. **仓库源码严格只读**：
   - 严禁修改 `Sts2Model/`、`Sts2Proofs/`、`Sts2Tests/`、`Sts2Sim/`、`tools/`、`docs/` 下的任何文件。
   - 严禁执行 `git add`、`git commit`、`git push` 或 `lake build`。
   - 主控与全部子 Agent 的写入范围严格限定在 `.agent_works/campaigns/v01150/` 内。
2. **严禁臆造预期结果**：
   - LLM 只负责编写生成器/策略插件（`generators/gen_*.py`）、红队边界场景（`tasks/red_team/specs/*.jsonl`）与分歧归因报告（`triage/reports/<sig_id>.md`）。
   - 所有真实游戏行为与差分状态必须由本地 `Sts2HeadlessOracle` + `sts2sim` 确定性产出。
3. **本机 8 GB RAM 并发规则**：
   - 派发子 Agent（调用远端 DeepSeek API 写插件、红队场景、归因报告）：允许 **4–6 路并行**。
   - 执行本地 `batch_oracle.py` 或 `campaign.py run-generators`：**严格串行，同一时刻只运行 1 个命令**，固定 `--workers 2 --scenario-timeout 30`。

---

## 2. 启动与断电续跑（每次会话先做）

先确认本地两个已构建目标存在（通常已就绪；如缺失再向用户回报，不要擅自改源码）：

```bash
uv run python -m tools.Sts2Replay.campaign init --dir .agent_works/campaigns/v01150 --exist-ok
uv run python -m tools.Sts2Replay.campaign status --dir .agent_works/campaigns/v01150 --pretty
```

- 若 `Rounds: 0`，先执行一轮零 LLM 摸底基线并入库：

```bash
uv run python -m tools.Sts2Replay.batch_oracle --fuzz 40 --fuzz-seed 20260401 --workers 2 \
  --scenario-timeout 30 --keep-traces diverged_and_novel \
  --out-dir .agent_works/campaigns/v01150/rounds/round_0001_seed_fuzz
uv run python -m tools.Sts2Replay.campaign ingest --dir .agent_works/campaigns/v01150 \
  --batch-out .agent_works/campaigns/v01150/rounds/round_0001_seed_fuzz \
  --round-label round_0001_seed_fuzz
```

---

## 3. 主循环（建议每 3 轮穿插 1 轮红队审计）

### 步骤 A：生成本轮任务文件

- **常规插件探索轮**（覆盖缺口、同钩子竞争、未触发边界标记与 `unplayed_targets` 反馈）：

```bash
uv run python -m tools.Sts2Replay.campaign next-tasks --dir .agent_works/campaigns/v01150 \
  --mode plugin --max-tasks 3
```

- **红队边界审计轮**（忘掉覆盖率，逐行对照 C# vs Lean 核心引擎挖掘极端边界）：

```bash
uv run python -m tools.Sts2Replay.campaign next-tasks --dir .agent_works/campaigns/v01150 \
  --mode red-team --max-tasks 2
```

### 步骤 B：并行派发子 Agent 完成任务

根据 `next-tasks` 输出的 JSON 中每项的 `prompt_md` 与 `expected_output`，并行派发 2–6 个子 Agent，每个子 Agent 只需一句短指令，例如：

- 插件子 Agent：`请阅读 <prompt_md>，按需查看 reference/sts2/ 与 Sts2Model/ 相关实现，将插件写入 <expected_output>；严禁修改仓库源码。`
- 红队子 Agent：`请阅读 <prompt_md>，对照文中列出的 C# 与 Lean 核心文件寻找极端边界，将场景 JSONL 写入 <expected_output>；严禁修改仓库源码。`

### 步骤 C：质量门禁与串行本地执行

1. **新插件校验并注册**（若失败，把报错交回对应子 Agent 修复，最多重试 2 次）：

```bash
uv run python -m tools.Sts2Replay.campaign check-generator --dir .agent_works/campaigns/v01150 \
  <plugin.py> --install
```

2. **串行运行已注册插件并自动入库**（每轮递增 `--seed`）：

```bash
uv run python -m tools.Sts2Replay.campaign run-generators --dir .agent_works/campaigns/v01150 \
  --count 60 --seed <ROUND_SEED> --workers 2 --scenario-timeout 30
```

3. **若本轮产出了红队 `.jsonl`，先校验再串行执行并入库**：

```bash
uv run python -m tools.Sts2Replay.omp_shards --validate-specs <spec_jsonl> --clean-out <clean_jsonl>
uv run python -m tools.Sts2Replay.batch_oracle --specs <clean_jsonl> --workers 2 \
  --scenario-timeout 30 --keep-traces diverged_and_novel --out-dir <batch_out_dir>
uv run python -m tools.Sts2Replay.campaign ingest --dir .agent_works/campaigns/v01150 \
  --batch-out <batch_out_dir>
```

### 步骤 D：增量归因（只处理 `OPEN` 签名，绝不重复消耗额度）

```bash
uv run python -m tools.Sts2Replay.campaign next-tasks --dir .agent_works/campaigns/v01150 \
  --mode triage --max-tasks 4
```

若 `tasks_created > 0`，并行派发子 Agent，每个子 Agent 同样只需一句话：

- 归因子 Agent：`请阅读 <prompt_md>，核对对应的 reference/sts2/ 与 Sts2Model/ 源码行号，将根因诊断报告写入 <expected_output>；严禁修改仓库源码。`

### 步骤 E：记录进度

```bash
uv run python -m tools.Sts2Replay.campaign status --dir .agent_works/campaigns/v01150 --pretty
```

---

## 4. 停止条件与收尾汇报

达到以下任一条件即停止循环（用户若指定了其他轮数/预算上限，以用户要求为准）：

- 完成 **8 轮** 主循环（或累计达到目标场景预算，例如 500 场景）；
- 连续 **2 轮** `new_open_signatures == 0`，且卡牌/怪物招式/边界覆盖率无明显提升；
- 单轮出现 `ORACLE_ERROR > 20%`（立即停止并汇报异常，避免空耗额度）。

结束时向用户输出：
1. `campaign status --pretty` 的完整摘要；
2. 所有已归因的 `LEAN_BUG` 清单（按 `hit_count` 排序，附 `sig_id`、`triage/reports/<sig_id>.md` 路径与复现命令）；
3. 提醒用户在后续独立修复 Lean 后执行零 `.NET` 成本复验：

```bash
uv run python -m tools.Sts2Replay.campaign recheck --dir .agent_works/campaigns/v01150
```
