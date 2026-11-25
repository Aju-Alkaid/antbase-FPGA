# Linux 模拟服务部署与验收

2026 年 11 月 20 日，使用现有 PS 硬件描述构建 PetaLinux 2025.2 镜像。镜像包含 `antbase-mock` 包和 SysVinit 启动入口。实体板启动后已用 `192.168.77.2:9000` 提供模拟双目服务。板端可执行文件、启动脚本和默认配置的 SHA-256 均与新镜像内的文件一致。

| 验收项 | 实测结果 |
| --- | --- |
| 镜像自启动 | QEMU 启动后通过 10/10 对。实体板的 SysVinit 启动入口、监听日志和进程均已核对，首次复验通过 10/10 对。 |
| 实体板服务重启 | 通过 `/etc/init.d/antbase-mock restart` 重启，PID 从 `544` 变为 `644`。Ubuntu 连续采集 100/100 对，断开重连后再通过 1/1 对。 |
| 实体板连续采集 | 临时部署服务通过 10000/10000 对，用时约 117.35 秒。采集前后进程 RSS 均为 `1272 kB`，空闲文件描述符数均为 `4`。 |
| Ubuntu 网口恢复 | 禁用并恢复 `ens37`，服务重新可达，重连采集通过 10/10 对。恢复连接到完成采集用时 `474 ms`。 |
| Ubuntu 离线回放 | 使用 D 阶段保存的成对 `320 × 240 GRAY8` PGM 回放并导出 PNG。 |

## 开机服务

从工程根目录加载 PetaLinux 环境后执行 `petalinux-build`。新镜像位于 `images/linux/`。在当前实体板直连拓扑下，服务读取 `/etc/default/antbase-mock`，为 `enx000a35001e53` 配置 `192.168.77.2/24`，启动进程使用 `petalinux` 账号。更换板卡或网段时需调整该配置。RAM 根文件系统中的临时修改会在重启时丢失。

在板端管理服务和查看日志。

```sh
sudo /etc/init.d/antbase-mock status
sudo /etc/init.d/antbase-mock restart
sudo tail -n 30 /var/log/antbase-mock.log
```

在 Ubuntu 工程根目录运行 `./tools/deploy_mock.sh test 192.168.77.2 100` 校验协议和图像。使用隔离的联调网口运行模拟服务。

## 临时部署

在 Ubuntu 已配置板卡 SSH 登录并核验主机密钥后，使用下列命令部署到 `/tmp/antbase-mock`。通过 `ANTBASE_MOCK_PORT` 指定测试端口，可以与镜像中的 `9000` 服务并存。若使用独立的 SSH 配置文件，可设置 `ANTBASE_SSH_CONFIG`。

```bash
export ANTBASE_MOCK_PORT=9001
./tools/deploy_mock.sh deploy 192.168.77.2
./tools/deploy_mock.sh test 192.168.77.2 10
./tools/deploy_mock.sh logs 192.168.77.2
./tools/deploy_mock.sh stop 192.168.77.2
```

## 离线回放

使用已安装 PyQt6 的环境，从工程根目录回放同一目录内编号匹配的左右 PGM。加上 `--snapshot` 可导出 PNG 后退出。

```bash
capture_dir=build/stage-d.BLS7IW/capture-10
python -m host_app offline \
  --left "$capture_dir/capture_10_left.pgm" \
  --right "$capture_dir/capture_10_right.pgm"
```

原始证据包括[镜像构建日志](../build/antbase-mock-image.log)、[实体板启动服务状态](../build/stage-d.BLS7IW/resumed-service.log)、[镜像文件校验](../build/stage-d.BLS7IW/resumed-image-check.log)、[重启后采集](../build/stage-d.BLS7IW/resumed-regression.log)、[连续采集资源记录](../build/stage-d.BLS7IW/soak-resources.log)、[网口恢复](../build/stage-d.BLS7IW/link-recovery.log)和[离线预览](../build/stage-d.BLS7IW/offline-preview.png)。
