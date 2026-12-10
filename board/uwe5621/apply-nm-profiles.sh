#!/bin/bash
# NetworkManager profile 治理（**可选**工具）。
#
# 本板默认由 netplan 管 wlan0 的地址与 AP（UWE_NETPLAN_MANAGED=1）。
# 只有当你决定弃用 netplan、改用 nmcli 直管 wlan0 时，才跑本脚本；
# 两套同时管 wlan0 会互相打架，脚本会先检查并拒绝执行。
#
# 全程不重启 NetworkManager（会断掉 eth0 上的连接），只 nmcli connection reload。
set -u

. /etc/uwe5621.conf 2>/dev/null || true
: "${UWE_WLAN_IF:=wlan0}"
: "${UWE_PRIMARY_SSID:=}"
: "${UWE_PRIMARY_UUID:=}"
: "${UWE_PRIMARY_BSSID:=}"
: "${UWE_FALLBACK_UUID:=}"
: "${UWE_MTU:=1400}"
: "${UWE_WIFI_ROUTE_METRIC:=100}"

[ "$(id -u)" -eq 0 ] || { echo "需要 root"; exit 1; }
command -v nmcli >/dev/null 2>&1 || { echo "没有 nmcli：本板不是 NetworkManager 后端"; exit 1; }

if grep -rqsE 'wifis:' /etc/netplan/*.yaml 2>/dev/null; then
    echo "警告：/etc/netplan/ 里仍配了 wifis（wlan0）。"
    echo "      两套同时管 wlan0 会互相打架。"
    echo "      要改用 NM profile：先从 netplan 删掉 wifis 段并 sudo netplan apply；"
    echo "      不打算改 netplan，就把 UWE_NETPLAN_MANAGED 保持 1，不要跑本脚本。"
    exit 1
fi

if [ -z "$UWE_PRIMARY_SSID" ] || [ -z "$UWE_PRIMARY_UUID" ]; then
    echo "请在 /etc/uwe5621.conf 里填 UWE_PRIMARY_SSID 与 UWE_PRIMARY_UUID"
    echo "UUID 用：nmcli -f NAME,UUID,TYPE connection show"
    exit 1
fi

echo "=== 修正主 profile（$UWE_PRIMARY_SSID）==="
if ! nmcli connection modify uuid "$UWE_PRIMARY_UUID" \
    connection.autoconnect yes \
    connection.autoconnect-retries 2 \
    802-11-wireless.mtu "$UWE_MTU" \
    802-11-wireless.powersave 2 \
    802-11-wireless-security.key-mgmt wpa-psk \
    802-11-wireless-security.pmf 1 \
    ipv4.route-metric "$UWE_WIFI_ROUTE_METRIC" \
    ipv6.method disabled 2>/dev/null; then
    echo "修正失败：检查 UWE_PRIMARY_UUID 是否正确"
    exit 1
fi
if [ -n "$UWE_PRIMARY_BSSID" ]; then
    nmcli connection modify uuid "$UWE_PRIMARY_UUID" \
        802-11-wireless.bssid "$UWE_PRIMARY_BSSID" 2>/dev/null && \
        echo "  已绑定 BSSID $UWE_PRIMARY_BSSID"
fi
echo "  已修正 $UWE_PRIMARY_UUID"

echo "=== 关掉其它 wifi profile 的 autoconnect ==="
nmcli -f UUID,TYPE connection show 2>/dev/null | awk '$2=="wifi"{print $1}' | while read -r u; do
    [ "$u" = "$UWE_PRIMARY_UUID" ] && continue
    [ -n "$UWE_FALLBACK_UUID" ] && [ "$u" = "$UWE_FALLBACK_UUID" ] && continue
    nmcli connection modify uuid "$u" connection.autoconnect no 2>/dev/null && \
        echo "  autoconnect=no : $u"
done

echo "=== 重新加载（不重启 NM）==="
nmcli connection reload 2>/dev/null
nmcli -f NAME,UUID,TYPE,AUTOCONNECT connection show 2>/dev/null
echo
echo "完成。密码需手动输入：nmcli connection up uuid $UWE_PRIMARY_UUID"
