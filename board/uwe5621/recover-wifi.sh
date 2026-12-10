#!/bin/sh
# SDIO 软复位：只重绑 WiFi 的 SDIO 控制器，绝不碰 eMMC 控制器。
#
# 本板（GK6323V100C）两个 mmc 控制器共用 dwmmc_hi3798mv200 驱动：
#    WiFi SDIO = f9c40000.mmc   <- 只动这个
#    eMMC      = f9830000.mmc   <- 绝不 unbind，否则 rootfs 立刻掉
#
# 仅在 WiFi 彻底起不来时用（模块已加载但 wlan0 不出、或 dmesg 报 SDIO 卡死）。
set -u

DRV_NAME=dwmmc_hi3798mv200
WIFI_DEV=f9c40000.mmc
EMMC_DEV=f9830000.mmc
DRV="/sys/bus/platform/drivers/$DRV_NAME"

[ "$(id -u)" -eq 0 ] || { echo "需要 root"; exit 1; }
[ -d "$DRV" ] || { echo "找不到平台驱动目录 $DRV"; exit 1; }

# 安全断言：两个节点必须不同，且 eMMC 不在我们的操作对象里
if [ "$WIFI_DEV" = "$EMMC_DEV" ]; then
    echo "安全断言失败：WiFi 与 eMMC 控制器同名，中止"
    exit 1
fi
if [ ! -e "/sys/bus/platform/devices/$WIFI_DEV" ]; then
    echo "找不到 WiFi 控制器设备 $WIFI_DEV，中止"
    exit 1
fi

echo "-- 卸载 WiFi 功能驱动（不动 eMMC）"
modprobe -r sprdwl_ng 2>/dev/null || true
modprobe -r uwe5621_bsp_sdio 2>/dev/null || true
sleep 2

echo "-- 解绑 $WIFI_DEV"
if [ -e "$DRV/$WIFI_DEV" ]; then
    echo "$WIFI_DEV" > "$DRV/unbind" 2>/dev/null || true
fi
sleep 2

echo "-- 重绑 $WIFI_DEV"
if [ -e "$DRV/$WIFI_DEV" ]; then
    echo "$WIFI_DEV" > "$DRV/bind" 2>/dev/null || true
fi
sleep 3

echo "-- 重新加载 WiFi 栈"
if [ -x /opt/uwe5621/load.sh ]; then
    /opt/uwe5621/load.sh
else
    sh "$(dirname "$0")/load.sh"
fi
exit 0
