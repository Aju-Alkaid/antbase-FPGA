# 模拟双目通信运行手册

从工程根目录执行以下命令。服务端使用 C 编译器和 `make`，客户端使用 Python 3 标准库。

终端一启动服务端。

```sh
make -C ps_app
./ps_app/antbase-server
```

终端二查询版本和状态，发送心跳并校验十对模拟图像。

```sh
python3 tools/test_client.py --count 10
```

加上 `--output-dir /tmp/antbase-frames` 可保存 PGM。服务端默认监听回环地址，默认图像为 `320 × 240`。用 `--width`、`--height`、`--timeout`、`--host` 和 `--port` 调整。连接结束后再次运行客户端可验证重连。

## PyQt6 双目预览

从工程根目录创建独立环境并安装上位机依赖。

```sh
python3 -m venv build/host-ui-venv
build/host-ui-venv/bin/python -m pip install -r host_app/requirements.txt
```

在一个终端运行 `make -C ps_app` 和 `./ps_app/antbase-server`。在桌面会话的另一个终端运行 `build/host-ui-venv/bin/python -m host_app`。默认使用 `127.0.0.1:9000`。点击「连接」后点击「单次采集」，窗口显示同次采集的左右图、采集编号、尺寸与接收校验耗时。模拟服务同时处理一个 TCP 会话，切换到命令行客户端前先断开上位机连接。

## ARM 构建和上板

交叉编译时使用与当前 rootfs 一致的 PetaLinux ARM Cortex-A9 hard-float 工具链。若已加载相应 SDK，可用其中的 `CC`、`CFLAGS` 和 `LDFLAGS` 构建。主机与 ARM 产物应放在不同路径。

当前工程完成过 PetaLinux 构建，可直接复用该构建的 Yocto 工具链和 sysroot。以下命令在工程根目录运行，产物位于已忽略的 `build/antbase-server-arm`。

```sh
native_sysroot=$(realpath build/tmp/work/zynq_generic_7z010-amd-linux-gnueabi/linux-xlnx/*/recipe-sysroot-native)
target_sysroot=${native_sysroot%-native}
export PATH="$native_sysroot/usr/bin/arm-amd-linux-gnueabi:$native_sysroot/usr/bin:$PATH"
make -B -C ps_app TARGET="$PWD/build/antbase-server-arm" \
  CC="arm-amd-linux-gnueabi-gcc --sysroot=$target_sysroot -mthumb -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard"
file build/antbase-server-arm
```

板卡启动且网口可达后，从 PC 复制程序到板端 `/tmp`。以下 `BOARD_IP` 和 `BOARD_USER` 需替换为实际值。

```sh
scp -O build/antbase-server-arm BOARD_USER@BOARD_IP:/tmp/antbase-server
ssh BOARD_USER@BOARD_IP 'chmod +x /tmp/antbase-server && /tmp/antbase-server --host 0.0.0.0'
```

保持服务运行，在另一个 PC 终端执行 `python3 tools/test_client.py --host BOARD_IP --count 10`，随后重复执行检查重连。此版本适用于联调网络，协议未提供连接认证。

## 验收记录

2026 年 11 月 19 日使用当前 PetaLinux 2025.2 工程的 Cortex-A9 sysroot 构建。x86_64 和 ARM 均通过 `-Wall -Wextra -Wpedantic -Werror` 编译。ARM ELF 使用 hard-float ABI。

| 环境 | 场景 | 结果 |
| --- | --- | --- |
| x86_64 本机 | 版本、状态、心跳、真实采集未就绪、未知命令、连续 100 对 `320 × 240` 模拟图像 | 100 对全部通过 CRC、像素和配对检查，保存 PGM，连续采集共约 3.32 秒 |
| x86_64 本机 | 请求拆分、合并、连续排队采集、非法长度、错误 CRC、不完整请求超时 | 两次排队采集顺序正确，非法会话关闭，重连后采集成功 |
| x86_64 本机 | 25 次连接与心跳，另用 `2048 × 2048` 图像测试传输中断 | 空闲文件描述符恢复为 4 个，中断后可重连并收齐一对最大尺寸图像 |
| ARM QEMU 用户态 | 连续采集与重连 | 10 对加重连后的 1 对全部通过 |
| ARM QEMU 用户态（使用镜像内的动态加载器和 `libc`） | 连续采集 1000 对 `320 × 240` 模拟图像，随后断开并重连 | 1000 对全部通过 CRC、像素和配对检查，耗时约 37.77 秒。重连后再采集 1 对，通过 |

2026 年 11 月 20 日，实体板通过 SSH 部署、连续 10 对模拟图像采集、断开重连后 1 对采集和 PyQt 预览。见 [D 阶段实体板验收记录](stage-d-acceptance-2026-11-20.md)。

镜像内自启动、临时部署脚本、实体板回归和离线回放的操作见 [Linux 模拟服务部署与验收](linux-service-validation-2026-11-20.md)。
