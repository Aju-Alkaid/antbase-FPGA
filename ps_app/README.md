# 双目采集 TCP 服务

使用 `make -C ps_app` 在宿主机编译，默认生成 `ps_app/antbase-server`。
交叉编译可使用 `make -B -C ps_app TARGET=/absolute/path/antbase-server CC=arm-linux-gnueabihf-gcc`，其中 `CC` 替换为目标 PetaLinux SDK 提供的编译器命令。`CPPFLAGS`、`CFLAGS`、`LDFLAGS` 和 `LDLIBS` 均可覆盖。

直接运行默认监听 `127.0.0.1:9000`，图像为 `320x240`，超时为 `10` 秒。可通过 `--host`、`--port`、`--width`、`--height` 和 `--timeout` 覆盖。宽高各为 `1..2048`，超时为正整数秒。`--port 0` 由系统分配端口，服务启动后立即刷新输出 `LISTEN 127.0.0.1:<实际端口>`。

默认用 `mock` 模式生成测试图。启动时同时提供 `--replay-left` 和 `--replay-right` 可以从本地 PGM 图对采集。服务在每次请求时读取文件，要求源文件为普通文件、P5 格式、最大灰度值 255，尺寸与启动参数一致。

```sh
ps_app/antbase-server --port 9001 --replay-left left.pgm --replay-right right.pgm
python3 tools/test_client.py --port 9001 --mode replay --count 10
```

服务单线程运行，同一时刻处理一个连接。其他连接由内核 TCP 监听队列等候，服务请求的 backlog 为 `16`，实际排队受内核配置约束。当前会话结束后才接受下一连接。同一连接可连续发送请求，服务按字节流顺序逐条处理，采集的 `ACK`、`LEFT`、`RIGHT` 和 `DONE` 连续发送。

每次开始读取请求头时启动一次超时，覆盖空闲等待及分段接收。每个响应帧的头和载荷共享一次独立的发送超时。部分收发不会刷新计时，监听及连接排队期间不运行会话计时。超时、坏头或断连均关闭当前连接，服务继续接收下一连接。`SIGINT` 和 `SIGTERM` 会结束服务。

两张图完整采集后，服务发送四个共享同一个非零采集 ID 和 Unix 纳秒时间戳的响应帧。其他响应的采集 ID 为 `0`，时间戳为生成响应时的 Unix 纳秒。采集 ID 每次尝试递增，跨连接延续。`--capture-timeout-ms` 设置采集期限，默认 1000 毫秒。文件回放在读取前后检查期限。取图失败只发送 `ERROR`，同一连接仍可继续提交请求。客户端的请求超时应大于服务的采集期限。
