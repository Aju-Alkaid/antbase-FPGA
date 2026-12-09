# Antbase PL v0.1 上板交接

> 2026-12-10 复核发现原基线和开发镜像的辅助复位持续有效，DMA、AXI 互联及图源无法正常释放复位。原镜像和报告保留作为版本证据。使用 [v0.1.1 DMA 联调交接](export/reset-fix/README.md) 获取修复镜像及临时 PXE 测试步骤。保留现场可启动的完整配置用于回退。

目标器件为 `xc7z010clg400-1`，构建和仿真使用 Vivado 2024.2。交付范围为 PL 工程、位流、含位流的 XSA 和验证记录。板级现象由手动调试确认。

| 镜像 | 用途 | WNS / WHS | LUT / FF / BRAM36 等效 / DSP |
|---|---|---:|---:|
| `base` | 首次上板。固定公式测试图及故障注入，符合 PL–PS v0.1 | +18.853 / +0.043 ns | 1,989 / 2,700 / 1.5 / 0 |
| `dev` | 保留测试图通道，追加合成双目预处理、代价 DMA 和外围控制观察 | +9.358 / +0.021 ns | 5,043 / 5,792 / 8 / 33 |

两套设计均使用 PS7 `FCLK_CLK0`（35.714283 MHz，28 ns）。布局布线时序通过，位流生成 DRC 错误为 0，详细报告包含 DSP 流水化等建议。XSA 中位流与单独 `.bit` 字节一致。PS7 DDR 补丁目标值和现有 FSBL 补丁兼容，需沿用板上已验证的 DDR 初始化流程。

- [基线 XSA](export/base/antbase-pl.xsa) · [基线位流](export/base/antbase-pl.bit) · [基线报告](export/base/timing.rpt)
- [开发版 XSA](export/dev/antbase-pl-dev.xsa) · [开发版位流](export/dev/antbase-pl-dev.bit) · [开发版报告](export/dev/timing.rpt)
- [验证记录](export/validation.md) · [预处理与校正 ROM](sim/antbase_preprocess.md) · [AD-Census 接口](docs/ad_census_interface.md)

## 1. 重建及仿真

在含 `vivado` 目录的项目根运行。在不同安装目录时传 `-VivadoBin`。构建入口返回 PID 和运行目录，打开其中 `project` 下的 Vivado 工程可检查 BD、源文件与实现结果。验收以 `build.log` 中 `ANTBASE BUILD PASSED` 及同目录 XSA/位流为准。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\vivado\scripts\start_build.ps1 -Profile base
powershell -NoProfile -ExecutionPolicy Bypass -File .\vivado\scripts\start_build.ps1 -Profile dev
powershell -NoProfile -ExecutionPolicy Bypass -File .\vivado\sim\run_pl_xsim.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\vivado\sim\run_antbase_preprocess_xsim.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\vivado\sim\run_ad_census_xsim.ps1
```

如需同原始纯 PS XSA 复核，在完整工作区按下式运行。`dev` 可把 `--profile` 及 XSA/位流路径替换成开发版。

```powershell
python .\vivado\scripts\verify_handoff.py .\vivado\export\base\antbase-pl.xsa .\vivado\export\base\antbase-pl.bit .\design_1_wrapper.xsa --profile base
```

## 2. 地址和复位

| PL 窗口 | 基址及长度 | DMA 通道与 IRQ |
|---|---|---|
| 测试图源 | `0x43C00000`，64 KiB | `MAGIC=0x414E5442`，`VERSION=0x00010000` |
| 图像 DMA | `0x40400000`，64 KiB | 32 位流，Simple S2MM，长度字段 20 位。`IRQ_F2P[0]`，GIC INTID 61 / DT SPI 29，高电平有效 |
| 代价 DMA（dev） | `0x40410000`，64 KiB | 32 位流，Simple S2MM，长度字段 24 位。`IRQ_F2P[1]`，INTID 62 / DT SPI 30，高电平有效 |
| 开发控制（dev） | `0x41200000`，64 KiB | AXI GPIO CH1 `+0x00` 控制，CH2 `+0x08` 状态 |
| 电机参数（dev） | `0x41210000`，64 KiB | AXI GPIO CH1 `+0x00` 周期，CH2 `+0x08` 步数（低 16 位） |

`M_AXI_GP0 → AXI Interconnect → AXI4-Lite`。两路 DMA 从同一时钟域接收流，经 AXI4→AXI3 互联进入 PS7 HP0。DMA 段为 `0x00000000..0x1FFFFFFF`，缓冲区实际地址由 DMA 所有者分配。寄存器按 32 位对齐访问。

- `FCLK_RESET0_N` 低有效，接 `proc_sys_reset`，同一 FCLK0 域内产生 `interconnect_aresetn` 与 `peripheral_aresetn`。全局复位覆盖 AXI 互联、两路 DMA、图源和开发控制。PS 可由其 Zynq FPGA 复位所有者控制 FCLK0 对应复位。全局复位作为停采后的恢复手段，使用至少 64 个 FCLK0 周期（约 1.8 µs），释放后等 AXI 响应并重读标识和状态。
- 图源局部复位由 `DIAG_RESET`（`+0x1C`）位 0 保持。写 `1` 后下一 FCLK0 上升沿清除图源状态和注入配置，AXI-Lite 仍可读写。写 `0` 释放。用 `STATUS=0` 与 `PAIR_ID=0` 确认，保持期间可单独复位 DMA。图源 `DIAG_RESET` 读回固定为 0。
- 代价管路局部复位为 `dev_gpio` 控制位 1，保持至少一个 FCLK0 周期。AXI GPIO 状态位 0/1/12 清零为完成判据。DMA 仍由其所有者终止、复位并重新提交。中止后先阻止新请求并丢弃旧包，等 DMA 写 DDR 和回调均终止再复用缓冲区。
- 可复用相机 FIFO 路径要求两个时钟在复位期间持续运行。拉低 `rst_n` 至少 16 个最慢时钟周期。复位进入各写时钟后交给 XPM，`wr_rst_busy` 与 `rd_rst_busy` 完成后才允许握手。复位后两眼各自从正确 SOF 重新开始。

## 3. 测试图通道板级验收

1. 先核对 `MAGIC/VERSION`、`STATUS(+0x0C)=0` 与 `PAIR_ID(+0x10)=0`。向 `CONTROL(+0x08)` 写 `2` 清状态，向 `PAIR_ID` 写种子，提交 153,600 字节 S2MM 接收，再写 `CONTROL=1`。
2. 完成时要求 DMA 成功、实际长度 153,600、`STATUS=2`。图像为左后右各 76,800 字节，行优先，低字节在低位。`PAIR_ID=1` 时左首 4 字节 `01 02 03 04`，右首 4 字节 `26 27 28 29`，包末 4 字节 `2f 30 31 32`。逐字节公式为 `(列 + 3×行 + PAIR_ID + 37×side) mod 256`。
3. 背压时先在空闲配置 `DIAG_BP_START(+0x18)=100`、`DIAG_CTRL(+0x14)=2`，再按正常步骤发起。前 100 拍可握手，第 101 拍起图源内部 `source_valid=1`、`source_ready=0` 并保持 BUSY。注入门阻止待发拍进入 DMA。`DIAG_CTRL=1` 可测试停止送拍。注入配置在 BUSY 时锁定。
4. 超时后写 `DIAG_RESET=1`，保持到 DMA 停止并重新初始化，核对状态，再写 `0` 释放并换种子重试。局部复位清注入，复位前的包作废。
5. 短包在空闲配置 `DIAG_CTRL=4`，DMA 仍提交 153,600 字节。第 38,399 拍 `TLAST`，`STATUS=2`，成功完成时 DMA 实际长度 153,596。按长度不符丢弃整包并恢复。实际长度取本次 S2MM 无错完成后保存的 `S2MM_LENGTH`（`+0x58`），由 DMA 所有者提供。

## 4. 开发镜像

`dev_gpio` 控制字为 `bit0` 代价采集启动（上升沿）、`bit1` 代价复位保持、`bit2` 双目软件触发（上升沿）、`bit3` 模拟限位电平、`bit4` PWM 使能、`bit5` 声光告警使能、`bit6` 电机启动（上升沿）、`bit7` 方向、`[16:8]` α（0..256，默认 128）、`[24:17]` PWM 档位。保留位写零。α 在采集启动时锁定。先提交代价 DMA，再置位 `bit0`，下次启动需先清零。电机先写步周期与步数，再置位 `bit6`。零周期或零步数不启动。

状态字 `bit0..12` 依次为代价 BUSY、DONE、限位、左触发、右触发、PWM、电机 BUSY、PUL、DIR、告警灯、蜂鸣器、触发曾完成、帧错误。高速脉冲的宽度与相位以仿真或添加板上 ILA 确认。限位消抖默认约 1 ms，限位有效时同步停止步进。触发的 16 拍延迟从接受请求开始，左右共用一个 128 拍有效脉冲。外围输出是逻辑信号，外接电机、光源、蜂鸣器或相机前需配驱动和电平适配。

代价帧尺寸为 320×240，无包头。每像素固定 17 组，每组 3 个 32 位字，整帧 **15,667,200 字节（`0x00EF1000`）**，`TKEEP=0xF`。每组依次为无效 lane 掩码（低 8 位，1 表示无效）、lane 0..3 的代价字节、lane 4..7 的代价字节。组内视差从低字节起升序，组起始视差 `0, 8, …, 128`。末组只有 lane0 的视差在定义范围内。边界、右侧参考窗口越界均由掩码标出。`TLAST` 随最后一个像素末组的第三个字。代价 DMA 数据是独立的 PL 调试格式。

## 5. 实际相机与外围接入

交付位流使用合成 RGB888 双目输入，外围控制由寄存器和状态位测试，无自定义外部 PL 引脚分配。双目 RGB888 接入点为 [antbase_stereo_pipe](src/antbase_stereo_pipe.v)，外围接入点为 [antbase_peripherals](src/antbase_peripherals.v)。实际接线需要确定相机传输协议、电平与管脚并补齐板级 XDC。相机适配器需提供可背压的像素流，遇到不能暂停的传感器时需在接口前布置适当的帧缓存或降速。触发输出与成对 SOF 的来源由实际相机适配器关联。

本版默认畸变校正使用恒等映射，灰度与高斯滤波正常运行。非恒等映射的双线性计算已仿真和独立综合，默认纵向缓存只支持目的行前后两行。满尺寸常规映射在当前器件的单眼样例综合中已占满 60 个 RAMB36。实际双目满尺寸标定需要换用压缩映射或外部存储方案。板级曝光同步、帧率和整机精度待实际接线后测量。
