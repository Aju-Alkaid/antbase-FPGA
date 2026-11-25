# D 阶段实体板验收记录

2026 年 11 月 20 日，Zynq-7010 实体板通过模拟双目 TCP 服务验收。Ubuntu 通过 `ens37`（`192.168.77.1/24`）访问板端 `192.168.77.2:9000`，`ping` 3/3。

- 板端运行 Linux `6.12.40-xilinx-g31626ef92ff1`（`armv7l`），启动参数含 `root=/dev/ram0`。
- 使用项目 PetaLinux 2025.2 工具链从 `b372f4c89b1b410c5c2798041ab2b5462827e804` 构建 Cortex-A9 hard-float 程序。上传前后的 SHA-256 均为 `4dd5291fbb1b23d875172bfb9539ff778295c6c04159c1f8136bb08866c2f245`。
- 通过串口核验 SSH 主机密钥后，使用 `petalinux` 账号部署到板端 `/tmp/antbase-stage-d.IMHQiv`。服务绑定 `192.168.77.2:9000`，本轮 PID 为 `637`。板卡重启后需重新部署并启动服务。

| 项目 | 实测结果 |
| --- | --- |
| 命令行连续采集 | `10/10`，编号 `1–10`，退出码 `0`。每对耗时 `6.78–8.29 ms`，整次客户端运行 `205.37 ms`。 |
| 断开后重连 | `1/1`，编号 `11`，退出码 `0`。 |
| PyQt6 预览 | 使用离屏界面点击连接、单次采集和断开。采集编号 `12`，两张 `320 × 240` 图均显示并通过像素抽查，界面报告耗时 `7.5 ms`。 |

命令行客户端校验了握手、状态、心跳、硬件未就绪和未知命令应答，并逐对校验帧顺序、CRC、关联编号、时间戳及模拟像素。每张图为 `320 × 240 GRAY8`、`76800` 字节。耗时为模拟链路的本轮观测值。

原始证据位于本机 `build/stage-d.BLS7IW/`，包括 [构建日志](../build/stage-d.BLS7IW/build.log)、[板端环境](../build/stage-d.BLS7IW/board.txt)、[服务日志](../build/stage-d.BLS7IW/server.log)、[连续采集](../build/stage-d.BLS7IW/client-10.log)、[重连](../build/stage-d.BLS7IW/client-1.log)、[预览截图](../build/stage-d.BLS7IW/pyqt-preview.png)及 `capture-10/`、`capture-1/` 内保存的 PGM 样图。
