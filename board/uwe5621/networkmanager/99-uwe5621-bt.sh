#!/bin/sh
# NetworkManager dispatcher：wlan0 关联后拉起 BT（幂等、串行化）。
#
# 与 bt-load.sh 的分工：
#   - 开机时 uwe5621-bt.service 先跑一次；若那时 wlan0 还没关联，它会
#     等满后退出 0（绝不给 BT 上电）；
#   - 等 NM 把 wlan0 连上后，由本 dispatcher 再拉起一次 bt.service。
set -u

. /etc/uwe5621.conf 2>/dev/null || true
: "${UWE_WLAN_IF:=wlan0}"

[ "$1" = "$UWE_WLAN_IF" ] || exit 0
case "$2" in
    up|dhcp4-change|dhcp6-change) ;;
    *) exit 0 ;;
esac

exec 9>/run/uwe5621-bt-dispatcher.lock
flock -n 9 || exit 0

[ -e /sys/class/bluetooth/hci0 ] && exit 0
iw dev "$UWE_WLAN_IF" link 2>/dev/null | grep -q "Connected" || exit 0

logger -t uwe5621 "$UWE_WLAN_IF 已关联 -> 启动 BT"
/usr/bin/systemctl restart uwe5621-bt.service
exit 0
