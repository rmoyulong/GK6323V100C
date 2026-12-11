#!/bin/sh
# 开机"把 netplan 落到实处"补位器（UWE5621DS / GK6323V100C MediaBox Q7）
#
# 症状（本板实测，串口日志）：
#   开机后驱动、固件、蓝牙都正常，wlan0 也建出来了，MAC 也已经是 netplan
#   里指定的值，但 eth0 / wlan0 都没有地址、wlan0 也没关联；
#   手工跑一次 `netplan apply` 就全好。
# 原因：
#   netplan 自己没有守护进程。开机时它只做到"把后端配置生成到 /run"这一步
#   （所以 MAC 这类链路级参数已经被 udev 应用上了）；真正把 .network 落到
#   接口上、把 WiFi 关联起来的，是 systemd-networkd。而 Debian 默认**不启用**
#   systemd-networkd.service —— 开机没人干后半截，于是只能手工 apply。
#   手工 `netplan apply` = 生成 + 调用后端把接口带起来，所以一跑就好。
#
# 本脚本：
#   1) 先报状态（--check 只报告，不改任何东西）
#   2) 等 wlan0 出现并稳定
#   3) 网络后端没启用就补一次 enable（UWE_NETUP_ENABLE_NETWORKD=0 可关）
#   4) netplan apply，然后等关联；没关联就有限次重试
#
# 幂等：已经关联就秒退，不动任何东西。正常退出码恒为 0（不拖累开机）。
set -u

# 配置文件缺席时不要让脚本直接退出（dash 的 . 找不到文件会终止整个脚本）
[ -r /etc/uwe5621.conf ] && . /etc/uwe5621.conf
: "${UWE_WLAN_IF:=wlan0}"
: "${UWE_NETPLAN_MANAGED:=1}"
: "${UWE_NETUP_WAIT_S:=60}"         # 等接口出现的最长秒数
: "${UWE_NETUP_SETTLE_S:=5}"        # 接口出现后，再等驱动稳住
: "${UWE_NETUP_LINK_WAIT_S:=45}"    # 每次 apply 后等关联的最长秒数
: "${UWE_NETUP_RETRY:=2}"           # 未关联时的额外重试次数
: "${UWE_NETUP_ENABLE_NETWORKD:=1}" # 后端未启用时是否补一次 enable
: "${UWE_NETUP_APPLY_TIMEOUT:=90}"
: "${UWE_NETUP_MOUNT_A:=1}"         # 关联成功后补挂 fstab 里的网络文件系统（幂等）
: "${UWE_NETUP_FS_TYPES:=nfs,nfs4}" # 交给 mount -a 的文件系统类型

LOG="${UWE_NETUP_LOG:-/var/log/uwe5621-netup.log}"
# 日志写不下去（例如非 root 手动跑）就退化成 /dev/null —— 否则重定向失败会连带
# 让 netplan apply 这条命令根本不执行。（子 shell 里探测，dash 下才可靠）
if ! ( : >>"$LOG" ) 2>/dev/null; then LOG=/dev/null; fi
IF="$UWE_WLAN_IF"
MODE=run
case "${1:-}" in
    --check) MODE=check ;;
    --help|-h)
        echo "用法: $0 [--check]"
        echo "  --check  只报告状态，不做任何改动"
        exit 0 ;;
    "") ;;
    *) echo "未知参数：$1（用 --check 只报告）"; exit 2 ;;
esac

say() {
    printf '%s\n' "$*"
    printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$LOG" 2>/dev/null || true
    logger -t uwe5621-netup "$*" 2>/dev/null || true
}

have() { command -v "$1" >/dev/null 2>&1; }

# systemctl 的查询结果（取不到就给"未知"，不吞掉真实取值）
qstate() {
    out="$(systemctl "$1" "$2" 2>/dev/null)" || true
    [ -n "${out:-}" ] || out="未知"
    printf '%s' "$out"
}

iface_up() { [ -e "/sys/class/net/$IF" ]; }

# 关联判据：优先 iw，没有 iw 就用 carrier（WiFi 未关联时 carrier=0）
linked() {
    if have iw; then
        iw dev "$IF" link 2>/dev/null | grep -q 'Connected'
    else
        [ -r "/sys/class/net/$IF/carrier" ] && \
            [ "$(cat "/sys/class/net/$IF/carrier" 2>/dev/null)" = "1" ]
    fi
}

# fstab 里有没有"网络文件系统"类型的条目？
has_netfs() {
    [ -r /etc/fstab ] || return 1
    awk -v t="$UWE_NETUP_FS_TYPES" '
        BEGIN { n = split(t, a, ",") }
        /^[[:space:]]*#/ { next }
        NF >= 4 { for (i = 1; i <= n; i++) if ($3 == a[i]) { found = 1; exit } }
        END { exit(found ? 0 : 1) }
    ' /etc/fstab 2>/dev/null
}

# 关联成功后，把 fstab 里的网络文件系统补挂一次（幂等）。
# 背景：_netdev 条目会等 network-online.target，而本板 wlan0 的关联正是本脚本
# 促成的 —— 系统早先试挂过一次、失败后不再重试，于是出现"要手工 mount -a"。
# mount -a 只挂"还没挂"的条目，已挂的直接跳过，可以重复调用。
mount_netfs() {
    if [ "$MODE" = check ]; then return 0; fi
    if [ "$UWE_NETUP_MOUNT_A" != "1" ]; then return 0; fi
    if ! has_netfs; then return 0; fi
    say "补挂 fstab 里的网络文件系统（mount -a -t $UWE_NETUP_FS_TYPES）"
    if have mount; then
        if mount -a -t "$UWE_NETUP_FS_TYPES" >>"$LOG" 2>&1; then
            say "已挂载（或已全部在位）"
        else
            say "挂载有失败项（服务端未就绪时会这样）；稍后可由 systemd 或手工 mount -a 补上"
        fi
    fi
}

if [ "$(id -u)" -ne 0 ] && [ "$MODE" != check ]; then
    echo "需要 root：sudo bash $0（只报告用 --check）"
    exit 1
fi

say "== uwe5621-netup [$MODE] $(date '+%F %T') =="

if [ "$UWE_NETPLAN_MANAGED" = "0" ]; then
    say "UWE_NETPLAN_MANAGED=0（NM profile 模式）—— netplan 补位不适用，退出"
    exit 0
fi

if ! have netplan; then
    say "找不到 netplan —— 本板不是 netplan 管网络，无事可做"
    exit 0
fi

say "内核 : $(uname -r)"
say "netplan: $(command -v netplan)  配置: $(ls /etc/netplan/*.yaml 2>/dev/null | tr '\n' ' ')"
say "systemd-networkd.service: is-enabled=$(qstate is-enabled systemd-networkd.service) is-active=$(qstate is-active systemd-networkd.service)"
say "$IF: 存在=$(iface_up && echo 是 || echo 否) 关联=$(linked && echo 是 || echo 否)"

if linked; then
    say "$IF 已关联 —— 无需处理"
    mount_netfs
    exit 0
fi

if [ "$MODE" = check ]; then
    say "--check：只报告，不做任何改动"
    [ -d /run/netplan ] && say "/run/netplan: $(ls /run/netplan 2>/dev/null | tr '\n' ' ')"
    [ -d /run/systemd/network ] && say "/run/systemd/network: $(ls /run/systemd/network 2>/dev/null | tr '\n' ' ')"
    if have ip; then
        say "--- ip -br addr ---"
        ip -br addr 2>/dev/null | sed 's/^/    /'
    fi
    if have iw; then
        say "--- iw dev $IF link ---"
        iw dev "$IF" link 2>/dev/null | sed 's/^/    /'
    fi
    if [ -r /etc/fstab ]; then
        say "--- fstab 中的网络文件系统条目（$UWE_NETUP_FS_TYPES）---"
        awk -v t="$UWE_NETUP_FS_TYPES" '
            BEGIN { n = split(t, a, ",") }
            /^[[:space:]]*#/ { next }
            NF >= 4 { for (i = 1; i <= n; i++) if ($3 == a[i]) print "    " $1 " -> " $2 " (" $3 ")" }
        ' /etc/fstab 2>/dev/null || true
        if have findmnt; then
            say "--- 当前已挂载的网络文件系统 ---"
            findmnt -n -t "$UWE_NETUP_FS_TYPES" -o TARGET,SOURCE 2>/dev/null | sed 's/^/    /' || true
        fi
    fi
    say "结论：后端 is-enabled/enable 不为 enabled，或接口一直没关联 —— 都是 netup 要补的那种情况"
    exit 0
fi

# 1) 等接口出现
n=0
while [ "$n" -lt "$UWE_NETUP_WAIT_S" ] && ! iface_up; do
    n=$((n + 1)); sleep 1
done
if ! iface_up; then
    say "$IF 在 ${UWE_NETUP_WAIT_S}s 内没出现 —— 这不是 netplan 的问题，先看 dmesg | grep -iE 'uwe|sprd|sdiohal'"
    exit 0
fi
[ "$UWE_NETUP_SETTLE_S" -gt 0 ] && sleep "$UWE_NETUP_SETTLE_S"

# 2) 后端没启用就补 enable（Debian 默认不启用 systemd-networkd —— 本症主因）
if [ "$UWE_NETUP_ENABLE_NETWORKD" = "1" ] && have systemctl; then
    en="$(qstate is-enabled systemd-networkd.service)"
    if [ "$en" != "enabled" ]; then
        say "systemd-networkd.service 的 is-enabled=$en —— 开机没人应用 netplan 的主因，补一次 enable"
        if systemctl enable systemd-networkd.service >>"$LOG" 2>&1; then
            say "已设为开机自启"
        else
            say "enable 失败（继续走 apply；用 --check 可复核）"
        fi
    fi
fi

# 3) apply + 等关联 + 有限重试
i=0
k=0
while : ; do
    k=$((i + 1))
    say "netplan apply（第 ${k} 次）"
    if have timeout; then
        timeout "$UWE_NETUP_APPLY_TIMEOUT" netplan apply >>"$LOG" 2>&1 \
            || say "netplan apply 非 0 返回或超时（继续等关联）"
    else
        netplan apply >>"$LOG" 2>&1 || say "netplan apply 非 0 返回（继续等关联）"
    fi
    n=0
    while [ "$n" -lt "$UWE_NETUP_LINK_WAIT_S" ] && ! linked; do
        n=$((n + 1)); sleep 1
    done
    if linked; then
        say "$IF 已关联（第 ${k} 次 apply 后等了 ${n}s）"
        mount_netfs
        exit 0
    fi
    [ "$i" -lt "$UWE_NETUP_RETRY" ] || break
    i=$((i + 1))
    say "仍未关联，$((i * 5))s 后重试"
    sleep $((i * 5))
done

say "警告：$IF 仍未关联（已 apply ${k} 次）"
say "  下一步看：journalctl -b -u systemd-networkd -u 'wpa_supplicant*' -n 120"
say "            dmesg | grep -iE 'uwe|sprd|wlan'"
exit 0
