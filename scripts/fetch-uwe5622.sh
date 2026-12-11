#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# 拉取并预处理 UNISOC UWE5621DS 树外无线驱动（CoreELEC/uwe5631-aml 源，
# 走 Goke + GK6323AB 分支），使其能在 mainline linux-6.18.y 上编译。
#
# 用法：
#   ./scripts/fetch-uwe5622.sh                拉取到 drivers-external/uwe5621/ 并打补丁
#   ./scripts/fetch-uwe5622.sh --check        只报告会改什么，不动任何文件
#   ./scripts/fetch-uwe5622.sh --ref REF      指定分支/tag（默认 linux-5.15）
#   ./scripts/fetch-uwe5622.sh --dest DIR     指定目标目录
#   ./scripts/fetch-uwe5622.sh --repo URL     指定驱动仓库
#
# 环境变量：UWE5622_REPO / UWE5622_REF / UWE5622_DEST
#
# 为什么用 CoreELEC 这一份，而不是上游 armbian/uwe5622：
#   上游只有全志（AW）/瑞芯微（RK）平台分支，GK6323 上 marlin_chip_en()
#   走 dummy 分支、芯片不上电，表现为 marlin download timeout / chipid = 0 /
#   sprdwl_ng 段错误。CoreELEC/uwe5631-aml 带完整 Goke 分支
#   （CFG_GK_WIFI_DEVICE_UWE5621=y）+ GK6323AB 子分支（关 ADMA、开
#   INBAND_INT 与 512 块），且已在其 PORTING_NOTES 记录真机
#   chipid 0x56630001、sdiohal:probe ok。
#   分支固定 linux-5.15。远端默认分支（HEAD）就是它，本仓补丁按它的源码写；
#   master 是更早一代（固件名 / cfg80211 开关 / unisoc 路径都不同），不要拿它。
#
# 本脚本做四件事：拉取源码 -> 打 mainline 适配补丁 -> 校验适配已落盘
# -> 打印固件与加载指引。
# 不做交叉编译；编译由 scripts/build-kernel.sh 或 CI 负责（见 README.uwe5621ds.md）。
set -Eeuo pipefail

ROOT=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

UWE5622_REPO=${UWE5622_REPO:-https://github.com/CoreELEC/uwe5631-aml}
# 分支固定 linux-5.15：远端默认分支（HEAD）就是它，本仓补丁按它的源码写。
# master 是更早一代：固件名做成「子目录写进 WCN_FW_NAME」（"unisoc/wcnmodem.bin"），
# 没有 WCN_FW_REQUEST_NAME，也没有 rf_marlin3.c / dbg_ini_util.c 的
# /lib/firmware/unisoc 路径和 Amlogic 5.15 backport 开关；套本仓补丁会多处不匹配，
# 固件路径也改不到 uwe5621ds，芯片仍加载不到固件。
UWE5622_REF=${UWE5622_REF:-linux-5.15}
DEST=${UWE5622_DEST:-$ROOT/drivers-external/uwe5621}
FW_DIR=${UWE5622_FW_DIR:-uwe5621ds}
FW_NAME=${UWE5622_FW_NAME:-wcnmodem.bin}
FW_INI=${UWE5622_FW_INI:-wifi_56630001_3ant.ini}

CHECK=0
usage() {
    sed -n '3,24p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}
while [[ $# -gt 0 ]]; do
    case "$1" in
        --check) CHECK=1; shift ;;
        --dest)  DEST=${2:?}; shift 2 ;;
        --ref)   UWE5622_REF=${2:?}; shift 2 ;;
        --repo)  UWE5622_REPO=${2:?}; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "未知参数：$1（-h 查看用法）" >&2; exit 2 ;;
    esac
done

say()  { printf '%s\n' "$*"; }
warn() { printf '警告：%s\n' "$*" >&2; }
step() { printf '\n== %s\n' "$*"; }

[[ $CHECK -eq 1 ]] && say "（--check 模式：只报告，不改任何文件）"

# ---------------------------------------------------------------------------
# 1. 拉取驱动
# ---------------------------------------------------------------------------
step "1/5 拉取驱动：$UWE5622_REPO ($UWE5622_REF) -> $DEST"

if [[ $CHECK -eq 0 ]]; then
    command -v git >/dev/null || { echo "缺少 git，请先安装" >&2; exit 1; }
fi

if [[ -d "$DEST/.git" ]]; then
    say "  目录已是 git 仓库，做增量更新"
    [[ $CHECK -eq 1 ]] && say "  [check] 将执行：git -C $DEST fetch && git checkout $UWE5622_REF && git pull --ff-only"
    if [[ $CHECK -eq 0 ]]; then
        git -C "$DEST" fetch --all --tags --prune
        git -C "$DEST" checkout "$UWE5622_REF"
        git -C "$DEST" pull --ff-only || warn "增量更新未快进（本地有改动？），继续用当前内容"
    fi
elif [[ -d "$DEST" && -n "$(ls -A "$DEST" 2>/dev/null | grep -v '^\.gitkeep$' || true)" ]]; then
    say "  目标目录已有内容但非 git 仓库，按"用户自备源码"处理，跳过拉取"
    say "  （如需重新拉取，请先清空 $DEST）"
else
    # 目标不存在，或只含 .gitkeep 之类的占位文件。
    # git clone 会拒绝"目标已存在且非空"，所以先克隆到临时目录，再整体搬入。
    [[ $CHECK -eq 1 ]] && say "  [check] 将执行：git clone --branch $UWE5622_REF $UWE5622_REPO $DEST"
    if [[ $CHECK -eq 0 ]]; then
        command -v git >/dev/null || { echo "缺少 git，请先安装" >&2; exit 1; }
        mkdir -p "$(dirname -- "$DEST")"
        tmp=$(mktemp -d "$(dirname -- "$DEST")/.uwe5621.clone.XXXXXX")
        rmdir "$tmp"
        git clone --branch "$UWE5622_REF" "$UWE5622_REPO" "$tmp"
        rm -rf "$DEST"
        mv "$tmp" "$DEST"
        say "  已克隆到 $DEST"
    fi
fi

# ---------------------------------------------------------------------------
# 2. 结构自检（CoreELEC 布局：BSP/ + WIFI/ + BT/tty-sdio/）
# ---------------------------------------------------------------------------
step "2/5 校验目录结构"
for sub in BSP WIFI; do
    if [[ -d "$DEST/$sub" ]]; then
        say "  找到 $sub/"
    else
        warn "未找到 $DEST/$sub（驱动目录名可能已变，请人工核对）"
    fi
done
[[ -d "$DEST/BT/tty-sdio" ]] && say "  找到 BT/tty-sdio/（蓝牙）" \
    || say "  未找到 BT/tty-sdio/（蓝牙可选，不影响 Wi-Fi）"
[[ -f "$DEST/BSP/fw/$FW_NAME" ]] \
    && say "  源内自带固件 BSP/fw/$FW_NAME（可直接拷进 rootfs）" \
    || say "  源内未见 BSP/fw/$FW_NAME（固件另放 rootfs 的 /lib/firmware/$FW_DIR/ 即可）"

# ---------------------------------------------------------------------------
# 3. 打 mainline 6.18 适配补丁（见 README.uwe5621ds.md §5）
# ---------------------------------------------------------------------------
step "3/5 打 mainline 适配补丁（6.18 / 7.x）"
# 补丁缺失/未匹配一律硬失败：以前这里只 warn，脚本带着「未适配的源码」继续
# 往下走，编译期才在 platform/wcn_boot.c:22 甩出
#   fatal error: linux/of_gpio.h: No such file or directory
# 看起来像内核头文件的问题，实际是补丁根本没跑。宁可在这一步就说清楚。
PATCHER="$ROOT/scripts/patch-uwe5621-mainline.py"
if [[ ! -f "$PATCHER" ]]; then
    echo "::error::缺少 $PATCHER —— 源码未经 mainline 适配，继续编译必然失败" >&2
    exit 1
fi
if [[ $CHECK -eq 1 ]]; then
    python3 "$PATCHER" "$DEST" --check || {
        echo "::error::适配补丁存在未匹配项（上游源码可能已改），见上" >&2
        exit 1
    }
else
    python3 "$PATCHER" "$DEST" || {
        echo "::error::适配补丁存在未匹配项（上游源码可能已改），见上；请核对 README §5 后重试" >&2
        exit 1
    }
fi

# ---------------------------------------------------------------------------
# 4. 适配自查（防「补丁静默没生效」）
# ---------------------------------------------------------------------------
step "4/5 校验适配已落盘"
VERIFY="$ROOT/scripts/verify-uwe5621-adaptation.sh"
if [[ -f "$VERIFY" ]]; then
    bash "$VERIFY" "$DEST" || exit 1
else
    warn "缺少 $VERIFY，跳过适配校验（建议补上，可把「补丁没生效」提前暴露成一步明确失败）"
fi

# ---------------------------------------------------------------------------
# 4. 指引
# ---------------------------------------------------------------------------
step "5/5 后续步骤"
cat <<EOF
固件放置（进 rootfs，不进 Image 也不进 modules.tar.gz）：只需以下两个文件
  /lib/firmware/${FW_DIR}/${FW_NAME}
  /lib/firmware/${FW_DIR}/${FW_INI}
  来源：本源码树 BSP/fw/${FW_NAME}，或原厂固件 /vendor/firmware、
  rootfs 的 lib/firmware/。也可放进 firmware-external/uwe5621/ 随仓库分发。

编码（前置：内核 defconfig 需含 CONFIG_RTC_CLASS=y，树外 sprdbt_tty.ko 引用 rtc_time64_to_tm）：
  ./scripts/build-kernel.sh      # 检测到 drivers-external/uwe5621/BSP/Makefile 会自动编 ko
  编译宏（Goke 分支，与 CoreELEC 一致）：
    CFG_GK_WIFI_DEVICE_UWE5621=y  CFG_GK_WIFI_GK6323AB=y
  产出三个模块：uwe5621_bsp_sdio.ko / sprdwl_ng.ko / sprdbt_tty.ko

板端加载时序（顺序不可颠倒，中间等 2~3 秒）：
  insmod uwe5621_bsp_sdio.ko ; sleep 3
  modprobe mac80211 cfg80211 ; insmod sprdwl_ng.ko
  insmod sprdbt_tty.ko ; modprobe hci_uart

成功判据：dmesg 出现 chipid: 0x56630001 与 sdiohal:probe ok，ip link 出现 wlan0。
详见同级 README.uwe5621ds.md。
EOF

say ""
say "完成。"
