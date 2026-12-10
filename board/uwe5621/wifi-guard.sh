#!/bin/sh
# RX-stall 守卫（可选，默认禁用）。
#
# 只在 dmesg 出现 "RX no progress"（SDIO 收包队列卡死）时才启用。
# 它会走软复位（卸载/重载模块），代价较大，所以默认不开。
# 守护方式：由 uwe5621-wifi-guard.service 以 Restart=always 拉起。
set -u

. /etc/uwe5621.conf 2>/dev/null || true
: "${UWE_WLAN_IF:=wlan0}"

log() { logger -t uwe5621-guard "$*"; }

start=$(dmesg 2>/dev/null | wc -l | tr -d ' ')
[ -z "$start" ] && start=0
log "启动，基线 dmesg 行数=$start"

while :; do
    sleep 60
    hit=$(dmesg 2>/dev/null | tail -n +"$((start + 1))" | grep -ci 'RX no progress' || true)
    [ -z "$hit" ] && hit=0
    if [ "$hit" -gt 0 ]; then
        log "检测到 RX no progress（$hit 条），执行 SDIO 软复位"
        sh /opt/uwe5621/recover-wifi.sh
        start=$(dmesg 2>/dev/null | wc -l | tr -d ' ')
        [ -z "$start" ] && start=0
    fi
done
