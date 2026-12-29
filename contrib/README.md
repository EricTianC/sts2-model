# Lean 下游示例

从 [Mod 指南](../docs/modder_guide.md) 的三条命令开始。两个文件独立运行，不属于默认 Lake 构建或 `lake test`；主库不导入 `contrib/`。

- [ModTemplates.lean](examples/ModTemplates.lean)：给原版环境加能力、遗物和双资源攻击牌，检查支付、升级、拒绝与注册顺序。包含局部定理和可执行场景。
- [ReplayAnalyzerExample.lean](examples/ReplayAnalyzerExample.lean)：估算易伤提前的收益，分叉重放，再按深度搜索出牌顺序。输出来自合成战斗，不是原版录制。

按种子提交动作见[队伍重放](../docs/modder_guide.md#队伍重放)；处理录制文件、做差分或查看时间线见 [Sts2Replay](../tools/Sts2Replay/README.md)。
