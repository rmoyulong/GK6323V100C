#!/bin/sh
# UWE5621DS 蓝牙加载（GK6323V100C Q7）。
#
# 硬纪律（来自 30395597/uwe5621ds-wifi-bt 的实测）：
#   BT 与 WiFi 共用同一套 Marlin RF。BT 一旦上电，固件就会拒掉 sprdwl 的
#   connect，且不会自行恢复（只能重载芯片）。
#   => wlan0 未关联之前，绝不加载 BT、绝不给 BT 上电。
#
# 另一条纪律：绝不在 BT 活着时 kill btattach / hciattach —— 强杀会走
#   sprdbt_tty 的 release 路径并段错误，留下残模块。
#
# 蓝牙那两条不支持命令（0x0C45 写查询模式 / 0x080F 写默认链路策略）已在
#   **内核里**跳过（CONFIG_BT_SKIP_UWE5621DS_INIT_CMDS=y，见
#   scripts/patch-kernel-bt-marlin3e.py），所以这里不需要 kretprobe 模块。
set -u

. /etc/uwe5621.conf 2>/dev/null || true
: "${UWE_WLAN_IF:=wlan0}"
: "${UWE_BT_NODE:=/dev/ttyBT0}"
: "${UWE_WIFI_WAIT_S:=150}"

[ "$(id -u)" -eq 0 ] || { echo "需要 root"; exit 1; }

# 已挂好就直接退出。本脚本会被 uwe5621-bt-retry.timer 每分钟拉起一次，
# 这一行让"已就绪"时的重复调用开销为零。
[ -d /sys/class/bluetooth/hci0 ] && { echo "hci0 已存在，跳过"; exit 0; }

KR="$(uname -r)"
BT_KO="/lib/modules/$KR/extra/uwe5621/sprdbt_tty.ko"

# 1) 等 WiFi BSP 就位（最多 40s）
i=0
while [ "$i" -lt 20 ]; do
    [ -d /sys/module/uwe5621_bsp_sdio ] && break
    sleep 2; i=$((i + 1))
done
[ -d /sys/module/uwe5621_bsp_sdio ] || { echo "BSP 未加载，放弃"; exit 1; }

# 2) 等 wlan0 关联。没关联就绝不给 BT 上电：等满后退出 0，
#    交给 NM dispatcher 在连上后再拉起本脚本。
need=$((UWE_WIFI_WAIT_S / 2))
i=0
while [ "$i" -lt "$need" ]; do
    if [ -e "/sys/class/net/$UWE_WLAN_IF" ] && \
       iw dev "$UWE_WLAN_IF" link 2>/dev/null | grep -q "Connected"; then
        echo "$UWE_WLAN_IF 已关联，可以上 BT"
        break
    fi
    sleep 2; i=$((i + 1))
done
if ! iw dev "$UWE_WLAN_IF" link 2>/dev/null | grep -q "Connected"; then
    echo "$UWE_WLAN_IF 在 ${UWE_WIFI_WAIT_S}s 内未关联 —— 不启 BT（不做 RF 上电）"
    logger -t uwe5621 "BT 延后：WiFi 未关联，交 uwe5621-bt-retry.timer 稍后重试"
    # 正常退出（0），本单元随即 inactive(dead)；
    # uwe5621-bt-retry.timer（OnUnitInactiveSec=60s）便会在 60s 后再跑一次本脚本，
    # 直到 wlan0 关联、hci0 挂好为止。
    # 必要性：本板 netplan 走 systemd-networkd，没有 NetworkManager，
    # /etc/NetworkManager/dispatcher.d/ 里的 dispatcher 根本不会被调用；
    # 少了这条重试路径，开机时"WiFi 还没关联"就会让 BT 永久起不来。
    exit 0
fi

# 3) 蓝牙子系统与 HCI UART 层
modprobe bluetooth
modprobe hci_uart

# 4) sprdbt_tty（TTY over SDIO），一律 modprobe
[ -d /sys/module/sprdbt_tty ] || {
    [ -e "$BT_KO" ] || { echo "错误：找不到 $BT_KO"; exit 1; }
    modprobe sprdbt_tty || { echo "sprdbt_tty 装载失败（看 dmesg 有无 Oops）"; exit 1; }
}
sleep 2

# 5) tty 设备节点。sprdbt_tty 注册的是 TTY_DRIVER_TYPE_SYSTEM 驱动，
#    tty_register_driver() 不自动建节点，需按 /proc/devices 里 ttyBT 的
#    主设备号自己 mknod。
if [ ! -c "$UWE_BT_NODE" ]; then
    major="$(awk '$2=="ttyBT"{print $1}' /proc/devices 2>/dev/null)"
    if [ -n "$major" ]; then
        if mknod "$UWE_BT_NODE" c "$major" 0 2>/dev/null; then
            echo "已建 $UWE_BT_NODE（主设备号 $major）"
        fi
    fi
fi
if [ ! -c "$UWE_BT_NODE" ]; then
    echo "警告：没有 $UWE_BT_NODE，sprdbt_tty 可能没真正加载"
    exit 1
fi

# 6) rfkill：驱动 rfkill_init_sw_state(..., true) 默认软阻断
if command -v rfkill >/dev/null 2>&1; then
    rfkill unblock bluetooth 2>/dev/null || true
fi

# 7) 已挂好就不重复挂
if [ -d /sys/class/bluetooth/hci0 ]; then
    echo "hci0 已存在，跳过挂载"
    exit 0
fi

# 8) 挂 HCI over H4。BlueZ5 用 btattach；老系统回退 hciattach。
#    挂起后绝不 kill 它（见文件头纪律）。
if command -v btattach >/dev/null 2>&1; then
    nohup btattach -B "$UWE_BT_NODE" -P h4 >/dev/null 2>&1 &
    echo "btattach -B $UWE_BT_NODE -P h4 已启动"
elif command -v hciattach >/dev/null 2>&1; then
    nohup hciattach -n -s 1500000 "$UWE_BT_NODE" any >/dev/null 2>&1 &
    echo "hciattach -n -s 1500000 $UWE_BT_NODE any 已启动"
else
    echo "错误：既没有 btattach 也没有 hciattach，先装 bluez"
    exit 1
fi

# 9) 等 hci0
i=0
while [ ! -d /sys/class/bluetooth/hci0 ] && [ "$i" -lt 15 ]; do
    i=$((i + 1)); sleep 1
done
if [ -d /sys/class/bluetooth/hci0 ]; then
    echo "hci0 已就绪"
else
    echo "警告：hci0 未出现。查 dmesg | tail -40（HCI/uart 报错）与 bluetooth.service"
    exit 1
fi
exit 0
