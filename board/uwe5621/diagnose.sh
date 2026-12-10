#!/bin/bash
# UWE5621DS 只读体检。任何时候都能跑，不改任何东西。
# 报告同时写到 /root/uwe-diag-<时间戳>.txt（无权限则退到当前目录）。
set -u

. /etc/uwe5621.conf 2>/dev/null || true
: "${UWE_WLAN_IF:=wlan0}"
: "${UWE_BT_NODE:=/dev/ttyBT0}"
: "${UWE_GATEWAY:=192.168.1.1}"

KR="$(uname -r)"
IF="$UWE_WLAN_IF"
if [ "$(id -u)" -eq 0 ]; then OUT="/root/uwe-diag-$(date +%Y%m%d-%H%M%S).txt"
else OUT="$(pwd)/uwe-diag-$(date +%Y%m%d-%H%M%S).txt"; fi

{
echo "########## UWE5621DS 体检 $(date '+%F %T') ##########"
echo "内核 : $KR"
echo "架构 : $(uname -m)   运行: $(uptime -p 2>/dev/null)"

echo
echo "===== 1. 模块 vermagic（Oops 第一号原因）====="
for m in sprdwl_ng uwe5621_bsp_sdio sprdbt_tty hci_uart bluetooth; do
    printf '%-20s %s\n' "$m" "$(modinfo -F vermagic "$m" 2>/dev/null || echo '(未加载)')"
done
echo "-- /lib/modules/$KR/extra/uwe5621 --"
ls -l "/lib/modules/$KR/extra/uwe5621" 2>/dev/null || echo "(无)"
echo "-- 别处的 .ko（不该 insmod）--"
for f in /opt/uwe5621/*.ko; do
    [ -f "$f" ] && printf '%-42s %s\n' "$f" "$(modinfo -F vermagic "$f" 2>/dev/null | awk '{print $1}')"
done
echo "-- modprobe 黑名单/选项 --"
grep -rniE 'sprdwl|uwe56|sprdbt' /etc/modprobe.d/ 2>/dev/null || echo "(无)"

echo
echo "===== 2. 固件 ====="
ls -l /lib/firmware/uwe5621ds 2>/dev/null || echo "(缺 /lib/firmware/uwe5621ds)"
if [ -f /lib/firmware/uwe5621ds/wcnmodem.bin ]; then
    printf 'wcnmodem.bin 前 4 字节（应为 WCNE 头）: '
    head -c 4 /lib/firmware/uwe5621ds/wcnmodem.bin | od -c | head -1
fi

echo
echo "===== 3. SDIO / 芯片 ====="
echo "-- /sys/bus/sdio/devices --"; ls /sys/bus/sdio/devices 2>/dev/null || echo "(无)"
echo "-- mmc 控制器 --"; ls -d /sys/bus/platform/devices/*.mmc 2>/dev/null
echo "-- 关键日志 --"
dmesg 2>/dev/null | grep -iE 'uwe|sprd|wcn|chipid|sdiohal|marlin' | tail -n 30

echo
echo "===== 4. WiFi ====="
ip -br link show "$IF" 2>/dev/null || echo "(无 $IF)"
iw dev "$IF" link 2>/dev/null || true
iw dev "$IF" info 2>/dev/null | grep -iE 'type|txpower' || true
echo "-- 省电 --"; iw dev "$IF" get power_save 2>/dev/null || true
echo "-- 路由 --"; ip route show
echo "-- netplan --"; ls /etc/netplan/ 2>/dev/null

echo
echo "===== 5. 蓝牙 ====="
echo "-- /sys/class/bluetooth --"; ls /sys/class/bluetooth/ 2>/dev/null || echo "(无 hci)"
echo "-- tty 节点 --"; ls -l "$UWE_BT_NODE" 2>/dev/null || echo "(无 $UWE_BT_NODE)"
echo "-- /proc/devices 里 ttyBT --"; awk '$2=="ttyBT"{print}' /proc/devices 2>/dev/null || true
echo "-- rfkill --"; rfkill list bluetooth 2>/dev/null || true
echo "-- 挂载进程 --"; ps aux 2>/dev/null | grep -E '[b]tattach|[h]ciattach' || echo "(无)"
echo "-- 控制器 --"; if command -v bluetoothctl >/dev/null 2>&1; then bluetoothctl list 2>&1 | head -5; fi

echo
echo "===== 6. 服务 ====="
for s in uwe5621-wifi.service uwe5621-bt.service bluetooth.service uwe5621-wifi-guard.service; do
    printf '%-36s %s\n' "$s" "$(systemctl is-active "$s" 2>/dev/null)"
done
echo -n "uwe5621-keepalive.timer: "; systemctl is-active uwe5621-keepalive.timer 2>/dev/null
tail -6 /var/log/uwe5621-keepalive.log 2>/dev/null || echo "(无 keepalive 记录)"

echo
echo "===== 7. 健康计数（都应为 0）====="
for k in 'cp_asserted' 'no progress' 'Invalid Beacon' 'Oops'; do
    printf '%-16s %s\n' "$k" "$(dmesg 2>/dev/null | grep -ci "$k")"
done
echo "############ 结束 $(date '+%F %T') ############"
} | tee "$OUT"

echo
echo "报告已写入：$OUT"
