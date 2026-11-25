# antbase 工程 JTAG、串口与网口联调记录

记录日期为 2026 年 11 月 20 日。测试环境为 Windows 宿主机、VMware 中的 Ubuntu 22.04、PetaLinux／XSDB 2025.2 和 Zynq-7010 板卡。Ubuntu 中的工程目录为 `/home/aiyu/petalinux/antbase`。

## 本次结果

- **修正后的 FSBL 已用于预编译启动。** 原工程 FSBL 启动后，在 DDR 地址 `0x04110030` 写入 `0xFFFFFFFF`，读回 `0xFFFF0000`。从桌面上此前可启动的 `BOOT.BIN` 提取旧 FSBL 后，同一项板上 DDR 测试通过。按旧镜像将 `tRFC / tFAW / tRRD` 从 `59 / 17 / 5` 调整到 `86 / 22 / 6` 个控制器周期，重编的 FSBL 通过同一测试，工程的 `u-boot.elf` 也通过完整回读校验。
- **`--prebuilt 2` 配合 TFTP 已在实体板上启动新版 PetaLinux。** 使用修正后的 FSBL，在 `1 MHz` JTAG 下下载返回 `0` 并进入 `Zynq>`。随后通过 TFTP 下载三个镜像文件，传输字节数均与服务器文件大小一致，执行 `bootm` 后由现场确认启动成功。
- **`--prebuilt 3` 曾启动到 Linux 的 `/init`。** 从板上读出的 Linux 6.12.40 日志显示，初始根文件系统已解包并启用 `ttyPS0`。后来的另一次下载因 FTDI 读不到响应而中止。复位重试后，下载返回 `0`，镜像抽样回读与文件一致，板卡停在 U-Boot 提示符。这一轮可用 `bootm` 手动接续启动，串口登录结果待确认。
- **串口乱码出现过两种情况。** 一次是主机实际波特率为 `9600`，板端为 `115200`，校正后 `picocom` 显示无差异。另一次是 USB 重新枚举后，`/dev/ttyUSB0` 变成了 Digilent JTAG 下载器，CH340 串口换到了 `/dev/ttyUSB1`。以后通过 CH340 的 `/dev/serial/by-id/` 链接打开串口。

## 短期启动步骤

1. 将板卡设为 JTAG 启动模式并上电。在 VMware 中把两个 USB 设备连接给 Ubuntu 来宾。`lsusb` 中，`0403:6014` 是 FT232H／Digilent JTAG 下载器，`1a86:7523` 是 CH340 串口转接器。
2. 单独打开一个 Ubuntu 串口终端，以 `115200 8N1`、无流控连接 CH340。切换工具前先退出旧会话，避免两个程序同时操作同一串口。

   ```bash
   ls -l /dev/serial/by-id/
   sudo picocom --baud 115200 --databits 8 --parity n --stopbits 1 --flow n \
     /dev/serial/by-id/usb-1a86_USB_Serial-if00-port0
   ```

3. 用 `ss -ltn '( sport = :43121 )'` 检查 `hw_server`。已有对应服务时直接复用，否则在另一个终端启动，并在下载期间保持运行。

   ```bash
   LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libtinfo.so.5 \
     /home/aiyu/petalinux/components/xsct/bin/hw_server -s tcp::43121
   ```

4. 在工程终端执行以下命令。函数名是 `plnx_jtag`。命令会复位板卡，并以 `1 MHz` 通过 JTAG 加载到 U-Boot。

   ```bash
   source /home/aiyu/petalinux/settings.sh
   source /home/aiyu/.bash_aliases
   cd /home/aiyu/petalinux/antbase

   plnx_jtag --prebuilt 2 --hw_server-url tcp:127.0.0.1:43121 \
     --after-connect 'jtag targets 1' \
     --after-connect 'jtag frequency 1000000' \
     --after-connect 'targets -set -nocase -filter {name =~ "arm*#0"}' \
     --after-connect 'rst -system' \
     --after-connect 'after 1500'
   echo $?
   ```

5. 下载结束后看串口。`echo $?` 为 `0` 表示 XSDB 脚本执行成功。在 `Zynq>` 下可用 `version` 验证 U-Boot 响应，然后按下节加载 Linux 镜像。当前命令未指定 `--fpga`，本轮跳过 bitstream 下载。

### `--prebuilt 2` 进入 U-Boot 后通过 TFTP 启动 Linux

1. 确认 Windows 上连接板卡的物理网口已建立链路，VMware 的 `VMnet0` 桥接到该网口，Ubuntu 的 `ens37` 配置为 `192.168.77.1/24`。Ubuntu 上的 `tftpd-hpa` 监听 UDP `69`，服务根目录为 `/home/aiyu/tftp`。将同一次 PetaLinux 构建的 `system.dtb`、`uImage` 和 `rootfs.cpio.gz.u-boot` 放在该目录下。
2. 在板卡串口的 `Zynq>` 下设置当前会话的网络参数，随后按文件名逐条下载。

   ```text
   setenv ipaddr 192.168.77.2
   setenv serverip 192.168.77.1
   setenv netmask 255.255.255.0
   tftpboot 0x00100000 system.dtb
   tftpboot 0x00200000 uImage
   tftpboot 0x04000000 rootfs.cpio.gz.u-boot
   ```

   | 文件 | 加载地址 | 本次实测 `Bytes transferred` |
   | --- | --- | ---: |
   | `system.dtb` | `0x00100000` | 18178 |
   | `uImage` | `0x00200000` | 5070600 |
   | `rootfs.cpio.gz.u-boot` | `0x04000000` | 15550420 |

3. 三项均显示 `done` 且传输字节数与服务器文件大小一致后，在同一 U-Boot 会话执行 `bootm 0x00200000 0x04000000 0x00100000`。参数顺序是内核、初始根文件系统、设备树。重新构建镜像后，以服务器上对应文件的实际大小为准。镜像加载在 RAM 中，板卡复位后要重新加载。
4. 看到 Linux 登录提示后，可登录运行 `uname -r` 核对内核。开机自启验收时，检查串口是否出现 `antbase-mock running`，再从 Ubuntu 工程根目录运行 `python3 tools/test_client.py --host 192.168.77.2 --count 10`。本次启动后的模拟采集通过 `10/10`，服务重启后通过 `100/100`，断开重连后通过 `1/1`。见 [Linux 模拟服务部署与验收](docs/linux-service-validation-2026-11-20.md)。

| 本次遇到的现象 | 排查步骤 |
| --- | --- |
| PHY 自动协商超时，随后 ARP 重试耗尽 | 本次 `mii read 1 1` 连读两次均为 `0x7949`，链路和自动协商完成位均为 `0`。先查两端链路灯、Windows 物理网口状态和网线。链路恢复后若仍有 ARP 超时，再核对 `VMnet0` 的桥接对象。 |
| TFTP 报 `File not found` | 已收到 TFTP 服务器响应。旧命令中的 `antbase-linux.lNb438/` 路径不存在，改用 TFTP 根目录下的文件名。 |

### `--prebuilt 3` 下载成功后停在 `=>`

若单独测试完整 JTAG 下载，可将第 4 步的 `--prebuilt 2` 改为 `--prebuilt 3`。确认本轮已成功下载 `uImage`、根文件系统和 `system.dtb`，期间板卡未复位，再在串口的 U-Boot 提示符输入下列命令。三个地址依次是内核、初始根文件系统和设备树在板卡 RAM 中的地址。

```text
bootm 0x00200000 0x04000000 0x00100000
```

## 复发时怎么查

| 现象 | 检查和处理 |
| --- | --- |
| `no targets found ... available targets: none` | 先确认板卡已上电且处于 JTAG 模式。若 `lsusb` 看不到 `0403:6014`，检查 VMware USB 透传及实际连接。USB 可见后，在 XSDB 中用 `connect -url tcp:127.0.0.1:43121`、`jtag targets` 和 `targets`，依次确认能看到下载器、`xc7z010` 和 Cortex-A9。 |
| `libtinfo.so.5: no version information available` | 这是 Ubuntu 侧的库版本警告。加载 `~/.bash_aliases` 后用 `plnx_jtag`，它仅为这次 PetaLinux 命令设置 Ubuntu 的兼容库。保留系统原有的软链接。 |
| XSDB 提示找不到 `ps7_init.tcl` | 检查 `project-spec/hw-description/ps7_init.tcl`。本次从工程的 `system.xsa` 提取了配套脚本。更换 XSA 后应使用与新 XSA 配套的初始化脚本。 |
| 停在 `Loading image: ...rootfs.cpio.gz.u-boot` | 这行在开始下载时打印。本次约 `15 MiB` 的根文件系统以约 `30 KiB/s` 传输，单项约需 8 分钟。间隔执行 `ss -tin '( sport = :43121 )'`，观察 `hw_server` 一侧的接收计数是否增加。下一条 `Loading image: ...boot.scr` 表示根文件系统下载步骤已结束。 |
| `Cannot flush JTAG server queue` 或 `ftdi_read_data returned 0, expected 48` | 这是一次传输失败。记录失败时间和地址，检查 `journalctl -k -b` 中相应时刻是否有 USB 断开或重置，再用已验证的 `1 MHz` 命令复位重试。在 `0x04AE6000` 报错的那次没有对应的 USB 断开记录，重试后该地址的抽样回读通过，触发原因待确认。若反复出现，可避开 USB Hub 或对照宿主机直连的 `hw_server`。 |
| 串口乱码或无响应 | 先通过 `ls -l /dev/serial/by-id/` 确认打开的是 CH340。`Terminal ready` 表示端口已打开。在 `picocom` 中按 `Ctrl+A`，再按 `Ctrl+V` 读回实际参数。`baud: 115200 (9600)` 中括号内是实际值。按 `Ctrl+A`、`Ctrl+X` 退出后，用 `sudo fuser -v <CH340设备路径>` 查占用，关闭确认占用该串口的旧会话。必要时执行 `sudo stty -F <CH340设备路径> 115200`，用 `sudo stty -F <CH340设备路径> speed` 确认后重开串口。 |
| 重编后 U-Boot 又不运行，板上 DDR 回读异常 | 用 `cmp images/linux/zynq_fsbl.elf pre-built/linux/images/zynq_fsbl.elf` 检查 `--prebuilt` 入口是否仍使用已修正的 FSBL，并核对构建补丁是否生效。确认新产物后再备份、更新预编译目录。 |

`hw_server` 负责主机侧的 JTAG 通信，XSDB 借它访问下载器、复位板卡和写入 RAM。`picocom` 负责串口收发，可查看启动输出和输入命令。它的 `3.1-2` 版本于 2026 年 11 月 7 日 20:22:19 通过 APT 安装到 Ubuntu 来宾的 `/usr/bin/picocom`，可在任意目录运行。串口设备当前由 `root:dialout` 管理，测试使用 `sudo` 打开。`screen` 也能连接同一个串口并指定波特率，后台挂起的 `screen` 会话可能仍占用设备。板卡已启动时，重开串口即可继续交互。

## 长期修复

1. 在原始 Vivado 工程中打开 PS7 的 `DDR Configuration`，按实装 DDR 颗粒数据手册或板卡厂商预设配置。用已上板验证的 `86 / 22 / 6` 控制器周期数核对生成的初始化表。
2. 导出新 XSA，用 `petalinux-config --get-hw-description <新XSA路径>` 更新 PetaLinux。导入后，暂时停用 FSBL 构建补丁并做干净构建，核对由新 XSA 生成的 FSBL 时序和最终打包到 `BOOT.BIN` 的 FSBL。
3. 依次验收 JTAG 到 U-Boot、JTAG 到 Linux 登录、新 `BOOT.BIN` 的 SD 启动。保留 `/home/aiyu/Desktop/BOOT.BIN` 作为可启动的回退镜像。当前构建补丁负责覆盖 FSBL 的 DDR 参数，原始 Vivado 配置仍需更新。

## Ubuntu 与板卡网口互联

板卡网线直连 Windows 主机的物理以太网口。Ubuntu 虚拟机用第一块虚拟网卡访问外网，用第二块虚拟网卡桥接板卡。实测 Ubuntu 到板卡的 IPv4 `ping`、`petalinux` 用户登录 SSH、通过 SSH 双向传输测试数据均成功。

| 设备 | 接口 | IPv4 | 用途 |
| --- | --- | --- | --- |
| Ubuntu 虚拟机 | `ens33` | `192.168.220.129/24`（本次 DHCP 分配） | VMware NAT，IPv4 默认网关为 `192.168.220.2` |
| Ubuntu 虚拟机 | `ens37` | `192.168.77.1/24` | 桥接至板卡，无 IPv4 默认网关 |
| PetaLinux 板卡 | `enx000a35001e53` | `192.168.77.2/24` | 板卡网口，提供 SSH |

### 重新配置网络

1. 在 Windows 的 VMware Workstation 中打开 **编辑 → 虚拟网络编辑器 → 更改设置**。将 `VMnet0` 桥接到接板卡网线的物理以太网卡。打开 Ubuntu 虚拟机设置，将第二块网卡设为 **自定义 → VMnet0**，勾选 **已连接** 和 **启动时连接**。第一块虚拟网卡使用 NAT。
2. 在 Ubuntu 执行 `nmcli device status`，核对网卡和连接名称。本机桥接网卡是 `ens37`，配置名是 `Wired connection 2`。执行以下两条命令可保存配置并立即激活。`ipv4.method manual` 使用静态 IP，`connection.autoconnect yes` 允许虚拟机启动时自动激活，`ipv4.never-default yes` 使 IPv4 默认路由继续走 `ens33`。本次联调对 `ens37` 使用了临时配置，重启后自动恢复需要执行下面的保存命令。

   ```bash
   sudo nmcli connection modify 'Wired connection 2' \
     connection.autoconnect yes \
     ipv4.method manual ipv4.addresses 192.168.77.1/24 \
     ipv4.gateway "" ipv4.never-default yes
   sudo nmcli connection up 'Wired connection 2' ifname ens37
   ```

3. 在 `picocom` 的板卡终端登录 `petalinux`，为板卡网口设置同网段的地址。当前镜像默认尝试 DHCP，本次直连测试未收到租约。用 `--prebuilt 3` 重启板卡后，RAM 根文件系统会重新加载，需要重做这一步。更换镜像后可先用 `ip -br link` 核对板端接口名。

   ```bash
   sudo ip -4 addr replace 192.168.77.2/24 dev enx000a35001e53
   ip -br -4 addr
   ```

   `petalinux` 账号在镜像里被标记为首次登录时必须改密。板上改密会随 RAM 根文件系统重新加载而丢失。要在每次 JTAG 启动时自动配好板端网络，可把静态 IP 写入 PetaLinux 根文件系统配置，重建并更新 `--prebuilt 3` 使用的镜像。需要让板上执行的 `passwd` 跨重启保留时，可使用 SD 卡上的可写根文件系统。

### 登录和传文件

在 Ubuntu 终端先验证路由和连通性。`ip route get` 应显示 `dev ens37 src 192.168.77.1`。

```bash
ip -4 route get 192.168.77.2
ping -c 3 192.168.77.2
ssh petalinux@192.168.77.2
```

在板端 `antbase:~$` 提示符下输入 `exit` 或按 `Ctrl+D` 即可返回 Ubuntu。在 Ubuntu 提示符下用 `scp` 双向传文件，示例依次为上传和下载。文件夹加 `-r`，板端 `/tmp/` 中需要保留的文件应在板卡重启前传回 Ubuntu。

```bash
scp ./test.bin petalinux@192.168.77.2:/tmp/
scp petalinux@192.168.77.2:/tmp/test.bin ./
```

Ubuntu 已安装 `adb` 客户端，当前板端镜像缺少 ADB 所需的 `adbd`，本镜像已包含 OpenSSH，可用上述 `scp` 命令传输。

### 网络排查

| 现象 | 检查和处理 |
| --- | --- |
| `Destination Host Unreachable`，或路由走 `ens33` | 在 Ubuntu 用 `ip -br -4 addr` 检查 `192.168.77.1/24` 是否配在 `ens37`。本次故障中曾将地址配到 NAT 网卡 `ens33`。单独执行 `ip addr` 添加的临时地址也曾在 NetworkManager 尝试 DHCP 时消失，可用上面的静态连接配置解决。 |
| 路由走 `ens37`，但邻居状态为 `INCOMPLETE` 或 `FAILED` | 在 Ubuntu 执行 `ip neigh show 192.168.77.2 dev ens37`，然后在板卡串口确认网口有链路且持有 `192.168.77.2/24`，再检查网线和 `VMnet0` 绑定的 Windows 物理网卡。 |
| `ping` 通，但 SSH 返回 `Permission denied` | 核对 `petalinux` 用户及板卡本次开机设置的密码。该账号通过了本次 SSH 验证。 |
| 接入 VPN 或其他局域网后访问异常 | 检查是否也使用 `192.168.77.0/24`。如有路由冲突，将两端地址一起改到空闲网段。 |

重新激活 `ens37` 可能短暂断开板卡的 SSH 和文件传输，可等传输结束再执行 `nmcli connection up`。

## 记录位置

- 早期超时和 JTAG 报错收录在 [初期测试报告](docs/jtag-boot-test-report-2026-11-20.md)。
- 已验证的时序改动记录在 [FSBL 构建补丁](project-spec/meta-user/meta-xilinx-tools/recipes-bsp/embeddedsw/fsbl-firmware_%25.bbappend)。
- 当次会话的临时记录包括 `/tmp/antbase-fsbl-retest.yqGohd.log`、`/tmp/antbase-level3-printk.zOqHBa.bin`、`/tmp/antbase-level3-ftdi-retry.loQTwM.log` 和 `/tmp/antbase-ftdi-retry-images.1OvBRJ.log`。替换前的预编译 FSBL 备份在 `/tmp/antbase-prebuilt-fsbl-backup.KAwVyi/zynq_fsbl.elf`。`/tmp` 内容可能被系统清理。
