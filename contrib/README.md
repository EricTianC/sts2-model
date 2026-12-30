# 下游示例

前两个 Lean 示例可按 [Mod 指南](../docs/modder_guide.md)独立运行。原版对照另需本机游戏程序集。`contrib/` 不参与默认构建，核心库也不导入这里的内容。

- [ModTemplates.lean](examples/ModTemplates.lean)：给原版环境加能力、遗物和双资源攻击牌，检查支付、升级、拒绝与注册顺序。包含局部定理和可执行场景。
- [ReplayAnalyzerExample.lean](examples/ReplayAnalyzerExample.lean)：估算易伤提前的收益，分叉重放，再按深度搜索出牌顺序。输出来自合成战斗，不是原版录制。
- [RunRelicComparison.lean](examples/RunRelicComparison.lean)：从同一种子独立计算局外遗物的对照组和处理组，再与原生无头进程逐项比较。运行方式和字段边界见[局外遗物对照](../docs/modder_guide.md#局外遗物对照)。
- [DoubleBossA10.json](examples/DoubleBossA10.json)：故障机器人，自订 A10，种子 `CLAW0025`。文件只含开局配置和 640 个玩家命令，不带状态快照或胜负。[连续决策差分](../tools/Sts2Replay/README.md#连续决策差分)中的 `double-boss` 重演这条路线；`auto-boss` 不读文件，从同一个种子自主选牌、走图、挑战两位终幕首领。两者都不计入标准难度随机抽样。

按种子提交动作见[队伍重放](../docs/modder_guide.md#队伍重放)；处理录制文件、做差分或查看时间线见 [Sts2Replay](../tools/Sts2Replay/README.md)。
