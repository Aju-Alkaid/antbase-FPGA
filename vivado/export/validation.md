# Vivado 2024.2 验证记录

目标器件 `xc7z010clg400-1`，构建日期 2026-11-27。两份位流均完成综合、布局布线和 XSA 导出。

| 测试 | 结果 | 原始记录 |
|---|---|---|
| 基线实现 | WNS +18.853 ns，WHS +0.043 ns，所有约束通过 | [构建](base/build.log) · [时序](base/timing.rpt) · [资源](base/utilization.rpt) · [DRC](base/drc.rpt) |
| 开发版实现 | WNS +9.358 ns，WHS +0.021 ns，所有约束通过 | [构建](dev/build.log) · [时序](dev/timing.rpt) · [资源](dev/utilization.rpt) · [DRC](dev/drc.rpt) |
| 图源 v0.1 | 完整包 38,400 拍，短包 38,399 拍，随机背压，全像素一致，注入时独立复位后恢复 | [xsim](sim/testsrc.log) |
| 预处理 | 243,378 个输出逐像素比对，含默认分辨率、非整数映射、越界、背压及复位 | [xsim](sim/preprocess.log) |
| AD-Census | 5 帧，114,325 组，914,600 lane，含 d=128 缓存绕回及复位 | [xsim](sim/ad_census.log) |
| 合成 RGB 到 S2MM 流口 | 两个 13×5 完整帧共 6,630 个字，逐字核对无效掩码、代价、`TKEEP`、`TLAST` 和背压复位 | [xsim](sim/dev.log) |
| 外围控制 | 软件和限位触发相位及脉宽、双边消抖、PWM、PUL/DIR、限位急停和告警 | [xsim](sim/peripherals.log) |
| 异步 FIFO | 独立读写时钟下顺序核对 1,200 项，覆盖满背压及复位清旧数据 | [xsim](sim/fifo.log) |

[XSA 检查脚本](../scripts/verify_handoff.py) 对两个镜像均通过。检查包括 XSA ZIP 完整性、位流字节一致性、GP0 地址范围、HP0 地址映射、Simple S2MM 配置、IRQ、FCLK0、PS 硬复位路由，以及原始 FSBL DDR 补丁目标寄存器写值。

- 基线 XSA SHA256 `bd2eea29098f73c1313c620324d8d5b6731dd8f41258cd1d9cdf4bfea9665dd6`
- 开发版 XSA SHA256 `44a50980a4877c7db6e93f5efa7327f4431b124ffb6fbe21699c1c70147faa8d`

板级 DDR 写入、实际接收长度与 IRQ 测试由手动上板验证。正式交付镜像的相机输入与控制模拟均在 FCLK0 域，异步 FIFO 单独仿真验证。构建日志中复位 IP 的极性参数被工具标记为只读，最终由 FCLK_RESET0_N 连线传播为 0（低有效）。开发版监视器曾在 OOC 并行综合期间误报 ZOMBIE，Vivado 随后完成实现和导出。
