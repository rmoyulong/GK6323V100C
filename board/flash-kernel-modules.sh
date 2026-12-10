#!/usr/bin/env bash
# ============================================================================
# GK6323V100C / 数码视讯 MediaBox Q7 —— 板端换内核与模块（大分区 5 分区版）
#
# 沿用你原来的做法：解包 -> 换 /lib/modules/<release> -> dd 写 p4。
# 在此基础上补四处防线，都是为了"包不对时别把板子弄成没有模块可加载"：
#   1) 先验包完整性，通过了才动系统文件
#      （原脚本没有 set -e：tar 失败也会继续 rm -rf，会把模块全清掉且没得补）；
#   2) 比对包内 release 与 uname -r，不一致立即停
#      （模块落到内核不认的目录 = 白装，还查不出原因）；
#   3) 只删目标 release 目录，不再 rm -rf /usr/lib/modules/*
#      （那是把机器上所有 release 的模块一起清掉，连回滚余地都没有）；
#   4) 写 p4 前查 BUILD-INFO 机型与 kernel.img 体积，写完回读比对，并留 kernel.bak.img。
#
# 用法：
#   bash flash-kernel-modules.sh <gk6323v100c-6.18.67-mediabox_q7.tar.gz> [选项]
#
# 选项：
#   --kernel        连 p4 内核一起写（只修蓝牙 H4 时不需要，见下）
#   --release REL   覆盖 release 比对值（默认取 uname -r）
#   --dry-run       只做校验并打印清单，不碰系统
#
# 说明：
#   * 板子上直接是 root，本脚本不使用 sudo；你板子现在 /usr/bin/sudo 正好是坏的，
#     去掉 sudo 之后这脚本至少能跑起来。
#   * 蓝牙 H4 的改动落在 hci_uart.ko（模块）里，所以"换模块"是必须的；
#     只重刷 p4 而不换模块，蓝牙依旧出不来。
# ============================================================================
set -Eeuo pipefail

PKG=""
WITH_KERNEL=0
DRY=0
REL=""

usage() {
    sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --kernel)  WITH_KERNEL=1; shift ;;
        --dry-run) DRY=1; shift ;;
        --release) REL=${2:?--release 后面要跟 release 名}; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        -*)        echo "未知参数: $1" >&2; exit 2 ;;
        *)         PKG=$1; shift ;;
    esac
done

say()  { printf '\n\033[1;32m== %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m-- %s\033[0m\n' "$*"; }
die()  { printf '\n\033[1;31m!! %s\033[0m\n' "$*" >&2; exit 1; }

[ -n "$PKG" ] || { usage; exit 2; }
[ "$DRY" = 1 ] || [ "$(id -u)" = 0 ] || die "请用 root 运行（板子上本来就是 root，不需要 sudo）"
[ -f "$PKG" ] || die "找不到包：$PKG"

REL=${REL:-$(uname -r)}
MODROOT=/usr/lib/modules
P4=/dev/mmcblk0p4
P4_LIMIT=$((16 * 1024 * 1024))          # 大分区 p4 固定 16 MiB
BK_MOD=/home/modules.bak."$REL"         # 旧模块备份（留在 /home，不进临时目录）
BK_K=/home/kernel.bak.img               # 旧 p4 备份

PKG_DIR=$(cd "$(dirname "$PKG")" && pwd)
WORK=$(mktemp -d "$PKG_DIR/.gk-flash.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

say "1/5 校验包完整性"
gzip -t "$PKG" || die "gzip 校验失败，包不完整。重新下载，别拿损坏的包去动系统文件。"
tar -tzf "$PKG" >/dev/null || die "tar 读不出目录表，包有问题"
tar -xzf "$PKG" -C "$WORK"
echo "  已解到 $WORK"

say "2/5 核对包内结构与 release"
[ -d "$WORK/modules/lib/modules/$REL" ] || {
    warn "包内现有 release：$(ls "$WORK/modules/lib/modules" 2>/dev/null | tr '\n' ' ')"
    die "包内没有 $REL，与当前内核（uname -r = $REL）对不上，停手。"
}
if [ -f "$WORK/modules/lib/modules/$REL/modules.dep" ]; then
    echo "  含 modules.dep（打包时已 depmod），板端仍会再 depmod 一次"
else
    warn "包内没有 modules.dep，板端会现场 depmod 生成"
fi
for ko in uwe5621_bsp_sdio sprdwl_ng sprdbt_tty; do
    [ -f "$WORK/modules/lib/modules/$REL/extra/uwe5621/$ko.ko" ] \
        || warn "缺 extra/uwe5621/$ko.ko（无线/蓝牙要用到）"
done
if [ -f "$WORK/BUILD-INFO.txt" ]; then
    echo "  BUILD-INFO："
    sed 's/^/    /' "$WORK/BUILD-INFO.txt"
    grep -qi 'mediabox-q7' "$WORK/BUILD-INFO.txt" \
        || warn "BUILD-INFO 里没看到 mediabox-q7，先确认这份包是给 Q7 的（1 GiB），别把 2G 朝歌那份刷进来"
fi

say "3/5 核对内核镜像"
if [ "$WITH_KERNEL" = 1 ]; then
    [ -f "$WORK/kernel.img" ] || die "包里没有 kernel.img，去掉 --kernel 只换模块即可"
    SZ=$(stat -c %s "$WORK/kernel.img")
    echo "  kernel.img = $SZ 字节（$((SZ / 1024 / 1024)) MiB）"
    [ "$SZ" -le "$P4_LIMIT" ] || die "超过 p4 的 $((P4_LIMIT / 1024 / 1024)) MiB，写进去会被截断"
    [ "$SZ" -eq "$P4_LIMIT" ] || warn "不是正好 16 MiB，p4 尾部会留下旧数据（一般无害）"
    if [ ! -b "$P4" ]; then
        if [ "$DRY" = 1 ]; then
            warn "$P4 在当前环境不存在（dry-run 继续；实机上是 eMMC 的 kernel 分区）"
        else
            die "$P4 不存在"
        fi
    fi
else
    echo "  未加 --kernel：只换模块。蓝牙 H4 的改动就在模块里，p4 不用动。"
fi

say "4/5 替换模块（release = $REL）"
if [ "$DRY" = 1 ]; then
    echo "  [dry-run] 会先把 $MODROOT/$REL 备份到 $BK_MOD"
    echo "  [dry-run] 再删 $MODROOT/$REL，用包内同路径覆盖，最后 depmod -a $REL"
else
    if [ -d "$MODROOT/$REL" ]; then
        rm -rf "$BK_MOD"
        cp -a "$MODROOT/$REL" "$BK_MOD"
        echo "  旧模块已备份到 $BK_MOD"
    fi
    rm -rf "${MODROOT:?}/$REL"
    cp -a "$WORK/modules/lib/modules/$REL" "$MODROOT/$REL"
    echo "  已覆盖 $MODROOT/$REL"
    depmod -a "$REL"
    echo "  已 depmod -a $REL"
fi

say "5/5 写 p4"
if [ "$WITH_KERNEL" = 1 ]; then
    if [ "$DRY" = 1 ]; then
        echo "  [dry-run] dd $P4 -> $BK_K 备份"
        echo "  [dry-run] dd $WORK/kernel.img -> $P4"
        echo "  [dry-run] 回读 $P4 与 kernel.img 比对"
    else
        dd if="$P4" of="$BK_K" bs=1M conv=fsync status=none
        echo "  旧 p4 已备份到 $BK_K"
        dd if="$WORK/kernel.img" of="$P4" bs=1M conv=fsync
        N=$((SZ / 512))
        if dd if="$P4" bs=512 count="$N" status=none | cmp -n "$SZ" - "$WORK/kernel.img"; then
            echo "  p4 回读与 kernel.img 完全一致"
        else
            die "p4 回读不一致，别重启！先用备份回写：dd if=$BK_K of=$P4 bs=1M conv=fsync"
        fi
    fi
else
    echo "  跳过（未加 --kernel）。p4 保持原样。"
fi

sync
say "完成"
if [ "$DRY" = 1 ]; then
    echo "  以上为 dry-run，系统文件一个都没动。"
else
    echo "  重启：reboot"
    echo "  重启后验收：ls /sys/class/bluetooth/ ; bluetoothctl list ; dmesg | grep -i 'HCI UART'"
    echo "  回滚模块：rm -rf $MODROOT/$REL && cp -a $BK_MOD $MODROOT/$REL && depmod -a $REL"
    if [ "$WITH_KERNEL" = 1 ]; then
        echo "  回滚内核：dd if=$BK_K of=$P4 bs=1M conv=fsync"
    fi
fi
