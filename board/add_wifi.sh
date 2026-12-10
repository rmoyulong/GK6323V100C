#!/bin/bash
#
# MediaBox Q7 (GK6323V100C) — UWE5621DS Wi-Fi/BT 手动装载脚本
#
# 用法（root）：  bash add_wifi.sh
#
# 修正旧脚本的三处问题：
#   1) insmod 用裸文件名，当前目录不是模块目录 -> No such file or directory
#      这里一律用 /lib/modules/$(uname -r)/extra/uwe5621/ 下的绝对路径。
#   2) `modprobe mac80211 cfg80211` 把 cfg80211 当成 mac80211 的参数，
#      内核报 "unknown parameter 'cfg80211'"。两者是独立模块，必须分开装载，
#      且 cfg80211 要先于 mac80211。
#   3) Debian13/bluez 5.7x 已无 hciconfig，蓝牙改用 bluetoothctl/btmgmt 判断。
#
# 顺序不可颠倒：BSP(SDIO桥) -> 等3秒 -> WIFI -> BT，缺 sleep 会拿不到 chipid。
# 蓝牙还多一条门槛：wlan0 关联成功后才允许给 BT 上电（见第 4 段）。
# 服务化的等价实现（加载 / 服务 / 自愈 / 体检 / 验收）见 board/uwe5621/。

set -u

KVER="$(uname -r)"
MODDIR="/lib/modules/${KVER}/extra/uwe5621"
FWOPT="/lib/firmware/uwe5621ds"

BSP="${MODDIR}/uwe5621_bsp_sdio.ko"
WIFI="${MODDIR}/sprdwl_ng.ko"
BT="${MODDIR}/sprdbt_tty.ko"

c_red()   { printf '\033[31m%s\033[0m\n' "$*"; }
c_grn()   { printf '\033[32m%s\033[0m\n' "$*"; }
c_ylw()   { printf '\033[33m%s\033[0m\n' "$*"; }

# BSP 阶段状态快照：能否看到 chipid，决定后面 WIFI 能不能起来
dump_bsp_state() {
    echo "--- BSP 装载后：SDIO 设备 ---"
    ls /sys/bus/sdio/devices 2>/dev/null || echo "(无 /sys/bus/sdio/devices)"
    echo "--- BSP 装载后：chipid / sdiohal / firmware 关键日志 ---"
    dmesg | grep -iE "uwe|sprd|wcn|chipid|sdiohal|marlin|firmware" | tail -n 50
}

# 已加载则跳过（可重复运行）。只认状态为 Live 的模块：初始化崩溃的模块会以
# Loading 态残留在 /proc/modules，若只按名字匹配会被误判为"已加载"而跳过，
# 于是蓝牙始终起不来却看不到任何提示。
is_loaded() { awk -v m="$1" '$1 == m && $5 == "Live" { found = 1 } END { exit !found }' /proc/modules; }

need_root() {
    if [ "$(id -u)" -ne 0 ]; then
        c_red "需要 root：请用 sudo bash add_wifi.sh 或切到 root 再运行"
        exit 1
    fi
}

check_files() {
    local miss=0
    for f in "$BSP" "$WIFI" "$BT"; do
        if [ -f "$f" ]; then
            c_grn "找到  $f"
        else
            c_red "缺失  $f"
            miss=1
        fi
    done
    if [ "$miss" -ne 0 ]; then
        c_ylw "modules.tar.gz 没有正确解到 rootfs。应在："
        c_ylw "  tar -xzf modules.tar.gz -C /   （解包后路径为 /lib/modules/${KVER}/extra/uwe5621/）"
        exit 1
    fi
    if [ ! -f "${FWOPT}/wcnmodem.bin" ]; then
        c_ylw "警告：未发现 ${FWOPT}/wcnmodem.bin，芯片会下载固件超时（download timeout）"
    fi
}

load_dep() {  # $1=模块名
    if is_loaded "$1"; then
        c_ylw "已加载 $1，跳过"
    else
        modprobe "$1" && c_grn "modprobe $1 完成" || { c_red "modprobe $1 失败"; exit 1; }
    fi
}

insmod_ko() {  # $1=ko路径  $2=模块名
    local ko="$1" name="$2"
    if is_loaded "$name"; then
        c_ylw "已加载 $name，跳过"
        return 0
    fi
    insmod "$ko"
    if [ $? -ne 0 ]; then
        c_red "insmod $ko 失败，下面是最近的内核日志（含 Oops 头部，请整段复制）："
        dmesg | tail -n 150
        # 只看最后 60 行，避免 dmesg 里上次启动/上次失败的旧行误触发诊断。
        recent="$(dmesg | tail -n 60)"
        if printf '%s\n' "$recent" | grep -qE "of_match_node|platform_match"; then
            c_red "诊断：sprdbt_tty 的 mtty_match_table 缺全零终止项（蓝牙专属）。"
            c_red "  of_match_node() 靠全零项判断表尾，缺了会沿 .rodata 越界读，踩到"
            c_red "  模块分配末尾之外的未映射页 -> 在 of_match_node/platform_match 处 Oops。"
            c_red "  修复：重新 ./scripts/fetch-uwe5622.sh（补丁 P13 会补上终止项）后重编、"
            c_red "  重装模块；崩溃过的模块会以 Loading 态残留在 /proc/modules，先重启一次再试。"
        elif printf '%s\n' "$recent" | grep -qE "wakeup source register error"; then
            c_red "诊断：内核缺 CONFIG_PM_SLEEP（CONFIG_SUSPEND 未开）。"
            c_red "  wakeup_source_register() 退化为返回 NULL 的空桩 -> sprdwl_cmd_init() 提前 return、"
            c_red "  跳过 init_completion() -> sprdwl_sync_version() 对全零 completion 调"
            c_red "  wait_for_completion_timeout()，在 __wait_for_common 写 NULL 触发 Oops。"
            c_red "  修复：defconfig 开 CONFIG_SUSPEND=y（会 select CONFIG_PM_SLEEP），重编内核后重刷。"
        fi
        exit 1
    fi
    c_grn "insmod $(basename "$ko") 完成"
}

# 自检：本目录的 DTB 里不应再有 uwe_bsp 节点。若出现下列任一痕迹，即为重复 probe。
check_double_probe() {
    if dmesg | grep -qE "module_ops_register|Invalid fixed minor .*wcn_op|duplicate filename '/class/slog_wcn'"; then
        c_red "检测到重复注册痕迹：probe 被执行了两遍！"
        dmesg | grep -nE "module_ops_register|bus_chn_init|duplicate filename '/class/slog_wcn'|Invalid fixed minor" | tail -n 20
        c_red "原因：设备树里仍有 / { uwe_bsp { compatible = \"unisoc,uwe_bsp\"; }; }; 节点。"
        c_red "驱动的 marlin_init() 已自行注册同名平台设备，节点会让它多出一份。"
        c_red "请删掉该节点后重新编译内核（DTB 打包在 kernel.img 内），再刷机。"
        return 1
    fi
    c_grn "自检通过：未发现重复 probe（无 module_ops_register / slog_wcn 重名 / Invalid fixed minor）"
    return 0
}

# 前置自检：树外 WIFI 依赖内核 wakeup_source 支持（CONFIG_PM_SLEEP）。
# 未定义时 wakeup_source_register() 是返回 NULL 的空桩，sprdwl_cmd_init() 会提前
# return，随后 sprdwl_sync_version() 崩在 __wait_for_common（写 NULL）。
# 板端开了 CONFIG_IKCONFIG_PROC，可直接读 /proc/config.gz 当场核对，避免白崩一次。
check_pm_sleep() {
    if [ -r /proc/config.gz ]; then
        if zcat /proc/config.gz 2>/dev/null | grep -q "^CONFIG_PM_SLEEP=y"; then
            c_grn "自检：内核已含 CONFIG_PM_SLEEP（wakeup_source 可用）"
        else
            c_red "自检不通过：内核缺 CONFIG_PM_SLEEP！"
            c_red "  开 CONFIG_SUSPEND=y（会自动 select CONFIG_PM_SLEEP）后重编内核，否则"
            c_red "  sprdwl_ng.ko 一装载就在 __wait_for_common 写 NULL 崩溃。"
            return 1
        fi
    else
        c_ylw "无 /proc/config.gz（未开 CONFIG_IKCONFIG_PROC），跳过内核配置自检"
    fi
    return 0
}

need_root
check_files
check_pm_sleep || true

# 1) 无线框架（cfg80211 必须在 mac80211 之前，二者分别 modprobe）
load_dep cfg80211
load_dep mac80211

# 2) SDIO 桥（必须最先，且给芯片留上电/握手时间）
insmod_ko "$BSP" uwe5621_bsp_sdio
c_ylw "等 3 秒，让 SDIO 桥就绪并读取 chipid ..."
sleep 3

# 关键取证点：这一步若没有 chipid，后面 WIFI 起来就会崩
dump_bsp_state

# 自检：设备树里若多加了 uwe_bsp 节点，probe 会跑两遍，出现下面这些重复注册错误
check_double_probe || true

# 3) Wi-Fi
insmod_ko "$WIFI" sprdwl_ng

# 4) 蓝牙：sprdbt_tty 走 SDIO 通道，只向用户空间暴露 /dev/ttyBT0（H4 传输）。
#    它不注册内核 hci_dev，所以 hci0 不会自己出现，必须补三步用户空间动作：
#      a) 建节点：该 tty 是 TTY_DRIVER_TYPE_SYSTEM，tty_register_driver() 不自动建
#         设备节点，需按 /proc/devices 里的主设备号 mknod；
#      b) 解 rfkill：驱动 rfkill_init_sw_state(..., true)，默认就是"软阻断"；
#      c) btattach：BlueZ5 用 btattach 挂 H4（hciattach/hciconfig 已淘汰）。
insmod_ko "$BT" sprdbt_tty
load_dep hci_uart
load_dep bluetooth

BTNODE=/dev/ttyBT0
# a) 建 /dev/ttyBT0（驱动不自动创建）
if [ ! -e "$BTNODE" ]; then
    bt_major="$(awk '$2 == "ttyBT" { print $1 }' /proc/devices)"
    if [ -n "$bt_major" ]; then
        mknod "$BTNODE" c "$bt_major" 0 && chmod 600 "$BTNODE" \
            && c_grn "已创建 $BTNODE（主设备号 $bt_major）"
    else
        c_ylw "未在 /proc/devices 找到 ttyBT，无法创建 $BTNODE（模块可能没真正加载）"
    fi
fi

# b) rfkill 默认被软阻断，解锁
if command -v rfkill >/dev/null 2>&1; then
    rfkill unblock bluetooth 2>/dev/null && c_grn "rfkill unblock bluetooth 完成"
fi

# c) 用 btattach 把 tty 挂到 BlueZ（H4）
if [ -c "$BTNODE" ] && [ ! -d /sys/class/bluetooth/hci0 ]; then
    if command -v btattach >/dev/null 2>&1; then
        nohup btattach -B "$BTNODE" -P h4 >/dev/null 2>&1 &
        sleep 2
        c_grn "btattach -B $BTNODE -P h4 已启动"
    else
        c_ylw "未找到 btattach（bluez 未装？）。手动挂载：btattach -B $BTNODE -P h4"
    fi
fi

echo
c_grn "==== 装载结束，开始检查 ===="

echo "--- SDIO 设备（期望有 mmc1 上的 func）---"
ls /sys/bus/sdio/devices 2>/dev/null || echo "(无 /sys/bus/sdio/devices)"

echo "--- 芯片/固件关键日志（期望 chipid: 0x56630001、sdiohal:probe ok）---"
dmesg | grep -iE "uwe|sprd|wcn|chipid|sdiohal|firmware" | tail -n 40

echo "--- wlan0 ---"
if ip link show wlan0 >/dev/null 2>&1; then
    c_grn "wlan0 已出现"
    ip -br link show wlan0
else
    c_red "没有 wlan0：请看上面日志里的 chipid / firmware / sdiohal 行"
fi

echo "--- 蓝牙 ---"
echo "tty 节点：$(ls -l /dev/ttyBT* 2>/dev/null | tr '\n' ' ' || echo '无 /dev/ttyBT0')"
if command -v rfkill >/dev/null 2>&1; then
    rfkill list bluetooth 2>/dev/null | tr '\n' ' ' && echo
fi
if [ -d /sys/class/bluetooth/hci0 ]; then
    c_grn "hci0 已出现；可用 'bluetoothctl list' 或 'btmgmt -i 0 power on'"
else
    c_red "尚无 hci0，按顺序排查："
    c_red "  1) ls /dev/ttyBT0 —— 没有说明 sprdbt_tty 没真正加载，看 dmesg 有没有 Oops"
    c_red "  2) rfkill list bluetooth —— Soft blocked: yes 就执行 rfkill unblock bluetooth"
    c_red "  3) 手动挂载：btattach -B /dev/ttyBT0 -P h4   （需 bluez 的 btattach）"
    c_red "  4) 仍不行：dmesg | tail -50 看 HCI/uart 报错，整段发回"
fi
