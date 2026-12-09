# AGENTS.md — antbase-FPGA 工程长期记忆

> 本文件是 agent 接管本工程的长期记忆文档，随开发持续维护。
> 每次会话开始先读本文件；完成重要工作后追加「变更日志」；发现新的坑/事实随时补录。
> 最后更新：2026-12-10（PL v0.1.1 DMA 复位修复，待板级验证）

**当前联调版本为 [PL v0.1.1](vivado/export/reset-fix/README.md)**。基线和开发版均已重新实现，XSA 已核验。辅助复位接非有效常数 1，调试复位接常数 0。两版通过生成复位 IP 的释放与再次复位测试，三个 DMA IP 均通过 16 字节 S2MM 网表传输及完成中断测试。Linux 侧报告当前 PXE 参数仍屏蔽 `xilinx_vdma_driver_init`，现场 probe 尚待用临时启动项验证。保留现有可启动配置及其完整产物。

**2026-12-10 旧版复核**。提交 `cdcaf64` 中的 v0.1 base/dev XSA 将低有效的辅助复位接至常数 0，导致 AXI 互联、DMA、图源及开发版 GPIO 持续处于复位。旧版复位 IP 网表在外部复位释放并运行 400 拍后两路 aresetn 仍为 0，改接常数 1 后释放。原交付检查遗漏了辅助复位极性与释放验证。Linux 工程根仍引用旧纯 PS XSA，现场应以实际加载的位流和 DTB 为准。Linux 人员报告 `initcall_blacklist=xilinx_vdma_driver_init` 仍生效，需按临时 PXE 步骤验证现场启动停点。 [验证记录](vivado/export/reset-fix/validation.md)

---

## 1. 工程身份卡

| 项目 | 内容 |
|---|---|
| 工程 | Antbase：基于 Zynq-7010 的金属磨削缺陷双目三维检测系统（FPGA 加速 YOLOv12-SGBM，后续阶段） |
| 工程布局 | 仓库根保留 PetaLinux 2025.2、`ps_app/`、`host_app/` 和 `docs/`；PL 源码和交付物在 `vivado/`。 |
| 器件 | `xc7z010clg400-1`（蚂蚁 S9 控制板，AntMiner_ControlBoard_XC7010 V1.0） |
| 当前阶段 | PL v0.1.1 已通过本地实现及网表回归。Linux DMA probe、实体板采集和 TCP 闭环待联合验收。 |
| 权威接口文档 | [docs/pl-ps-interface.md](docs/pl-ps-interface.md)（以它为准） |
| TCP 协议文档 | [docs/protocol.md](docs/protocol.md)（PC↔PS，PL 不直接相关） |

## 2. 构建与联调环境

- PL 镜像由 Windows 上的 Vivado 2024.2（SW Build 5239630）及 xsim 验证。不同安装路径用 `-VivadoBin` 指定，见 [PL 上板交接](vivado/README.md)。
- PetaLinux 项目沿用 2025.2；Linux 镜像、实体板和上位机联调状态见 [工程概览](docs/project-overview.md)。新 PL 镜像尚未导入 Linux 工程。

## 3. 文档索引与可信度

| 文档 | 状态 |
|---|---|
| `docs/pl-ps-interface.md` | **权威**，PL 实现以此为准 |
| `docs/project-overview.md` | 总览可信；其中 build/ 日志链接是构建机本机路径，不可用 |
| `docs/protocol.md` | TCP 线协议 v0.1，可信 |
| `question.md` | JTAG/串口/网口联调记录 + 长期修复计划，可信；路径多为对方 Ubuntu 环境 |
| `docs/board-bringup.md` / `mock-bringup.md` / `stage-d-acceptance-*.md` / `linux-service-validation-*.md` | PS 侧验收记录，PL 侧只需知道结论：Linux 链路已通 |
| `开发板资料/蚂蚁s9引脚分配总表.md` + `zynq7010_引脚分配.json` | 引脚权威（AI 从原理图提取，标注了待核项） |
| `design_1_wrapper.xsa` | 仓库当前 XSA：**纯 PS 平台，无任何 PL IP**（详见 §5） |
| 学位论文 PDF | 背景资料，非工程依据 |

**注意**：历史文档中的构建机绝对路径与临时构建目录需按本地环境替换。

## 4. PL–PS 接口合同 v0.1（实现必须满足）

### 4.1 数据通路
- 图像源（PL 测试图）→ 32 位 **AXI4-Stream** → **AXI DMA Simple S2MM**（关 Micro DMA）→ S_AXI_HP → DDR。
- 每次只允许一笔采集在途。包 = 左图 76800 B + 右图 76800 B = **153600 B**，无头、无行填充，行优先。
- 每拍 4 字节：首字节占 `TDATA[7:0]`；有效拍 `TKEEP=4'hF`；`TLAST` 仅整包最后一拍置位。
- 背压期间数据与边带必须稳定（`TVALID&&TREADY` 才消费）。

### 4.2 像素公式（左右目、PAIR_ID 种子）
```
byte = (column + 3*row + PAIR_ID + 37*side) mod 256
```
side：左=0、右=1。PAIR_ID=1 校验向量：左图首 4 B `01 02 03 04`；右图首 4 B `26 27 28 29`；
右图 (row=239, col=316..319) = `2f 30 31 32`（整包末 4 B）。PS 侧同公式实现见 `ps_app/src/capture.c:117`。

### 4.3 AXI4-Lite 控制寄存器（基址 `0x43C00000`）

| 偏移 | 名称 | 访问 | 定义 |
|---|---|---|---|
| 0x00 | MAGIC | RO | `0x414E5442`（"ANTB"） |
| 0x04 | VERSION | RO | `0x00010000` |
| 0x08 | CONTROL | WO | 写 1=启动；写 2=清 DONE/ERROR；仅 BUSY=0 时接受 |
| 0x0C | STATUS | RO | bit0 BUSY / bit1 DONE / bit2 ERROR，其余 0 |
| 0x10 | PAIR_ID | RW | 空闲时 PS 写入，触发时锁存为种子 |

行为：复位后 STATUS=0、PAIR_ID=0；BUSY 期间忽略 CONTROL/PAIR_ID 写；最后一拍握手后清 BUSY 置 DONE。

### 4.4 验收硬指标（我方交付前必须仿真证明）
1. 正常包：全包 38400 次有效握手；仅最后一拍 TLAST；有效拍 TKEEP=0xF；背压下数据/边带稳定。
2. **背压超时**：包中途维持 BUSY=1/TVALID=1/TREADY=0 直到 PS 触发复位；复位必须能生效（独立于 BUSY、流握手、TLAST），清除待发拍/计数器/残留数据；撤销注入后无需重启即可重新采集。
3. **短包**：注入模式下第 38399 次握手提前置 TLAST，DONE=1 且 ERROR=0，DMA 实收 153596 B，由长度不符判失败（这是 PS 侧行为，PL 只需提供该注入开关）。
4. 复位后 MAGIC/VERSION 正确、STATUS=0、PAIR_ID=0、流上无残留有效拍。
5. 交付：含 bitstream 的 XSA + 实际寄存器地址/DMA IRQ/时钟复位拓扑说明 + 可复现的背压/短包注入步骤 + ILA 或仿真记录。

### 4.5 复位要求（重点）
- PL 图像源须有 PS 可独立触发的复位路径，即使 BUSY=1 且持续背压也必须生效。
- 复位须独立于 BUSY、流握手和 TLAST；清除未握手的有效拍、计数器与旧数据。
- 跨时钟域：复位脉宽、同步释放顺序须满足各时钟域要求并在交付说明中写明。

## 5. XSA 与 PS7 事实（重建 PL 工程的基线）

- 仓库 XSA（`design_1_wrapper.xsa`，与 `project-spec/hw-description/system.xsa` 字节一致）由 **Vivado 2025.2** 于 2026-11-18 导出，仅含 bitstream（无 DCP）。
- **PL 内没有任何 IP**：PS7 所有 AXI 口（M_AXI_GP0/1、S_AXI_HP0..3、ACP、GP）全部未启用，IRQ_F2P 未启用（PCW_IRQ_F2P_INTR=0），FCLK0 已启用（请求 36.363636 MHz，实际 35.714283 MHz）。
- 含义：所谓"其他人已完成 PS-PL AXI 总线开发"指**接口协议/软件侧已完成**；硬件 AXI 互联本就不在该 XSA 中，由我方从零建立。
- **PS7 参数以该 XSA 的 `design_1.hwh` 为唯一真源**（XML 文本，Vivado 版本差异不影响解析）。重建 BD 时逐参数复刻 PS7，只允许最小增量：
  - `PCW_USE_M_AXI_GP0=1`（控制 IP 寄存器口）
  - `PCW_USE_S_AXI_HP0=1`（DMA 写 DDR）
  - `PCW_IRQ_F2P_INTR=1`、`PCW_USE_FABRIC_INTERRUPT=1`（DMA S2MM 中断，DIRECT 模式）。
  - `PCW_EN_RST0_PORT=1`（导出 `FCLK_RESET0_N`）。
  - DDR 时序、FCLK0 频率及其他板级配置保持不变；互联和中断的派生参数由连接决定。
- **FSBL DDR 补丁机制（务必保持兼容）**：XSA 内 ps7_init 的 DDR 时序是旧值
  `0xF8006014=0x00040EDB / 0xF8006018=0x44E444D3 / 0xF8006020=0x270872B0(+0x272872B0)`，
  PetaLinux 侧靠 [fsbl-firmware bbappend](project-spec/meta-user/meta-xilinx-tools/recipes-bsp/embeddedsw/fsbl-firmware_%25.bbappend)
  用 sed 把 tRFC/tFAW/tRRD 换成已上板验证的 86/22/6（0x0004159B / 0x44E458D3 / 0x270872D0 / 0x272872D0）。
  ⇒ 我方导出的新 XSA 中这些值必须仍是旧值（sed 才能匹配）；**不要在 Vivado 里改 DDR 配置**（那是对方长期修复计划第 1 条）。
- 长期修复计划（对方负责，见 question.md §长期修复）：在原始 Vivado 工程改 DDR 配置→导出新 XSA→PetaLinux 重导。我方新工程导出的 XSA 将成为其长期修复的载体，届时 PS7 DDR 参数应按板卡厂商预设更新（由对方确认）。

## 6. 板卡 PL 引脚速记（详见 开发板资料/蚂蚁s9引脚分配总表.md）

- BANK34/35 全 3.3V（LVCMOS33）。PL 100 MHz 时钟输入在 **K17**（Y2/Y3，MRCC）。
- 禁占：U13（PUDC_B）、K17（时钟入）、E17（待核）。用户 LED：F16/M19/M17/L19（低电平点亮）。
- 本期 PL 开发（测试图源+DMA）**不需要任何外部 IO**；K17 时钟也暂不使用（用 FCLK0 驱动 PL 逻辑即可）。

## 7. 我方工程布局（PL 开发约定）

```
vivado/
  scripts/     # Tcl：建工程、建 BD、PS7 参数复刻、仿真、综合实现、导出
  src/         # RTL：antbase_testsrc（图源+控制）等
  sim/         # testbench：正常包/背压/短包/复位四类用例
  constrs/     # XDC（时序为主，本期无外部 IO）
  export/      # 交付 XSA + 说明
prj/           # Vivado 工程生成物（可整体重建，不入 git）
_analysis/     # XSA 解包等分析中间物（可删）
```

## 8. 坑与技巧（本机实测）

- `vivado.bat -version` 正常输出版本但 **exit code 1**，属怪癖不是失败；判断成败看输出。
- 用 PowerShell `Set-Content` 写 Vivado Tcl 会带 UTF-8 BOM，Vivado 报 `invalid command name "\ufeffputs"`；须用 `[System.IO.File]::WriteAllText(..., (New-Object System.Text.UTF8Encoding($false)))` 无 BOM 写入。
- Vivado BD 命令（apply_preset 等）在未打开工程/BD 的 batch 会话中不可见（懒加载），探测无效不代表不可用。
- `ps_app` 用 `make -C ps_app` 可在 Windows 本机编译（无 Linux 依赖），可作像素公式对照运行。

## 9. PL 端开发任务（2026-11-27）

初代 PL 工程已完成，以 [上板交接](vivado/README.md) 和 [验证记录](vivado/export/validation.md) 为最新工程状态。

- `base` 保持 v0.1 测试图 ABI。`dev` 追加合成双目 RGB 输入、预处理、8 路分组 AD-Census、独立代价 S2MM 及外围 GPIO 控制。两套工程均由 Vivado 2024.2 重建，35.714283 MHz 布局布线时序通过。
- 预处理含 BT.601、σ=0.8 高斯、可配置 ROM 双线性。默认恒等映射。默认半径为 ±2 行，单眼满尺寸常规 ROM 样例用满 60 个 RAMB36，实际双眼标定需更紧凑的存储方案。
- 触发、双边消抖、8 位 PWM、步进 DIR/PUL、限位急停、声光告警均已仿真。可复用相机接入支持源时钟域异步 FIFO，正式镜像以 FCLK0 合成像素源自测，无外部引脚变更。
- 测试图控制 `0x43C00000`，图像 DMA `0x40400000`，IRQ_F2P[0]。开发版代价 DMA `0x40410000`，IRQ_F2P[1]。图源诊断可独立复位，背压注入门把源侧停拍与 DMA 侧握手隔开。
- Vivado 开发版构建约 8 分钟。CMD 父进程在 OOC 并行综合期间几分钟无日志/CPU 增量，监视器需延长复核窗口。以 XSA、位流、报告和 `ANTBASE BUILD PASSED` 为准。
- 后续由用户手动上板。真实相机/外围引脚、标定及板级性能依赖硬件确认。


## 10. 变更日志

### 2026-11-26
- PL 端接管前置检查完成：文档通读、XSA 解包（纯 PS 平台无 PL IP）、Vivado 2024.2 实测可用、磁盘充足。无阻塞。
- 修复 pwsh 沙箱 ACL（WRITE_OWNER），恢复脚本在 `.acl-recovery/`。

### 2026-11-27
- PL 端 v0.1 接口核心：antbase_testsrc.v（测试图源+AXI4-Lite 控制+故障注入）+ tb 四类用例，xsim 全过（TB_ALL_PASS，含 38400 拍逐字节、校验向量、短包、背压冻结、BP_STOP、DIAG_RESET 恢复）。
- 修正建工程脚本多处问题（ipx 打包补 top、删无效参数、补 HP0 时钟、IRQ 连 s2mm_introut、删多余时钟关联块），端到端待重跑验证。
- 按论文任务文档扩写 PL 子模块：debounce.v 完成。
- **输出截断根因修复**：工具调用前大段前缀耗尽输出预算，write 参数被截、零改动落盘。已固化零前缀协议（§8）。
- PL v0.1 交付完成。用 AXI Interconnect 完成 HP0 协议转换，启用 Fabric IRQ 和 FCLK0 复位，保持上板验证过的 DDR 补丁输入。基线和开发版均通过布局布线及 XSA 元数据检查。
- 测试图、预处理、AD-Census、开发代价流、外围控制、异步 FIFO 六组 xsim 通过。源码包及镜像见 [PL 交接](vivado/README.md)。
- 已清理确认无引用的旧探针、Vivado 缓存与解包副本。保留 PS/Linux/上位机工程、板卡资料和 ACL 恢复材料。

### 2026-12-04
- 以 GitHub 上游原始提交为父版本，保留原 PetaLinux、PS 和上位机配置；在仓库根加入 `vivado/` 源码、重建入口、交付镜像和验证记录。原始快照与可重建的 Vivado 工程缓存不纳入版本控制。

### 2026-12-10
- PL v0.1.1 修复低有效辅助复位的常量接线。两套实现、XSA 和复位网表测试通过，图像与代价 DMA 的 IP 网表传输及 IRQ 验证通过。首轮并发构建遇到 OOC 子进程内存不足，单 OOC 作业顺序重建成功。旧交付镜像保留，新镜像及临时 PXE 测试步骤见 [v0.1.1 DMA 联调交接](vivado/export/reset-fix/README.md)。现场 probe 和真实 DDR 传输待确认。
