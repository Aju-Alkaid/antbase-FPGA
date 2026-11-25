# Zynq7010 首次上板验证

启动包位于 `build/antbase-board-kit`。`sd-boot/` 中有 `BOOT.BIN`、`boot.scr` 和 `image.ub`。其中 `BOOT.BIN` 取自本次构建的部署目录，打包清单包括 FSBL、当前 XSA 配套的 bitstream、U-Boot 和 DTB。在启动包目录运行 `sha256sum -c SHA256SUMS` 可在拷贝前复核。`antbase-server-arm` 用于 Linux 启动后的应用验证。

1. 确认板卡资料中的 SD 启动拨码、串口电平和引脚。断电设置 SD 启动，在一张备用卡已有的 FAT32 分区根目录放入 `sd-boot/` 中的三个文件并安全弹出。
2. 连接板卡调试串口并透传给虚拟机，设为 `115200 8N1`，关闭流控。例如设备节点为 `/dev/ttyUSB0` 时运行 `picocom -b 115200 -f n --logfile board-boot.log /dev/ttyUSB0`。从上电开始保存日志，到 U-Boot、内核和登录提示为止。若中途停住，保留停止位置和报错。
3. 登录后运行 `cat /proc/cmdline`、`free -m`、`ip link` 和 `ip addr`。连到带 DHCP 的联调网络，记录以太网链路与板端 IP。当前固件配置为 UART1、SD0、GEM0 和 DHCP。
4. 在虚拟机确认能连到板卡 IP，并按[部署说明](mock-bringup.md#arm-构建和上板)将 `antbase-server-arm` 复制到板端 `/tmp` 并启动。用命令行客户端采集 10 对模拟图并复测重连，断开命令行客户端后用 PyQt 查看左右图。可同时将 [PL PS 接口](pl-ps-interface.md)交给 FPGA 同事实现。
