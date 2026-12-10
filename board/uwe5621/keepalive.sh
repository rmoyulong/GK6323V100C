#!/bin/sh
# 保守自愈（默认启用，由 uwe5621-keepalive.timer 每分钟触发一次）。
#
# 原则（照 30395597/uwe5621ds-wifi-bt）：只在链路“持续且明显”坏掉时才动手，
# 且全程不卸载模块、不 rebind 控制器、不重启服务、不 kill btattach。
#   * 连续 3 分钟都未关联，才触发 1 次重连
#   * 每小时最多 3 次
#   * netplan 模式只让 NM 对当前连接重试，不改连接配置
set -u

. /etc/uwe5621.conf 2>/dev/null || true
: "${UWE_WLAN_IF:=wlan0}"
: "${UWE_NETPLAN_MANAGED:=1}"

STATEDIR=/run/uwe5621
LOG=/var/log/uwe5621-keepalive.log
DOWN_MARK="$STATEDIR/down_since"
RATE="$STATEDIR/reconnect.times"

mkdir -p "$STATEDIR"
now="$(date +%s)"

log() { echo "$(date '+%F %T') $*" >> "$LOG"; }
linked() { iw dev "$UWE_WLAN_IF" link 2>/dev/null | grep -q "Connected"; }

if linked; then
    rm -f "$DOWN_MARK"
    exit 0
fi

if [ ! -f "$DOWN_MARK" ]; then
    echo "$now" > "$DOWN_MARK"
    exit 0
fi

since="$(cat "$DOWN_MARK" 2>/dev/null || echo "$now")"
case "$since" in ''|*[!0-9]*) since=$now ;; esac
[ $((now - since)) -lt 180 ] && exit 0

# 只保留最近 1 小时的重连记录
cut=$((now - 3600))
if [ -f "$RATE" ]; then
    awk -v c="$cut" '$1 > c' "$RATE" > "$RATE.tmp" 2>/dev/null || true
    mv -f "$RATE.tmp" "$RATE" 2>/dev/null || true
else
    : > "$RATE"
fi
n=$(wc -l < "$RATE" 2>/dev/null | tr -d ' ')
[ -z "$n" ] && n=0
if [ "$n" -ge 3 ]; then
    log "跳过：本小时已重连 $n 次"
    exit 0
fi

if [ "$UWE_NETPLAN_MANAGED" = "1" ]; then
    if command -v nmcli >/dev/null 2>&1; then
        nmcli device disconnect "$UWE_WLAN_IF" >/dev/null 2>&1
        sleep 2
        nmcli device connect "$UWE_WLAN_IF" >/dev/null 2>&1
        log "netplan 模式：已让 NM 重连 $UWE_WLAN_IF（第 $((n + 1)) 次）"
    else
        log "netplan 模式且无 nmcli，交给系统处理"
    fi
else
    log "NM profile 模式：用 apply-nm-profiles.sh 修主连接，这里不自动改配置"
fi

echo "$now" >> "$RATE"
rm -f "$DOWN_MARK"
exit 0
