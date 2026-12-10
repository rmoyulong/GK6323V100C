#!/bin/sh
# WiFi 栈加载（UWE5621DS / GK6323V100C Q7，Goke 分支自编模块）。
#
# 硬纪律：三个模块只从本内核的模块树取，一律 modprobe，绝不 insmod 别处的 .ko。
#   本内核 release = /lib/modules/$(uname -r)/，
#   三模块在 extra/uwe5621/ 下（随 modules.tar.gz 进 rootfs，已 depmod）。
#   vermagic 不一致的 .ko 一装就 Oops。
#
# 本脚本只加载驱动 + 关省电；不碰 IP、不改路由、不动 netplan。
set -u

. /etc/uwe5621.conf 2>/dev/null || true
: "${UWE_WLAN_IF:=wlan0}"

[ "$(id -u)" -eq 0 ] || { echo "需要 root"; exit 1; }
KR="$(uname -r)"
MODDIR="/lib/modules/$KR/extra/uwe5621"

for m in uwe5621_bsp_sdio sprdwl_ng; do
    [ -e "$MODDIR/$m.ko" ] || {
        echo "错误：找不到 $MODDIR/$m.ko"
        echo "      先在仓库里跑 scripts/build-kernel.sh，把 modules.tar.gz 解进 rootfs"
        exit 1
    }
done

# cfg80211 是 sprdwl_ng 的依赖，先确保它在
modprobe cfg80211 2>/dev/null || true

# 1) BSP：SDIO 传输 + 固件下载。芯片上电复位由设备树 wlan_pwrseq 负责
#    （GPIO4_3，低→高），这里不手动拉 GPIO。
echo "-- modprobe uwe5621_bsp_sdio"
modprobe uwe5621_bsp_sdio || { echo "uwe5621_bsp_sdio 装载失败"; exit 1; }
i=0
while [ ! -d /sys/module/uwe5621_bsp_sdio ] && [ "$i" -lt 15 ]; do
    i=$((i + 1)); sleep 1
done
[ -d /sys/module/uwe5621_bsp_sdio ] || { echo "uwe5621_bsp_sdio 未就位"; exit 1; }

# BSP 与 WIFI 之间必须留间隔，否则 SDIO 枚举不到后面这个功能设备
sleep 3

# 2) WiFi 功能驱动
echo "-- modprobe sprdwl_ng"
modprobe sprdwl_ng || { echo "sprdwl_ng 装载失败"; exit 1; }

# 3) 等 wlan0 出现
i=0
while [ ! -e "/sys/class/net/$UWE_WLAN_IF" ] && [ "$i" -lt 40 ]; do
    i=$((i + 1)); sleep 1
done
if [ -e "/sys/class/net/$UWE_WLAN_IF" ]; then
    iw dev "$UWE_WLAN_IF" set power_save off 2>/dev/null || true
    echo "$UWE_WLAN_IF 就绪（power_save off）"
else
    echo "警告：$UWE_WLAN_IF 未出现，看 dmesg | grep -iE 'uwe|sprd|sdiohal'"
    exit 1
fi
exit 0
