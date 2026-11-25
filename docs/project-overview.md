# Antbase 工程概览与联调交接

更新日期为 2026 年 11 月 21 日。

## 工程简介

Antbase 基于 Zynq-7010，目标是实现面向金属磨削工件的双目采集、缺陷三维检测与质量溯源。工程按 FPGA 可编程逻辑（PL）、板端 PetaLinux（PS）和 Ubuntu 上位机分工。板端负责接收、校验和转发双目图像，上位机负责预览，后续接入检测、深度计算和历史查询。当前已完成 D 阶段模拟采集闭环，以及 E 阶段接口定稿和软件预联调。真实 FPGA 数据采集等待硬件交付。

## 已实现的功能

| 模块 | 当前实现 | 工程入口 |
| --- | --- | --- |
| 板端 Linux | 已验证 JTAG 加载 U-Boot、TFTP 启动 Linux、串口登录和直连以太网。PetaLinux 镜像集成 `antbase-mock`，由 SysVinit 以 `petalinux` 用户启动。 | [启动记录](../question.md) · [镜像验收](linux-service-validation-2026-11-20.md) |
| C 采集服务 | `mock` 由 PS 生成确定性测试图。`replay` 读取本地 P5 PGM 图对。采集与 TCP 封包分开，两张图齐备才发送 ACK。采集失败返回独立错误帧，连接可继续使用。 | [服务构建与使用](../ps_app/README.md) · [采集实现](../ps_app/src/capture.c) |
| TCP 与命令行测试 | `ANTB` v0.1，线协议版本为 `1`，使用 36 字节帧头和载荷 CRC-32。支持握手、状态、心跳、成对采集和 PGM 保存。`pl-test` 已定义客户端验收规则，板端 DMA 后端待接入。 | [TCP 协议](protocol.md) · [测试客户端](../tools/test_client.py) |
| PyQt6 上位机 | 显示连接状态、采集来源和左右图。支持在线单次采集、接收采集错误后重试、离线 PGM 回放及 PNG 导出。 | [在线入口](../host_app/__main__.py) · [离线入口](../host_app/offline.py) |

## 联调配置

| 项目 | 当前配置 |
| --- | --- |
| 开发环境 | Windows 宿主机、VMware Ubuntu 22.04、PetaLinux／XSDB 2025.2。板端实测 Linux `6.12.40`，应用目标为 Cortex-A9 ARMv7-A hard-float。 |
| 工程及镜像 | 工程根目录为 `/home/aiyu/petalinux/antbase`，构建镜像在 `images/linux/`，TFTP 根目录为 `/home/aiyu/tftp`。 |
| 直连网口 | VMware `VMnet0` 桥接连接板卡的物理网口。Ubuntu `ens37` 为 `192.168.77.1/24`，`ens33` 保留 NAT。当前板卡网口 `enx000a35001e53` 为 `192.168.77.2/24`。 |
| 串口和 JTAG | CH340 串口使用 `115200 8N1`，无流控。通过 `/dev/serial/by-id/` 确认设备。已验证 JTAG 频率为 `1 MHz`，`hw_server` 端口为 `43121`。 |
| 开机服务 | `192.168.77.2:9000`，配置位于板端 `/etc/default/antbase-mock`，入口为 `/etc/init.d/antbase-mock`，日志为 `/var/log/antbase-mock.log`。 |
| 本地服务与临时联调 | 直接运行程序默认监听 `127.0.0.1:9000`，默认图像为 `320×240 GRAY8`，默认网络读写超时 `10` 秒，采集期限 `1000` 毫秒。板端临时测试使用 `9001`。 |

## 断电后启动和调用服务

1. 板卡上电并设为 JTAG 启动模式。确认网口桥接和 USB 透传，使用已验证的 `plnx_jtag --prebuilt 2` 完整命令加载到 U-Boot。完整参数、`hw_server` 和串口命令见 [短期启动步骤](../question.md#短期启动步骤)。
2. 确认 TFTP 根目录放有同一构建的三个镜像文件。在板卡串口的 U-Boot 提示符逐条输入下列命令，确认三个下载完成且传输字节数与源文件一致后执行 `bootm`。

   ```text
   setenv ipaddr 192.168.77.2
   setenv serverip 192.168.77.1
   setenv netmask 255.255.255.0
   tftpboot 0x00100000 system.dtb
   tftpboot 0x00200000 uImage
   tftpboot 0x04000000 rootfs.cpio.gz.u-boot
   bootm 0x00200000 0x04000000 0x00100000
   ```

3. Linux 启动后，集成的 `antbase-mock` 自动监听 `9000`。在 Ubuntu 工程根目录执行采集验证，或在已安装 PyQt6 的环境运行 `python3 -m host_app`，连接 `192.168.77.2:9000`。

   ```bash
   python3 tools/test_client.py --host 192.168.77.2 --port 9000 --mode mock --count 10
   ```

4. 在板端用 `sudo /etc/init.d/antbase-mock status` 查看状态，用 `sudo tail -n 30 /var/log/antbase-mock.log` 查看日志。需要重启服务时执行 `sudo /etc/init.d/antbase-mock restart`。

当前 Linux 镜像和根文件系统运行在 RAM 中，板卡重新上电后需要重复启动流程，临时部署的程序和图像也需重新上传。SSH 主机密钥变化时，通过板卡串口核对指纹后更新对应的主机记录。开机部署和临时测试的操作见 [Linux 服务验收记录](linux-service-validation-2026-11-20.md)。

## 验收与本轮进展

| 范围 | 已验证结果 |
| --- | --- |
| D 阶段模拟链路 | 镜像集成服务启动后通过 `10/10` 对，服务重启后 `100/100` 对，重连 `1/1` 对。实体板临时服务通过 `10000/10000` 对，测试前后进程 RSS 和文件描述符数一致。Ubuntu 桥接网口恢复后通过 `10/10` 对。见 [D 阶段验收](linux-service-validation-2026-11-20.md)。 |
| E 阶段 Linux 预联调 | 本机和 ARM 交叉编译通过。新程序在实体板临时端口 `9001` 上通过 `mock` 和 `replay` 各 `100/100` 对，回放双图像素与 PGM 源文件逐字节一致。测试进程退出后，镜像服务 `9000` 复测通过 `10/10` 对。见 [模拟日志](../build/stage-e.N3YmAt/board-mock.log) · [回放日志](../build/stage-e.N3YmAt/board-replay.log) · [开机服务复测](../build/stage-e.N3YmAt/board-d-service.log)。 |
| 异常和界面验证 | 本机验证了短包、缺图、尺寸异常和注入超时后的同连接恢复，PyQt6 离屏验证了回放来源和图对显示。`pl-test` 模拟回包验证了正确尺寸和测试图像素，并拒绝尺寸错误的图对。 |
| E 阶段开机镜像 | 已构建包含新版服务的镜像，TFTP 根目录下三个启动文件均与构建产物一致。QEMU 冷启动时 SysVinit 自动启动服务，采集通过 `100/100` 对，断开重连通过 `1/1` 对。见 [构建日志](../build/stage-e-image.HwHEoF/petalinux-build.log)、[启动日志](../build/stage-e-image.HwHEoF/qemu-boot.log)、[采集日志](../build/stage-e-image.HwHEoF/qemu-client.log)和[重连日志](../build/stage-e-image.HwHEoF/qemu-reconnect.log)。 |

`build/` 下的日志和产物保存在当前构建机，随本地构建目录管理。旧镜像和预编译启动文件的备份已通过 [SHA-256 清单](../build/stage-e-image.HwHEoF/rollback.sha256) 校验。

2026 年 11 月 21 日，实体板经 JTAG 进入 U-Boot，TFTP 成功下载设备树。内核传输多次重试后中断，随后 CH340 串口控制请求超时，重新绑定和复位后仍未恢复串口设备节点。到本轮结束，实体板尚未执行 `bootm`，`9000` 服务待恢复。见 [实体板串口记录](../build/stage-e-image.HwHEoF/board-serial.log)。

CH340 重新连接到 Ubuntu 虚拟机后，从 U-Boot 重新执行三个 TFTP 下载和 `bootm`。Linux 启动后应连续采集 100 对，再断开重连采集 1 对，并核对板端 `/usr/bin/antbase-server` 的 SHA-256 为 `70e5dc19b6f5f080ad0e1436abaae47c90503ca0973e529001ca6436f8f7f1f0`。

## FPGA 接口与后续验收

FPGA 同事确认由 Linux／上位机侧定义 PL 与 PS 的首版通信接口。本轮在现有草案上定稿。`AXI4-Lite` 负责版本、状态和触发，32 位 `AXI4-Stream` 经 `AXI DMA Simple S2MM` 把测试图写入 DDR。首版每次触发只提交一笔接收，顺序为左图 `76800` 字节、右图 `76800` 字节，共 `153600` 字节，`TLAST` 只在整包末拍置位。PC 继续使用现有 TCP 帧格式，FPGA 测试源使用 `pl-test` 模式。寄存器、实收长度和复位约定见 [PL–PS 接口规范](pl-ps-interface.md)。

1. FPGA 方交付含 bitstream 的 XSA、Vivado 版本、实际寄存器地址、DMA 中断、时钟和复位说明，以及可复现的短包和背压注入步骤。
2. Linux 侧导入新硬件描述，接入设备树、寄存器和 DMA 驱动。由 DMA 驱动提供本次实际写入字节数，验证超时后能复位 PL 图像源和 DMA，并恢复下一次采集。
3. 联合验收按 `MAGIC`／`VERSION`、单包全像素、连续 100 对、短包拒绝、超时恢复和 TCP 转发的顺序执行。通过后再确认真实相机分辨率、左右同步及时间戳规则。

SD 卡冷启动和原始 Vivado 工程的 DDR 配置更新仍待验收。目前 JTAG 启动使用已修正并通过 DDR 回读的 FSBL。YOLOv12、SGBM、真实相机和质量溯源属于后续阶段。详见 [启动长期修复记录](../question.md)。
