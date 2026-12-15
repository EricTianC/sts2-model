# `Sts2Replay` — 录制解析、原生 Lean 差分与时间线查看器

统一工具包，只使用 Python 标准库（经 `uv run python ...` 运行）。当前读取 `Sts2StateRecorderMod` v1 的 `.full.ndjson`、`.delta.ndjson.gz` 与 `.full.ndjson.xz`；`sts2.rec.v2` 将在后续版本加入。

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

## 录制索引与还原

```bash
uv run python tools/Sts2Replay/recording.py run_example.delta.ndjson.gz --index
uv run python tools/Sts2Replay/recording.py run_example.delta.ndjson.gz --seek 1 --count 2
uv run python tools/Sts2Replay/recording.py run_example.delta.ndjson.gz --out restored.full.ndjson
```

原始文件不会被覆盖；`--out` 只接受新路径。索引缓存存放在 `.agent_works/timeline_viewer_cache/`。
