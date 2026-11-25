# Zynq-7010 JTAG 启动测试报告

测试日期为 2026 年 11 月 20 日。测试环境为 VMware 中的 Ubuntu、PetaLinux/XSDB 2025.2、FT232H JTAG 下载器和 Zynq-7010 板卡。测试目标是用 `petalinux-boot jtag --prebuilt 3` 下载并启动工程镜像，通过串口验证 Linux 是否进入登录界面。

## 结论

JTAG 枚举和启动脚本缺失问题已分别处理。完整 JTAG 启动**未通过验收**。两次完整下载均在根文件系统传输阶段触及测试超时上限，随后单独下载 U-Boot 时出现 FTDI 读取长度不足。降频后，XSDB 能看到器件，但 ARM 调试访问报错。根因仍待确认。

## 测试记录

| 项目 | 结果 | 依据 |
| --- | --- | --- |
| JTAG 枚举 | 通过一次复测 | 为当前 FT232H USB 设备节点增加用户读写权限后，XSDB 识别到下载器、`xc7z010` 和 `ARM Cortex-A9 MPCore #0`。设备重新枚举后临时权限可能失效。 |
| PS 初始化脚本 | 缺失项已补齐 | 从本工程的 `system.xsa` 提取 `ps7_init.tcl` 至 `project-spec/hw-description/`，核对内容一致（换行符从 CRLF 转为 LF）。JTAG 启动脚本成功生成，实测通过了原先的 `source` 报错位置。 |
| Linux 下载（`--prebuilt 3`） | 两次超时 | 两次均进入 `rootfs.cpio.gz.u-boot` 向 `0x04000000` 的下载步骤，分别被测试命令设置的 100 秒和 300 秒上限结束，退出码为 `124`。日志未确认根文件系统传输完成。 |
| U-Boot 下载（`--prebuilt 2`） | 失败 | 写入地址 `0x0405C000` 时发生 `Cannot flush JTAG server queue`。`ftdi_read_data` 实际返回 `282` 字节，预期为 `792` 字节。 |
| 6 MHz 复测 | ARM 目标选择失败 | JTAG 时钟由默认 `15 MHz` 下调到 `6 MHz` 后，仍可枚举 `xc7z010`，但 DAP 报 `APB AP transaction error`，状态码为 `0x30000021`，无法选择 Cortex-A9 #0。 |
| 串口验证 | 未取得本轮启动输出 | 在串口采集窗口内，日志为 `0` 字节。采集在第一次下载已开始后开启，覆盖后续复测，未观察到本轮 U-Boot 或 Linux 启动输出。 |

命令未指定 `--fpga`，所以本轮未下载 bitstream。宿主机的 `libtinfo.so.5` 版本信息警告出现后，脚本仍进入了下载步骤。FTDI 读取异常和后续 DAP 错误说明故障涉及 JTAG 通信或调试访问，现有记录不足以判定是 USB 透传、下载器、板卡状态还是其他因素，也不足以解释工程版 SD 启动失败的根因。

## 停止状态与日志

按要求停止测试。复查时，`petalinux-boot`、XSDB 和 `hw_server` 测试进程均已退出，本轮 `picocom` 串口录制已关闭。虚拟机中另有一个独立的 `screen` 串口会话。

- [完整下载，100 秒上限](/tmp/antbase-jtag-run.fJC1cr.log:57)
- [完整下载，300 秒上限](/tmp/antbase-jtag-run.Qdmww0.log:57)
- [U-Boot 下载错误](/tmp/antbase-jtag-uboot.H0VQxk.log:60)
- [6 MHz 复测](/tmp/antbase-jtag-slow.Ms54LI.tcl.log:13)
- [串口采集](/tmp/antbase-jtag-uart.MYrAm1.log)
