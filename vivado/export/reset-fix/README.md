# Antbase PL v0.1.1 DMA 联调交接

本版修正 `proc_sys_reset` 的辅助复位接线。低有效的 `aux_reset_in` 现在接常数 1，高有效的 `mb_debug_sys_rst` 接常数 0。外部复位仍来自 PS7 `FCLK_RESET0_N`。图源寄存器及采集协议沿用 v0.1，`VERSION` 仍为 `0x00010000`。用本目录的 SHA256 清单区分镜像。

首次 Linux probe 测试使用基线镜像。 [基线 XSA](base/antbase-pl.xsa) · [基线位流](base/antbase-pl.bit) · [开发版 XSA](dev/antbase-pl-dev.xsa) · [开发版位流](dev/antbase-pl-dev.bit)

## 镜像与设备树核对

| 项目 | `base`、`dev` 图像 DMA | `dev` 代价 DMA |
|---|---|---|
| AXI-Lite `reg` | `0x40400000`，长度 `0x10000` | `0x40410000`，长度 `0x10000` |
| `s_axi_lite_aclk`、`m_axi_s2mm_aclk` | 两者均为 FCLK0，35,714,283 Hz | 同左 |
| `axi_resetn` | `proc_sys_reset/peripheral_aresetn`，低有效 | 同左 |
| `s2mm_introut` | `IRQ_F2P[0]`，GIC INTID 61，GIC DT `<0 29 4>` | `IRQ_F2P[1]`，INTID 62，DT `<0 30 4>` |
| 通道 | 一个 Simple S2MM，`DMA_DEV_TO_MEM` | 同左 |
| 数据与地址 | 输入流 32 bit，写口 64 bit，地址 32 bit，DRE 关闭 | 同左 |
| `xlnx,sg-length-width` | 20 | 24 |
| 单包 | 图对 153,600 字节 | 代价帧 15,667,200 字节 |

在临时测试 DTB 中检查控制器 `compatible = "xlnx,axi-dma-1.00.a"`、`#dma-cells = <1>`、`xlnx,addrwidth = <32>`。只保留一个 `xlnx,axi-dma-s2mm-channel` 子节点，子节点 `xlnx,datawidth = <32>`，`interrupts` 按上表且父控制器为 GIC。两个 `clock-names` 对应同一 FCLK0 时钟源。AXI DMA 控制器地址是 GP0 地址，缓冲区由 DMA API 分配并映射到 HP0 可达的 DDR。Linux DMAEngine 消费者通过控制器 phandle 请求子通道 `1`（S2MM），方向为 `DMA_DEV_TO_MEM`。图源触发通过 AXI-Lite，应用不需要 MM2S。现有 `antbase-server` 提供 mock/replay，PL 采集需另有 DMAEngine 消费者。

- [Linux AXI DMA 设备树绑定](https://github.com/Xilinx/linux-xlnx/blob/xlnx_rebase_v6.12_LTS_2025.2/Documentation/devicetree/bindings/dma/xilinx/xilinx_dma.txt)
- [厂商驱动及 S2MM 通道编号](https://github.com/Xilinx/linux-xlnx/blob/xlnx_rebase_v6.12_LTS_2025.2/drivers/dma/xilinx/xilinx_dma.c)

## PXE 临时启动验证

1. 保留现场可启动的 PXE 项及它引用的全部文件。复制该项作临时测试，首次加载 v0.1.1 的 `base`。分别核对实际下载的 PL 位流和用于导入的 XSA 的 SHA256，并记录实际启动的 FSBL、DTB、内核及启动参数。保留已有的 FSBL DDR 时序补丁。
2. 从这次 XSA 准备匹配的 PS 初始化和测试 DTB。驱动 probe 前确认 PL 已加载、PS–PL 接口已启用、FCLK0 有效且复位释放。PXE 下载的内核和 DTB 本身不负责烧录 PL。备用启动项若与测试项共用 FSBL 或已载入位流，回退时也恢复现场可启动的整套产物。
3. 仅从临时项移除 `initcall_blacklist=xilinx_vdma_driver_init`。若名单含其他项，保留其他项。可在同一临时项增加 `initcall_debug` 跟踪进入和返回。保留原默认项和启动文件。初次只观察驱动绑定，暂不触发图源。
4. 成功进入系统后，用 `cat /proc/cmdline` 核对实际内核参数，并记录 `dmesg` 中 `40400000`、`xilinx-vdma`、`dma` 相关行。查看 `40400000` 对应 platform 设备是否绑定驱动。驱动完成初始化后，使用 DMAEngine 消费者先提交 153,600 字节接收，再触发图源。对照 `/proc/interrupts` 中对应行的计数变化，以无错完成、实际长度和全像素校验验收。应用不可与内核驱动同时通过 `/dev/mem` 操作 DMA 寄存器。
5. 若再次卡住，保存最后约 20 行串口日志及本次的位流／DTB 哈希、启动项与实际参数。恢复原启动项。`initcall_blacklist` 仍生效时，能进入系统只说明绕过了该驱动注册，现场启动故障是否位于 probe 仍需实测。

## 本地重建

从含 `vivado/` 的工程根运行。构建器返回独立运行目录，等基线完成后再构建开发版。`verify_handoff.py` 输入使用对应 XSA、bit、原纯 PS XSA 及 `--profile`。两套网表仿真入口需要构建返回的 `-RunDir`。若 PATH 中没有 `vivado.bat`，传入 `-VivadoBin` 指定 Vivado 的 `bin` 目录。板级操作同时参考原图源和 DMA 接口约定。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\vivado\scripts\start_build.ps1 -Profile base
powershell -NoProfile -ExecutionPolicy Bypass -File .\vivado\scripts\start_build.ps1 -Profile dev
powershell -NoProfile -ExecutionPolicy Bypass -File .\vivado\sim\run_reset_release_xsim.ps1 -RunDir <RunDir> -Profile base
powershell -NoProfile -ExecutionPolicy Bypass -File .\vivado\sim\run_dma_smoke_xsim.ps1 -RunDir <RunDir> -Profile base
powershell -NoProfile -ExecutionPolicy Bypass -File .\vivado\sim\run_dma_smoke_xsim.ps1 -RunDir <DevRunDir> -Profile dev -Channel cost
```

- [SHA256](SHA256SUMS.txt) · [本轮验证记录](validation.md)
- [图源操作与复位恢复](../../README.md) · [PL–PS 接口规范](../../../docs/pl-ps-interface.md)
