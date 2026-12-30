# 单场差分：从签名到修复验收

本手册处理 `campaign` 的**单场战斗签名**。归因可以在[只读探索](omp_fuzz_runbook.md)期间做；签发、修改和结案需要明确的修复授权。多人同时修改时再[协调写入范围](collaboration.md#只有多人同时改同一仓库时)。`natural_run` 在单场批次中只比较首战；显式启用 `continuous: true` 的整局报告走[整局回放与归档](../tools/Sts2Replay/README.md)，不能以首战通过代替整局复验。

## 1. 先决定证据能否用于修复

从仓库根目录操作，同一档案只允许一个写入者。选定实际档案后查看分流结果：

```bash
C=.agent_works/campaigns/v01150
uv run python -m tools.Sts2Replay.campaign repair-status --dir "$C"
```

| `route` | 下一步 |
| --- | --- |
| `recapture` | 查 `missing`、`quarantined`。找回原始文件，或保留原样本并按原请求另批重采；不覆盖历史录像、不补写哈希。请求非法时修正输入，作为新场景统计。 |
| `triage`、`unknown` | 按下节核对全组。证据不足或同一签名下根因混杂时列出待查证据或拆分依据。 |
| `scenario`、`oracle`、`protocol`、`timeout` | 分别查输入、原生宿主、协议恢复与比较、超时。不要为这类问题签发模型改动。 |
| `lean_review`、`design_review` | 前者复核模型归因，后者还须裁决统一原语。两者都不表示已授权写入。 |
| `closed` | 查看 `review` 和 `last_check`；后续复发须重新归因。 |

录像必须有入库时的[可信采集证据](omp_fuzz_runbook.md)，且留存文件与登记摘要一致。补审不改账本，重放通过也不能补足原始证据。没有可用录像的原版执行错误，应回到批次请求及错误记录排查。

## 2. 按状态转换归因

```bash
uv run python -m tools.Sts2Replay.campaign next-tasks --dir "${C:?}" --mode triage
```

从 `prompt_md` 取全组样本和模板。`triage/clusters/` 的代表样本只是线索。逐条核对原请求、首个错误检查点 `seq`、原版观察和 Lean 预测；需要时将 `TRACE` 设为对应的本地录像路径，用当前构建复现：

```bash
uv run python -m tools.Sts2Replay.differential "${TRACE:?}" --combat 1
```

先写清楚：**谁在何时改变哪些状态，哪些相似操作不改变它们？** 对照本地同版本 C#，检查普通执行、选择续体、批量处理和直接调用基础命令的路径，区分状态本身错误与取样时点不同。例如核对 `CardPile.AddInternal` 时，检查各入口是否通过 `addToCombatPile` 完成实际入堆；仅重排、移除或战前克隆不能一概触发入堆副作用。

在 `triage/reports/<sig_id>.json` 写一个 JSON 对象：

- 原样保留模板的 `sig_id`、`hit_count`、`revision`。填 `layer`、稳定的小写 snake_case `cause`、首个差异或错误证据 `finding`、可证伪的 `plan`。非模型层用 `scenario`、`oracle`、`protocol`、`timeout` 或 `unknown`。
- 只有 `DIVERGED` 和 `UNSUPPORTED` 可归入模型层。另填 `native`（仓库相对路径 `reference/sts2/…cs:行号`）、`transition`（触发条件、时序、写入）、`positive`（另一入口或内容）与 `negative`（不触发的反例）。
- 模型层的 `change` 和 `retain` 均为对象，键为 `Sts2Model/…lean:行号`，值为迁移或保留理由。`change` 非空，无保留入口时 `retain` 用 `{}`，两者不能重叠。

| 模型 `layer` | 选择依据 |
| --- | --- |
| `content` | 单项内容的数值或语句有误，仅一个 `Sts2Model/Content/` 写点。 |
| `shared_rule` | 已有共享入口，修正该入口并检查调用者，不在各张卡上追加特例。 |
| `lifecycle` | 阶段、回调顺序或续体恢复有误，明确保存和恢复的状态。 |
| `structural_gap` | 原版集中保证的规则在模型中依赖多处手动补写，或存在旁路。另填 `primitive`，提出能覆盖这些路径的最小统一原语，先裁决再实现。 |

重新查看 `repair-status`。`TRIAGED` 代表报告通过结构检查，不证明根因；被拒时查 `report_error`。新增样本或结案后复发时，按新模板重新核对全组，不能只改计数。

## 3. 明确授权一次修复

由负责人选定一个根因。下例中 `SIG` 为已归因的签名 ID，`MODEL` 为 `change` 对应的仓库相对文件路径，`TEST` 为获准添加见证的测试文件：

```bash
uv run python -m tools.Sts2Replay.campaign next-tasks --dir "${C:?}" --mode repair \
  --sig "${SIG:?}" --allow-file "${MODEL:?}" --allow-file "${TEST:?}"
```

- 同源签名可重复 `--sig`。各报告的 `layer`、`cause`、`native`、`primitive` 和 `new_module` 必须一致，迁移和保留清单不能冲突。签发会检查文件与行号存在，语义和入口是否完整仍需人工核对。
- 逐个 `--allow-file` 列出授权的 Lean 文件。模型文件必须恰好覆盖 `change`，测试和证明单独授权。`structural_gap` 需明确批准后加 `--approve-structure`；确需新模块时报告填 `new_module`，额外授权该文件和仅用于追加导入的 `Sts2Model.lean`。
- 签发写入 `tasks/repair/` 和账本，返回 `task_id`、`prompt_md`、`allowed_files`，不代为修改源码。文件清单不是沙箱。不要修改比较器、协议、Oracle、黄金值、已有断言、原始语料或签名账本来消除差异。发现需要越界或改动契约时，先重新审查和签发，之后重新复验。

## 4. 分开验收规则和录像

**规则验收。** 独立审查者对照原版确认全部迁移与保留入口，检查是否绕过共享原语，特别留意 RNG 消耗、实例身份和回调时序。实际运行跨入口正例和不触发的反例，核对受影响的调用方；涉及核心不变量时检查相关定理和公理依赖。记录实际状态与预期的差异，不用归因报告代替检查结果。

**录像复验。** 按项目规约构建更新后的 `sts2sim`。`recheck` 使用已有 `.lake/build/bin/sts2sim`，不构建、不启动 .NET，但会更新档案。先检查单个签名的所有样本，再复验留存语料：

```bash
uv run python -m tools.Sts2Replay.campaign recheck --dir "${C:?}" --sig "${SIG:?}"
```

```bash
uv run python -m tools.Sts2Replay.campaign recheck --dir "${C:?}" --all-traces
```

不带选择参数时只复验未关闭的可重放签名。`--all-traces` 还包含已关闭签名、原 `MATCH` 和 `INCOMPLETE` 等留存样本。每次都覆盖 `state/last_recheck.json`；全留存复验另写 `state/replayed.json` 覆盖快照，不重算历史批次。

先查逐样本 `trusted`，为 `false` 时只作诊断。再对照 `old_seq`、`new_seq` 与 `verdict`：

| 判定 | 含义 |
| --- | --- |
| `VERIFIED` | 整场匹配；若原有失败检查点，该点也必须实际比较通过。 |
| `STILL_FAILING` / `CHANGED` | 原症状仍在，或变成其他症状。不能结案。 |
| `BLOCKED` | 缺录像、读取失败、超时，或未能复验原失败位置。 |
| `PARTIAL` | 仅有未完战斗的一致前缀。 |
| `UNMASKED` | 原失败检查点已通过，但后面暴露了新的分歧。核对 `unmasked` 和新签名，重新归因。 |

退出码 1 表示存在未通过签名、回归、缺档、`CHANGED` 或 `BLOCKED`。按报告区分目标和其他历史失败。`verified` 列出本次整组可信样本通过的签名，不自动结案；已关闭签名复发或留存证据失效时，复验可重新打开它。

## 5. 整组结案

负责人确认最近一次复验为当前轮次、Oracle 身份和验证器版本的 `recheck --all-traces`。目标组必须仍与签发快照一致、全部样本可信且通过；全留存报告不得有回归、缺档、阻塞、症状变化或后续新分歧。其他已知签名仍为 `STILL_FAILING` 不等于目标失败。

将独立审查结果写入档案内一个新的本地 JSON 文件，`REVIEW` 指向该文件。填写签发的 `task_id`、独立审查者 `reviewer`、实际正反例及结果 `positive` 和 `negative`、迁移与保留入口核查 `bypass`。非 `content` 另填 `proofs`，列出定理与公理检查结果，或说明不涉及核心不变量的理由。

```bash
uv run python -m tools.Sts2Replay.campaign accept-repair --dir "${C:?}" --review "${REVIEW:?}"
```

成功后整组写为 `FIXED`。工具校验审查字段与证据绑定，不认证审查者身份，也不代替代码审查。原版文件、工作档案、录像、审查报告和构建产物不提交。
