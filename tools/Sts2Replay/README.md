# `Sts2Replay` — 录制解析、原生 Lean 差分与时间线查看器

统一工具包，只使用 Python 标准库（经 `uv run python ...` 运行）。支持 `Sts2StateRecorderMod` v2 的 `.sts2rec`（`sts2.rec.v2`：`FRM2` 实时流、`BLK2` 分块归档与 `IDX2` 尾部索引，自动合并 `combat_dynamic` 紧凑快照），并向后兼容 v1 的 `.full.ndjson`、`.delta.ndjson.gz` 与 `.full.ndjson.xz`。

战斗差分与单步差分需要已构建的原生 Worker：

```bash
lake build sts2sim
```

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

Worker 协议为 `sts2.replay-input.v2`。步骤使用独立的 `stepId` 与可选 `checkpointSeq`，支持多人交互、Dread 局、已建模附魔/费用修饰、纯局外遗物、暂停与逆序恢复、`GenericHookGameAction` 选牌；缺少必要字段、未知模式（如 Blitz）或未知内容会显式报错或标记 `unsupported`。

## 单步差分

```bash
uv run python tools/Sts2Replay/differential.py <file> --mode step --limit 10
```

使用 `sts2.step-input.v2` 对一个已完成的 `PlayCardAction` 边界独立出牌，输出 `match` / `mismatch` / `unsupported` / `incomplete`。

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

`headless.py` 经 JSON-lines 协议驱动 `Sts2HeadlessOracle --worker`（支持全 6 角色 Natural Run 与合法 API Constructed Scenario，含 `draw_order` / `keep_starting_relics` / 选牌暂停恢复），导出原生 `sts2_ideal.recorder.v2`（`.sts2rec`）后直接交给 `differential.py` 与 `lake exe sts2sim --worker` 执行差分。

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

## 持久化长程 Fuzzing 档案库与可编程插件（`campaign.py` + `plugin_loader.py`）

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

# 6. 修复 Lean 模型后零 .NET Oracle 成本复验全部缓存分歧录像（自动将已修签标为 FIXED，并暴露下游新分歧）
uv run python -m tools.Sts2Replay.campaign recheck --dir .agent_works/campaigns/v01150

# 7. 查看档案库紧凑仪表盘
uv run python -m tools.Sts2Replay.campaign status --dir .agent_works/campaigns/v01150 --pretty
```

`batch_oracle.py` 同时支持 2 种确定性内置续玩策略（`basic_combat` / `seeded_random`）与插件自定义的 `choose_action(rng, obs, legal_actions, mem)`、`--scenario-timeout` 单场景超时熔断与重启，以及 15 项显式边界状态标记 + 怪物招式 + 遗物计数变化 + `unplayed_targets` 反馈。可直接交由 OMP 主控 Agent 阅读执行的运行手册见 [`docs/omp_fuzz_runbook.md`](../../docs/omp_fuzz_runbook.md)。

## 录制索引、还原与 v2 重打包 / 迁移

```bash
uv run python tools/Sts2Replay/recording.py run_example.sts2rec --index
uv run python tools/Sts2Replay/recording.py run_example.sts2rec --seek 1 --count 2
uv run python tools/Sts2Replay/recording.py export-ndjson run_example.sts2rec restored.full.ndjson [--recover]
uv run python tools/Sts2Replay/recording.py repack run_example.sts2rec repacked.sts2rec
uv run python tools/Sts2Replay/migrate_v1.py run_example.delta.ndjson.gz migrated.sts2rec [--repack]
```

原始文件不会被覆盖；输出路径只接受新文件。`repack` 与 `migrate_v1.py --repack` 生成自带 `IDX2` 尾部索引的 `BLK2` 分块归档，`migrate_v1.py` 写入后逐事件做 SHA-256 字节无损校验；v1 文件的随机访问索引缓存存放在 `.agent_works/timeline_viewer_cache/`。
