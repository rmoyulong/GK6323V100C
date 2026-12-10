#!/bin/bash
# 冷启动验收：重启后跑一次，逐项打勾。只读，不改任何配置。
set -u

. /etc/uwe5621.conf 2>/dev/null || true
: "${UWE_WLAN_IF:=wlan0}"
: "${UWE_BT_NODE:=/dev/ttyBT0}"
: "${UWE_GATEWAY:=192.168.1.1}"

IF="$UWE_WLAN_IF"
KR="$(uname -r)"
pass=0; fail=0
ok()   { echo "  [OK]   $*"; pass=$((pass + 1)); }
bad()  { echo "  [FAIL] $*"; fail=$((fail + 1)); }
warn() { echo "  [WARN] $*"; }

echo "=== UWE5621DS 冷启动验收 $(date '+%F %T') ==="

echo "-- 模块 --"
lsmod 2>/dev/null | grep -q '^sprdwl_ng' && ok "sprdwl_ng 已加载" || bad "sprdwl_ng 未加载"
lsmod 2>/dev/null | grep -q '^uwe5621_bsp_sdio' && ok "uwe5621_bsp_sdio 已加载" || bad "uwe5621_bsp_sdio 未加载"
[ -e "/lib/modules/$KR/extra/uwe5621/sprdbt_tty.ko" ] && ok "sprdbt_tty.ko 在位" || warn "sprdbt_tty.ko 不在预期路径"

echo "-- WiFi --"
[ -e "/sys/class/net/$IF" ] && ok "$IF 存在" || bad "$IF 不存在"
iw dev "$IF" link 2>/dev/null | grep -q "Connected" && ok "$IF 已关联" || bad "$IF 未关联"
iw dev "$IF" get power_save 2>/dev/null | grep -q "off" && ok "省电已关" || warn "省电未关"

echo "-- 连通性 --"
if ping -c 10 -W 1 "$UWE_GATEWAY" >/dev/null 2>&1; then
    ok "网关 $UWE_GATEWAY 可达（10 包）"
else
    bad "网关 $UWE_GATEWAY 不可达"
fi

echo "-- 默认路由 --"
ip route show default 2>/dev/null | head -3

echo "-- 蓝牙 --"
[ -d /sys/class/bluetooth/hci0 ] && ok "hci0 存在" || bad "hci0 不存在"
lsmod 2>/dev/null | grep -q '^sprdbt_tty' && ok "sprdbt_tty 已加载" || warn "sprdbt_tty 未加载"
[ -c "$UWE_BT_NODE" ] && ok "$UWE_BT_NODE 存在" || warn "$UWE_BT_NODE 不存在"
if rfkill list bluetooth 2>/dev/null | grep -q "Soft blocked: yes"; then
    bad "蓝牙被 rfkill 软阻断"
else
    ok "蓝牙未被软阻断"
fi
if [ -d /sys/class/bluetooth/hci0 ]; then
    if command -v bluetoothctl >/dev/null 2>&1; then
        bluetoothctl list 2>&1 | grep -q Controller && ok "BlueZ 已识别控制器" || warn "BlueZ 未识别控制器"
    fi
fi
ps aux 2>/dev/null | grep -qE '[b]tattach|[h]ciattach' && ok "挂载进程存活" || warn "挂载进程不在"

echo "-- 健康计数（都应为 0）--"
for k in 'cp_asserted' 'no progress' 'Invalid Beacon' 'Oops'; do
    c=$(dmesg 2>/dev/null | grep -ci "$k")
    if [ "$c" -eq 0 ]; then ok "$k = 0"; else bad "$k = $c"; fi
done

echo
echo "=== 小结：$pass 项通过，$fail 项失败 ==="
if [ "$fail" -eq 0 ]; then
    echo "冷启动验收通过"
else
    echo "有失败项，先跑 diagnose.sh 看细节"
    exit 1
fi
