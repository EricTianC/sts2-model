# 卡牌与模型行为覆盖现状快照

规则来源为 STS2 `v0.113.1`（`d09d48e5`）的本地反编译 C# 参考树（`reference/sts2/`）。静态目录、基础实例构造与完整可执行行为分属不同层次：

| 模型类别 | 全量静态目录 / 实例化覆盖 | 当前已建模可执行数 | 审计命令 / 位置 |
|---|---:|---:|---|
| **Cards (`CardDef`)** | **717 / 717** | **707 / 717**（基础与升级均覆盖；6 大角色卡池与 Colorless 100% 全量；Wave 1 +32；Wave 2A +24；Wave 2B +21；Wave 3 +15；Wave 4 +19；10 缺项：5 Quest + 5 KnowledgeDemon） | `lake exe sts2sim --audit-card-programs` / [Cards/Verify.lean](../Sts2Model/Content/Cards/Verify.lean) |
| **Relics** | **316**（不含辅助选择器 `VakuuCardSelector`） | 按 `Content/Relics/*` 注册 | [Catalog/Verify.lean](../Sts2Model/Catalog/Verify.lean) |
| **Powers** | **304**（不含 4 个 `Temporary*Power` 抽象基类，另含 22 临时属性） | 按 `Content/Powers/*` 注册 | [Catalog/Verify.lean](../Sts2Model/Catalog/Verify.lean) |
| **Potions** | 68（参考源码总数） | **41** 个 `PotionDef` | [Potions/Verify.lean](../Sts2Model/Content/Potions/Verify.lean) |
| **Monsters** | 122（参考源码总数） | **28** 个 `MonsterDef` | [Monsters/Verify.lean](../Sts2Model/Content/Monsters/Verify.lean) |
| **Hooks** | **154** 公开静态钩子 | 全量快照/存活管线 | [Hook/Registry.lean](../Sts2Model/Hook/Registry.lean) |

- **717 全量造牌入口**：`Sts2Model/Content/Registry.lean` 通过 `instantiateCard` 与 `lookupCardUpgrade` 统一覆盖全部 717 张卡牌；`inheritsEmptyOnPlay` 卡（`Spore Mind` 等）具备显式空程序并走完整费用与归堆逻辑，未建模卡牌（`onPlay := none`）在严格回放与 `Expedition` 中显式拒绝，绝不静默跳过。
- **版本源码行为清单与版本比对**：[model_behavior_inventory.json](model_behavior_inventory.json) 记录全部 **1,527** 个具体模型（717 卡、316 遗物、304 能力、68 药水、122 怪物）的源码文件、基类、覆盖成员与行号，由轻量化 Roslyn 工具 [tools/Sts2VersionAudit/](../tools/Sts2VersionAudit/Sts2VersionAudit.csproj) 生成与比对，仅作源码索引，不计为可执行覆盖：

```bash
dotnet build tools/Sts2VersionAudit/Sts2VersionAudit.csproj --nologo
dotnet run --no-build --project tools/Sts2VersionAudit/Sts2VersionAudit.csproj -- --inventory
dotnet run --no-build --project tools/Sts2VersionAudit/Sts2VersionAudit.csproj -- --diff old.json new.json
```
