#!/usr/bin/env bash
set -euo pipefail

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
remote_dir=/tmp/antbase-mock
port=${ANTBASE_MOCK_PORT:-9000}
ssh_options=(
    -o BatchMode=yes
    -o StrictHostKeyChecking=yes
    -o GlobalKnownHostsFile=none
    -o KnownHostsCommand=none
    -o VerifyHostKeyDNS=no
    -o UpdateHostKeys=no
    -o ClearAllForwardings=yes
    -o ConnectTimeout=5
    -o ServerAliveInterval=5
    -o ServerAliveCountMax=2
)
if [[ -n ${ANTBASE_SSH_CONFIG:-} ]]; then
    ssh_options+=(-F "$ANTBASE_SSH_CONFIG")
fi

usage() {
    cat <<'USAGE'
用法：
  deploy_mock.sh build
  deploy_mock.sh {deploy|start|stop|status|logs} 板卡IPv4
  deploy_mock.sh test 板卡IPv4 [采集次数]

build 仅在 Ubuntu 上临时交叉编译并校验 ELF。
deploy 编译、上传、校验并启动服务，产物变化时重启该服务。
start/stop/status 管理服务，logs 显示最近 100 行，test 执行协议及采集自检。
status 返回 3 表示服务未运行。
SSH/SCP 使用 petalinux 用户和严格的主机密钥校验。可通过 ANTBASE_SSH_CONFIG 指定 SSH 配置文件。
服务文件位于 /tmp/antbase-mock，默认监听指定板卡 IPv4 的 TCP 9000 端口，可通过 ANTBASE_MOCK_PORT 修改。
构建优先使用已加载的 PetaLinux 目标 SDK，否则使用本工程的构建 sysroot。
USAGE
}

die() {
    printf '%s\n' "$*" >&2
    exit 1
}

valid_ipv4() {
    local octet
    local -a octets
    [[ $1 =~ ^(0|[1-9][0-9]{0,2})(\.(0|[1-9][0-9]{0,2})){3}$ && $1 != 0.0.0.0 ]] || return 1
    IFS=. read -r -a octets <<< "$1"
    for octet in "${octets[@]}"; do
        ((octet <= 255)) || return 1
    done
}

build_arm() {
    local compiler native_root sysroot candidate gcc_path elf
    local -a native_roots=()
    local tune='-mthumb -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard'
    if [[ -n ${CC:-} && -n ${SDKTARGETSYSROOT:-} ]]; then
        compiler=$CC
        sysroot=$SDKTARGETSYSROOT
    else
        for native_root in "$repo"/build/tmp/work/zynq_generic_7z010-amd-linux-gnueabi/linux-xlnx/*/recipe-sysroot-native; do
            candidate=${native_root%-native}
            gcc_path=$native_root/usr/bin/arm-amd-linux-gnueabi/arm-amd-linux-gnueabi-gcc
            if [[ -x $gcc_path && -f $candidate/lib/ld-linux-armhf.so.3 ]]; then
                native_roots+=("$native_root")
            fi
        done
        ((${#native_roots[@]} == 1)) || die '找不到唯一的工程 Cortex-A9 工具链，请先加载目标 PetaLinux SDK。'
        native_root=${native_roots[0]}
        sysroot=${native_root%-native}
        compiler="\"$native_root/usr/bin/arm-amd-linux-gnueabi/arm-amd-linux-gnueabi-gcc\""
    fi
    [[ -f $sysroot/lib/ld-linux-armhf.so.3 ]] || die "目标 sysroot 缺少 ARM hard-float 加载器：$sysroot"
    make -B -C "$repo/ps_app" "TARGET=$artifact" "CC=$compiler --sysroot=\"$sysroot\"" \
        "CFLAGS=${CFLAGS:--O2 -std=c11 -Wall -Wextra -Wpedantic} $tune"
    elf=$(LC_ALL=C readelf -W -h -A -l "$artifact")
    if ! grep -Eq 'Class:[[:space:]]+ELF32' <<< "$elf" ||
        ! grep -Eq 'Data:.*little endian' <<< "$elf" ||
        ! grep -Eq 'Machine:[[:space:]]+ARM$' <<< "$elf" ||
        ! grep -Eq 'Flags:.*Version5 EABI, hard-float ABI' <<< "$elf" ||
        ! grep -Eq 'Tag_CPU_arch: v7$' <<< "$elf" ||
        ! grep -Fq 'Tag_CPU_arch_profile: Application' <<< "$elf" ||
        ! grep -Fq 'Tag_ABI_VFP_args: VFP registers' <<< "$elf" ||
        ! grep -Fq '[Requesting program interpreter: /lib/ld-linux-armhf.so.3]' <<< "$elf"; then
        die '产物不是预期的 ARMv7-A EABI5 hard-float ELF。'
    fi
    printf '已校验 ARMv7-A EABI5 hard-float ELF，加载器 /lib/ld-linux-armhf.so.3\n'
}

remote() {
    ssh "${ssh_options[@]}" -T "$destination" \
        "sh -s -- $1 $remote_dir $board $port ${2:-} ${3:-}" <<'BOARD_SH'
set -efu
umask 077

action=$1
directory=$2
board=$3
port=$4
stage=${5:-}
digest=${6:-}
binary=$directory/antbase-server
pid_file=$directory/server.pid
log_file=$directory/server.log

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

if [ "$action" = prepare ] && [ ! -e "$directory" ] && [ ! -L "$directory" ]; then
    mkdir -m 700 "$directory" 2>/dev/null || [ -d "$directory" ] || fail "无法创建 $directory"
fi
if [ ! -e "$directory" ] && [ ! -L "$directory" ]; then
    case "$action" in
        status) printf '未运行\n'; exit 3 ;;
        stop) printf '已停止\n'; exit 0 ;;
        *) fail "请先部署到 $directory" ;;
    esac
fi
[ ! -L "$directory" ] && [ -d "$directory" ] &&
    [ "$(stat -c '%u:%a' "$directory")" = "$(id -u):700" ] ||
    fail "部署目录必须是当前用户拥有的 700 权限实体目录：$directory"

case "$action" in
    prepare) mktemp "$directory/.upload.XXXXXX"; exit ;;
    discard) rm -f -- "$stage"; exit ;;
esac

expected_exe=$(readlink -f "$directory")/antbase-server
exec 9>>"$directory/.lock"
flock -n -x 9 || fail '该部署目录正在执行其他操作，请稍后重试。'

proc_start_time() {
    IFS= read -r proc_stat 2>/dev/null < "/proc/$1/stat" || return 1
    set -- ${proc_stat##*) }
    [ "$#" -ge 20 ] || return 1
    printf '%s\n' "${20}"
}

is_server() {
    case "$1" in ''|0|*[!0-9]*) return 1 ;; esac
    case "$2" in ''|*[!0-9]*) return 1 ;; esac
    [ "$(proc_start_time "$1")" = "$2" ] &&
        [ "$(readlink "/proc/$1/exe" 2>/dev/null)" = "$expected_exe" ]
}

running() {
    [ -f "$pid_file" ] && read -r pid start_time extra < "$pid_file" &&
        [ -z "$extra" ] && is_server "$pid" "$start_time"
}

stop_server() {
    if running; then
        if ! kill -TERM "$pid" 2>/dev/null && is_server "$pid" "$start_time"; then
            fail "无法停止服务 PID=$pid"
        fi
        remaining=12
        while is_server "$pid" "$start_time"; do
            [ "$remaining" -gt 0 ] || fail "等待服务 PID=$pid 停止超时"
            remaining=$((remaining - 1))
            sleep 1
        done
    fi
    rm -f -- "$pid_file"
}

listening() {
    grep -Fxq "LISTEN $board:$port" "$log_file"
}

start_server() {
    [ -x "$binary" ] || fail '请先执行 deploy。'
    if running; then
        listening || fail '已有服务进程，监听地址与请求不符或尚未就绪。'
        printf '已运行 PID=%s，监听 %s:%s\n' "$pid" "$board" "$port"
        return
    fi
    nohup "$binary" --host "$board" --port "$port" </dev/null >"$log_file" 2>&1 9>&- &
    pid=$!
    start_time=$(proc_start_time "$pid") || start_time=
    if [ -n "$start_time" ]; then
        printf '%s %s\n' "$pid" "$start_time" > "$pid_file"
        remaining=5
        while [ "$remaining" -gt 0 ]; do
            if is_server "$pid" "$start_time" && listening; then
                printf '已启动 PID=%s，监听 %s:%s\n' "$pid" "$board" "$port"
                return
            fi
            [ "$(proc_start_time "$pid")" = "$start_time" ] || break
            remaining=$((remaining - 1))
            sleep 1
        done
    fi
    tail -n 20 "$log_file" >&2
    stop_server
    fail "服务未能监听 $board:$port"
}

case "$action" in
    install)
        actual=$(sha256sum "$stage")
        [ "${actual%% *}" = "$digest" ] || fail '上传文件 SHA-256 校验不符。'
        [ ! -d "$binary" ] || fail "产物路径被目录占用：$binary"
        installed=
        if [ -f "$binary" ]; then installed=$(sha256sum "$binary"); fi
        if [ "${installed%% *}" = "$digest" ] && [ -x "$binary" ]; then
            rm -f -- "$stage"
        else
            chmod 700 "$stage"
            stop_server
            mv -f -- "$stage" "$binary"
        fi
        start_server
        ;;
    start) start_server ;;
    stop) stop_server; printf '已停止\n' ;;
    status)
        if running; then
            printf '运行中 PID=%s\n' "$pid"
            if [ -f "$log_file" ]; then head -n 1 "$log_file"; fi
        else
            printf '未运行\n'
            exit 3
        fi
        ;;
    logs)
        [ -f "$log_file" ] || fail '暂无服务日志。'
        tail -n 100 "$log_file"
        ;;
    *) fail '未知板端操作。' ;;
esac
BOARD_SH
}

artifact=
stage=
cleanup() {
    if [[ -n $artifact ]]; then rm -f -- "$artifact"; fi
    if [[ -n $stage ]]; then
        remote discard "$stage" >/dev/null || printf '未能清理板端上传临时文件：%s\n' "$stage" >&2
    fi
}

action=${1:-}
case "$action" in
    -h|--help|help) usage; exit 0 ;;
    build) [[ $# == 1 ]] || die '用法：deploy_mock.sh build' ;;
    deploy|start|stop|status|logs|test)
        if [[ $# != 2 && ( $action != test || $# != 3 ) ]]; then
            usage >&2
            exit 2
        fi
        board=$2
        valid_ipv4 "$board" || die "无效的板卡 IPv4：$board"
        [[ $port =~ ^[1-9][0-9]{0,4}$ ]] && ((port <= 65535)) || die '端口须为 1–65535。'
        destination=petalinux@$board
        ;;
    *) usage >&2; exit 2 ;;
esac

case "$action" in
    build|deploy)
        trap cleanup EXIT
        artifact=$(mktemp /tmp/antbase-mock-build.XXXXXX)
        build_arm
        if [[ $action == deploy ]]; then
            staged_path=$(remote prepare)
            [[ $staged_path =~ ^/tmp/antbase-mock/\.upload\.[a-zA-Z0-9]{6}$ ]] || die '板端返回了无效的上传路径。'
            stage=$staged_path
            digest=$(sha256sum "$artifact")
            scp -O "${ssh_options[@]}" -- "$artifact" "$destination:$stage"
            remote install "$stage" "${digest%% *}"
            stage=
        fi
        ;;
    test) python3 -B "$repo/tools/test_client.py" --host "$board" --port "$port" --count "${3-1}" ;;
    *) remote "$action" ;;
esac
