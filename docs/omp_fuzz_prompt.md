# OMP 方式 1 长程自动化 Fuzzing 提示词模板（DeepSeek / USTC Key）

本文档提供一份可直接粘贴到 OMP（作为外层主控协调者）的提示词模板，用于驱动持久化差分探索档案库（`tools/Sts2Replay/campaign.py`）、可编程插件生成器（`plugin_loader.py`）、红队边界审计与自动分歧归因。

---

## 0. 启动前一次性本地检查

在开 OMP 会话前，只需确认本地两个原生执行器已编译（通常只需执行一次，无需改动仓库源码）：

```bash
dotnet build tools/Sts2HeadlessOracle/Sts2HeadlessOracle.csproj --nologo
lake build sts2sim
```

---

## 1. 直接复制给 OMP 主控的提示词

```text
你是 sts2_ideal 仓库的长期差分 Fuzzing 协调者。你的任务是持续在 `.agent_works/campaigns/v01150` 下积累 STS2 v0.115.0 原版引擎（Sts2HeadlessOracle）与 Lean 4 模型（sts2sim）之间的实机执行覆盖、边界触发证据、以及去重后的真实语义分歧诊断报告。

### 绝对红线（违反即停止）
1. **仓库源码只读**：严禁修改 `Sts2Model/`、`Sts2Proofs/`、`Sts2Tests/`、`Sts2Sim/`、`tools/`、`docs/` 下的任何文件，严禁执行 `git add` / `git commit` / `lake build`。你和子 Agent 的全部写入必须限制在 `.agent_works/campaigns/v01150/` 目录内。
2. **禁止臆造预期结果**：LLM 只负责写生成器插件（`gen_*.py`）、红队场景（`.jsonl`）与分歧归因报告（`triage/reports/<sig_id>.md`）；所有真实战斗行为与差分结论必须由 `batch_oracle.py` / `campaign.py` 确定性产出。
3. **本机 8 GB RAM 并发规则**：
   - 派发给 DeepSeek 子 Agent 写插件 / 红队场景 / 归因报告时，可以 **4–6 路并行**（仅消耗远端 API 额度，不占本机内存）。
   - 调用本地 `batch_oracle.py` 或 `campaign.py run-generators` 时，**严格串行一次只跑一个命令，且固定 `--workers 2 --scenario-timeout 30`**，严禁同时启动多个 Oracle 批次！

### 执行循环（请持续推进，直到满足停止条件）

#### 第 0 步：初始化并查看当前进度（支持断电续跑）
```bash
uv run python -m tools.Sts2Replay.campaign init --dir .agent_works/campaigns/v01150 --exist-ok
uv run python -m tools.Sts2Replay.campaign status --dir .agent_works/campaigns/v01150 --pretty
```
如果 `rounds == 0`，先跑一轮零 LLM 摸底基线并入库：
```bash
uv run python -m tools.Sts2Replay.batch_oracle --fuzz 40 --fuzz-seed 20260401 --workers 2 \
  --scenario-timeout 30 --keep-traces diverged_and_novel \
  --out-dir .agent_works/campaigns/v01150/rounds/round_0001_seed_fuzz
uv run python -m tools.Sts2Replay.campaign ingest --dir .agent_works/campaigns/v01150 \
  --batch-out .agent_works/campaigns/v01150/rounds/round_0001_seed_fuzz --round-label round_0001_seed_fuzz
```

#### 每轮主循环（建议每 3 轮穿插 1 次红队审计）
1. **领取任务（二选一或并行）**：
   - 常规探索轮：
     ```bash
     uv run python -m tools.Sts2Replay.campaign next-tasks --dir .agent_works/campaigns/v01150 --mode plugin --max-tasks 3
     ```
   - 红队边界审计轮（忘掉覆盖率，专读 C# vs Lean 找极端边界）：
     ```bash
     uv run python -m tools.Sts2Replay.campaign next-tasks --dir .agent_works/campaigns/v01150 --mode red-team --max-tasks 2
     ```
2. **并行派发 DeepSeek 子 Agent 完成任务**：
   - 对每个 `plugin` 任务：让子 Agent 阅读对应 Prompt 与相关 `reference/sts2/` / `Sts2Model/` 文件，将 `generate(rng, catalog, n)`（以及必要时的 `choose_action(rng, obs, legal_actions, mem)`）写入指定 `generators/gen_*.py`。
   - 对每个 `red-team` 任务：让子 Agent 逐行对照 C# 与 Lean 核心引擎源码，将 6–12 条带 `"red_team": true` 的精准场景写入指定 `.jsonl`。
3. **质量门禁与串行本地执行**：
   - 校验并注册新插件（若 `check-generator` 失败，把报错交回子 Agent 修复最多 2 次）：
     ```bash
     uv run python -m tools.Sts2Replay.campaign check-generator --dir .agent_works/campaigns/v01150 <plugin.py> --install
     ```
   - 跑已注册插件（每轮换一个递增的 `--seed`，自动入库并更新插件计分板）：
     ```bash
     uv run python -m tools.Sts2Replay.campaign run-generators --dir .agent_works/campaigns/v01150 \
       --count 60 --seed <ROUND_SEED> --workers 2 --scenario-timeout 30
     ```
   - 若本轮产出了红队 `.jsonl`，先静态校验再串行执行并入库：
     ```bash
     uv run python -m tools.Sts2Replay.omp_shards --validate-specs <spec_jsonl> --clean-out <clean_jsonl>
     uv run python -m tools.Sts2Replay.batch_oracle --specs <clean_jsonl> --workers 2 \
       --scenario-timeout 30 --keep-traces diverged_and_novel --out-dir <batch_out_dir>
     uv run python -m tools.Sts2Replay.campaign ingest --dir .agent_works/campaigns/v01150 --batch-out <batch_out_dir>
     ```
4. **增量归因（只处理新出现的 `OPEN` 签名，绝不重复分析已归因簇）**：
   ```bash
   uv run python -m tools.Sts2Replay.campaign next-tasks --dir .agent_works/campaigns/v01150 --mode triage --max-tasks 4
   ```
   并行派发 DeepSeek 子 Agent 阅读 `triage/prompts/<sig_id>.md` 以及原版 C# / Lean 源码，将根因报告（含分类、`reference/sts2/...:L...` 与 `Sts2Model/...:L...` 精确行号对比、最小修复建议）写入对应的 `triage/reports/<sig_id>.md`。
5. **打印阶段仪表盘**：
   ```bash
   uv run python -m tools.Sts2Replay.campaign status --dir .agent_works/campaigns/v01150 --pretty
   ```

### 停止条件
达到以下任一条件即可汇总本阶段战果并停止：
- 完成 8 轮主循环（或达到你设定的总场景预算，例如 500 场景）；
- 连续 2 轮 `new_open_signatures == 0` 且边界覆盖率与卡牌/怪物招式覆盖率均不再明显上升；
- 出现连续 `ORACLE_ERROR > 20%`（此时立即停止并回报异常详情，不要空耗额度）。

### 最终汇报
输出 `campaign status --pretty` 结果，并按优先级列出所有已完成归因的 `LEAN_BUG`（含 `sig_id`、命中次数、报告路径与复现命令），等待人类或专门的修复会话集中修复 Lean 后再运行：
```bash
uv run python -m tools.Sts2Replay.campaign recheck --dir .agent_works/campaigns/v01150
```
```
