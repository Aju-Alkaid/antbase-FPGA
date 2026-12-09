# PL v0.1.1 本地验证

Vivado 2024.2，`xc7z010clg400-1`，2026-12-10。外设及 DMA ABI 沿用 v0.1。两版构建在独立目录中顺序运行。

| 镜像 | 实现结果（FCLK0 28 ns） |
|---|---|
| 基线版 | WNS +18.853 ns，WHS +0.043 ns |
| 开发版 | WNS +9.358 ns，WHS +0.021 ns |

两版时序失败端点均为 0，位流生成 DRC 错误均为 0。XSA 内嵌位流与独立位流逐字节一致。DMA 地址范围、通道、时钟、HP0、中断路线、复位极性和 DDR 补丁目标值均通过交付检查。 [基线 XSA 核验](base/handoff-check.log) · [开发版 XSA 核验](dev/handoff-check.log)

两版实际生成的复位 IP 功能网表均通过断言、释放、再次断言、再次释放测试，输出 `TB_RESET_RELEASE_PASS`。

基线图像 DMA、开发版图像 DMA 和开发版代价 DMA 的 IP 网表均输出 `TB_DMA_SMOKE_PASS`。每项测试验证了 AXI-Lite 软件复位位自清除、16 字节数据写入、`S2MM_LENGTH=16`、状态 `0x00001002` 和完成中断拉高。

原版基线 XSA 作为负例，被新校验器以 `Auxiliary reset must be connected to inactive constant one` 拒绝。旧版网表测试证实，辅助复位输入为 0 时，两路复位输出均持续有效，输入改为 1 后均释放。新版基线的 FPGA 配置帧数据已与旧版逐包对比，确认存在配置帧内容变化。

重新运行的四组模块回归均通过，覆盖正常包、短包、背压恢复、合成双目代价流、外围控制和异步 FIFO。通过标记分别为 `TB_ALL_PASS`、`TB_ANTBASE_DEV_PASS`、`TB_ANTBASE_PERIPHERALS_PASS` 和 `TB_CAMERA_FIFO_PASS`。DMA 网表仿真用测试平台驱动时钟及 PS 复位输入，DMA 写入 AXI 存储模型。真实板上的 FCLK0、PS–PL 初始化、DDR、GIC 和 Linux probe 仍需按[交接步骤](README.md)确认。

构建保留 Vivado 对只读 `C_EXT_RESET_HIGH` 的提示。最终生成值按外部复位连线传播为 0，并由交付检查及网表仿真验证。
