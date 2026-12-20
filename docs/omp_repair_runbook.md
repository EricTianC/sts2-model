# OMP 差分修复手册（v0.115.0）

本手册只用于**明确授权的修复会话**。探索会话仍按 [Fuzz 手册](omp_fuzz_runbook.md) 只读运行。主控先读 `AGENTS.md` 和 [协作规约](collaboration.md)，核对任务卡、版本与文件所有权。不要同时向同一档案写入或同时构建。原始档案、`reference/`、本地报告、构建产物均不提交。

## 1. 主控选择证据，不自动认领全部签名

```bash
C=.agent_works/campaigns/v01150
uv run python -m tools.Sts2Replay.campaign repair-status --dir "$C"
```

按 `next-tasks --mode triage` 模板在 `triage/reports/<sig_id>.json` 提交一个对象。保留 `sig_id`、`hit_count`、`revision`，填写 `layer`、`cause`（稳定的小写 snake_case 名）、`finding`（首个分歧或错误证据）与 `plan`（如何证伪）。`TRIAGED` 仅表示结构检查通过。旧 Markdown、空白、过期报告不生效；查看 `repair-status` 的 `report_error`。新增同签名样本或结案后复发须按新模板重新核对。旧版只凭重放写入的 `FIXED` 需重新审查。

`layer` 取 `content`、`shared_rule`、`lifecycle`、`structural_gap` 或 `protocol`、`oracle`、`scenario`、`timeout`、`unknown`。后五类不签发 Lean 任务。根因混杂或证据不足用 `unknown`，在 `plan` 中列出待拆样本或待查证据。不要把状态恢复或时序取样错误派给模型。

模型类还须填写 `native`（仓库相对路径 `reference/sts2/…cs:行号`）、`transition`（何时改变哪些状态）、`change` 和 `retain`（键为 `Sts2Model/…lean:行号`、值为改动或保留理由的对象，前者不能为空）、`positive`（另一入口/内容）与 `negative`（不触发情形）。`content` 限一个内容写点。缺共享原语时选 `structural_gap`，另填 `primitive` 并由主控明确加 `--approve-structure`。签发时检查源文件和行号存在；语义、旁路和入口清单是否完整仍由主控判断。

先看 `repair-status` 的 `quarantined`。未通过独立采集审计、无历史证据或留存内容发生变化时，不得派发模型修复，不凭重放结果结案。保留原样本，按相同请求重录；若请求本身非法，修生成器后按新场景统计。

一次只处理一个根因。可重复 `--sig`，但层次、根因、原版入口和共享原语必须一致，且迁移与保留清单不得冲突。`--allow-file` 中的模型文件必须恰好覆盖 `change`，测试和证明文件另行授权。只有结构裁决需要新模块时，报告另填 `new_module` 路径，并同时授权该文件与 `Sts2Model.lean`（仅追加导入）。下例仅说明格式：

```bash
uv run python -m tools.Sts2Replay.campaign next-tasks --mode repair --dir "$C" \
  --sig sig_102bb39ca2 --allow-file Sts2Model/Command/CardCmd.lean \
  --allow-file Sts2Tests/Combat.lean
```

签发会写 `tasks/repair/` 并在签名账本登记任务、报告快照和白名单，不启动 Agent、不修改模型。重新签发后必须重新复验。白名单不是 OS 沙箱；不得授权目录、通配符、汇总重排或裁判代码。

### 动手前：按状态转换归因

先用一句话写出“谁在何时改变哪些状态，哪些相似操作不改变它们”。按 C# 入口和行号列出对应的 Lean 写入点（含普通执行、续体恢复、批量与基础命令），逐项注明应迁移或保留的理由。签名只用来找证据：不同签名可能同源，同一签名也可能要拆单。

- **内容差异**：仅某项内容的数值或语句错误，留在内容层。
- **共享规则错误**：已有统一入口，修入口，检查调用者；不在卡牌或角色上加例外。
- **结构缺口**：原版一处保证不变量，Lean 却依赖多个调用者手动补同一副作用，或另有绕过入口。停止实现，先向主控提交写入清单、最小原语、保留的反例和文件边界，获裁决后按同一契约迁移。不得先分发若干独立的症状修复。

例如 `CardPile.AddInternal` 对应 `addToCombatPile`：抽牌、生成、转交、变形和战中洗牌都提交实际入堆操作；移除、仅重排与战前克隆不同。若新增一种入堆方式还要单独记得检查 `Shoot`，说明规则仍未收拢。

## 2. OMP 派发与求助

主控为 Astra 时，使用已有 `task`（DeepSeek）派发候选实现；先核对 `/agents` 实际模型。只传 `prompt_md`、本机 NixOS/项目环境限制和独占边界。Agent 必须主动阅读仓库规范和任务文件。不同根因仅在文件不相交时并行，8 GB 主机只允许一条构建或回放命令。不要为每次工具调用启动 Advisor。

子代理通过 `write agent://Main` 按需咨询主控，消息写明签名、C#/Lean 文件行号、实际错误、已尝试方案及需要裁决的具体问题。不要用 `?progress` 请求答复。主控以 `write agent://<子代理 ID>` 回应；无消息能力时子代理直接报告阻塞。越界前停手，主控重新审核并签发文件清单。涉及 RNG、Hook 顺序、实例身份或续体恢复时先确认设计；同一问题两次没有进展就升级。

主控或独立 `reviewer` 复核 C# 语义、修改范围与共享调用点。禁止把协议、Oracle、黄金值、已有断言、签名账本交给实现者修改。验收不能仅依赖子代理的自报结果。

## 3. 主控独立验收

**规则验收与录像验收分开记录。** 主控独立复核转换契约与全部入口，检查直接写入是否绕开共享原语、回调顺序变化或不必要的新抽象。至少用另一入口或另一内容验证同一规则，并检查一个不应触发的反例；涉及核心不变量时核查定理与公理依赖。`recheck` 的 `verified` 只是本次全组可信录像通过的签名，不会自动结案。

在**修复会话**内按仓库规约构建更新的 `sts2sim`，检查受影响的见证、调用方及必要的定理与公理依赖。离线复验直接使用 `.lake/build/bin/sts2sim`，不会替你构建。先核对目标签名，再检查留存录像中是否有回归：

```bash
uv run python -m tools.Sts2Replay.campaign recheck --dir "$C" --sig sig_102bb39ca2
uv run python -m tools.Sts2Replay.campaign recheck --dir "$C" --all-traces
```

默认重放未关闭的可复验签名；`--sig` 复验该签名的全部样本；`--all-traces` 还包括已关闭、原 MATCH 和 INCOMPLETE 留存样本。原版执行失败而没有录像的场景需单独调查。每次报告包含 Oracle、Lean 二进制和协议身份；`state/last_recheck.json` 只存最近一次，需留档时将标准输出重定向到独立本地文件。

- `VERIFIED`：录像整场匹配，有原分歧检查点时还须已通过该点。`trusted: false` 只供对照，不能用于验收。
- `STILL_FAILING` / `CHANGED`：原问题仍在或症状变化，不能销账。
- `BLOCKED`：未到达原失败位置、缺录像、读取失败或超时。`PARTIAL`：只有未完战斗的一致前缀。
- `UNMASKED`：原检查点通过，但后续出现新分歧；将新证据加入归因队列，不自动关闭旧签名。

退出码 1 表示仍有未通过的签名、回归、缺失或阻塞等；全库仍有历史失败时按逐样本结果对比，不能仅看退出码。`--all-traces` 的 `state/replayed.json` 是当前构建在留存语料上的覆盖快照，不重写历史批次统计。主控确认没有新回归后才能集成，之后再切回只读探索。

### 仅主控：显式结案

最后一次检查必须是当前批次、当前构建的 `recheck --all-traces`。按签发时的 `task_id` 写本地审查 JSON；`reviewer` 为独立审查者，`positive`、`negative` 写实际用例、运行结果和观察到的状态差异，`bypass` 写迁移和保留入口复核结果。非 `content` 还须在 `proofs` 写明定理与公理检查，或说明不涉及核心不变量的理由。不得照抄归因建议代替运行结果。

```bash
uv run python -m tools.Sts2Replay.campaign accept-repair --dir "$C" --review .agent_works/review.json
```

只有已签发的整组报告仍一致、全部目标样本可信且通过、无回归、缺档、阻塞、症状变化或新暴露的后续分歧，才会一起写入 `FIXED`。已知的其他签名仍失败不等于目标失败。工具校验证据绑定和审查字段，不认证操作者身份、不代替代码审查。已结案签名复现、丢失或录像被替换时，复验会撤销结案，旧报告不能直接复用。
