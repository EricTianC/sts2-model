# `Sts2TimelineViewer` — 时间线历史检视器与 `Sts2Model` (Lean 4) 语义回放压缩器

本工具为轨道 B（Track B）的独立验证与可视化工作台，**零侵入**现有 `Sts2Model/`、`Sts2Sim/` 与 `DiffTest/` 主线代码，纯 Python 标准库实现。

它针对轨道 A (`Sts2StateRecorderMod`) 产出的全量状态录制文件 (`*.full.ndjson`) 完成两项核心任务：
1. **基于 `Sts2Model` (Lean 4) 的无损语义剥离与预测残差压缩** ([`lean_compressor.py`](./lean_compressor.py))
2. **交互式时间线历史检视器 (Timeline-Style History Viewer)** ([`server.py`](./server.py) + [`index.html`](./index.html))

---

## 1. `Sts2Model` (Lean 4) 三层无损剥离与推演压缩机制

全量 `*.full.ndjson` 在每次事件后都会完整序列化 `run_state` 与 `combat_state`（单场 7 战局可达 90~450 MB）。[`lean_compressor.py`](./lean_compressor.py) 直接读取本仓库的 Lean 4 模型目录与确定性状态转移律，按三层剥离冗余并逐帧执行 **100% 无损往返断言 (`reconstructed == actual`)**：

| 层级 | `Sts2Model` 形式化依据 | 剥离内容与还原方式 |
|---|---|---|
| **Layer 1: 静态目录剥离 (Catalog Projection)** | `Sts2Model/Catalog/{Cards,Relics,Powers}.lean` (717 卡 / 316 遗物 / 304 能力) + `docs/tier2_cards.json` (373/408 卡牌程序) | 剥离每个快照中重复出现的卡牌/遗物/能力静态字段 (`type`, `rarity`, `target_type`, `max_upgrade`, 默认 `base_cost`, `power_type`, `stack_type`)，仅保留动态运行时字段 (`combat_card_index`, `cost` 偏离值, `upgrade`, `affliction`, `enchantment`, `internal_data`)。 |
| **Layer 2: 局级/战局级分层 (Run vs Combat Lift)** | `Sts2Model/Model/State.lean` (`RunState` vs `CombatState`) | 战斗内完全剥离占单行 ~62% 体积的 `run_state`（`master_deck`, `relic_grab_bag`, `run_rng_set`），仅在跨房间或局状态发生实质变更时写入 `run_snapshots` 引用。 |
| **Layer 3: 确定性步进推演与零字节残差 ($\hat{S}_t = \text{step}(S_{t-1}, e_t)$)** | `Sts2Model/Combat/`、`Command/`、`Mechanics/` 转移规则 | 每场战斗仅在 `combat_step_idx == 0` 记录 1 个瘦身关键帧 $S_0$；后续步由上一帧 $S_{t-1}$ 与事件 $e_t$ 推演预测状态 $\hat{S}_t$：<br>• **`🟢 lean_exact (0 Bytes)`**：当 $\hat{S}_t == S_t$ 时，**状态落盘为 0 字节**；<br>• **`🟡 lean_residual`**：仅当存在 RNG 新抽牌、怪物复杂意图迁移或未纳入的钩子副作用时，才存储最小树状残差 $\Delta_t = S_t \ominus \hat{S}_t$。 |

### 实测真实录制压缩率（`reference/state_recordings/`）

| 录制文件 | 模式 / 阵容 | 事件步数 | 原始 `.full.ndjson` | Lean Slim JSON | Slim + Gzip | 战斗状态剥离率 | `🟢 0-Byte` 精确推演步占比 | 无损还原校验 |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| `run_20261120_102944_05MF1ERX5VEU` | 1P `FOOL` (7 场战斗) | 2,345 | 94.35 MB | **0.895 MB (105.4x)** | **59.4 KB (1589x)** | **99.22%** | **80.9%** (`1749/2162`) | ✓ `2162/2162` (0 误差) |
| `run_20261120_113309_LFVM50GFDMNL` | 1P `SILENT` (7 场战斗) | 3,844 | 183.39 MB | **1.329 MB (138.0x)** | **87.4 KB (2097x)** | **99.45%** | **85.1%** (`3149/3702`) | ✓ `3702/3702` (0 误差) |
| `run_20261121_090614_YVCGV4961L2B` | 3P `FOOL+IRONCLAD+SILENT` | 633 | 52.70 MB | **0.292 MB (180.5x)** | **17.7 KB (2970x)** | **99.68%** | **84.7%** (`505/596`) | ✓ `596/596` (0 误差) |

---

## 2. 使用说明

### 启动交互式 Timeline History Viewer 网页

```bash
uv run python tools/Sts2TimelineViewer/server.py --port 8765
```

随后在浏览器打开 `http://127.0.0.1:8765`：
- **顶部录制与战斗切换**：自动扫描 `reference/state_recordings/` 与 Steam 游戏目录下的 `state_recordings/`，编译缓存保存在 `.agent_works/timeline_viewer_cache/`。
- **双色时间线轨道 (Timeline Scrubber)**：
  - 绿色块 (`🟢 0 B`)：完全由 `Sts2Model` 从上一帧 0 字节推演还原；
  - 黄色块 (`🟡 Δ B`)：带最小残差补丁的步骤（支持按 `R` 键或点击 **“跳至下一残差 🟡”** 一键定位模型与实机的差异点）；
  - 支持方向键 `←` / `→` 单步微调、`Space` 自动播放。
- **多人视角切换 (`switchViewer`) 与 5 大牌堆检视**：在 3P 联机录制中可随时切换 `P1 / P2 / P3` 标签，实时查看该玩家的 `Hand / Play / Draw / Discard / Exhaust` 5 大牌堆、能量、星辰、充能球、愚者箭矢与遗物计数。
- **右侧 Lean 4 还原审计面板**：展示当前步应用的 `Sts2Model` 形式化规则、64-bit `FNV-1a` 校验和、最小残差 $\Delta_t$ JSON 以及并发 `ActionQueueSet` 队列快照。

### 命令行单独运行压缩与无损往返校验

```bash
uv run python tools/Sts2TimelineViewer/lean_compressor.py \
  reference/state_recordings/run_20261121_090614_YVCGV4961L2B.full.ndjson \
  --out .agent_works/slim_bundle.json
```
