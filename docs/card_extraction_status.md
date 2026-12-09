# 卡牌提取验收快照

规则来源为 STS2 `v0.113.1`（`d09d48e5`）的本地反编译 C#。目录、程序生成和完整出牌结算是三个不同层次。

| 范围 | 已生成出牌程序 | 提取器拒绝 |
|---|---:|---:|
| 已入库基线 `ad7c8a0` | 373 / 717 | 344 |
| 当前提交 | 410 / 717 | 307 |

当前生成表比基线 `ad7c8a0` 净增 **37** 个生成 ID，原有 373 个 ID 均保留。例如：`DAGGER_SPRAY`、`NEUTRALIZE`、`SLICE`、`FLASH_OF_STEEL`、`SPINNER`、`HYPERBEAM`。新增 ID 也包含没有专用 `OnPlay`、走原版默认流程的牌；不能把净增数当作 37 个新机制。未由提取器生成的 307 张也不等于 307 张未建模牌：执行器另有手写规则；结合手写 `OnPlay` 处理程序，`lake exe sts2sim --audit-card-programs` 报告 `589 / 717`（同时覆盖基础与升级版），另有 `128` 缺项。

307 条拒绝中，最多的三类是未支持的命令（97）、自定义卡牌钩子（57）、未支持的动态变量（49）。继续扩展时先补共享规则，再迁移牌面；不能把缺失的钩子或必需历史默认为空效果。

[源码行为索引](model_behavior_inventory.json)及独立生成入口包含全部 717 张卡，以及遗物、能力、药水和怪物，共 1,527 个具体模型；记录源码位置、基类、覆盖成员与源码指纹，仅作源码索引，不计为可执行覆盖。

```sh
dotnet run --project tools/Sts2AstExtractor/Sts2AstExtractor.csproj -- . --behavior-inventory
```

此命令只写 `docs/model_behavior_inventory.json`。[生成清单](tier2_cards.json)与[提取审计](tier2_extraction_audit.md)均已对应当前提交的 410 张生成表、共享执行器及 Lean/C# 差分校验。
