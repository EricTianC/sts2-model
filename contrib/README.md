# `contrib/` — 归档外围工具与下游示例

本目录收录非核心主库的实验工具与下游参考示例，**不参与默认核心 Lake 构建与测试**（`Sts2Model`、`Sts2Proofs`、`Sts2Tests`、`sts2sim`）。

录制解析、战斗/单步差分、最小见证、批量扫描与时间线查看器已统一迁移至 [`tools/Sts2Replay/`](../tools/Sts2Replay/README.md)。

| 目录 | 说明 |
|---|---|
| [`silent_rl/`](silent_rl/silent_rl.md) | 固定课程单人猎手 JSONL 下游示例环境（早期接口归档） |
| [`examples/`](examples/) | 原 `ModTemplates.lean`、`ReplayAnalyzerExample.lean` 模板与下游参考（早期接口归档） |
