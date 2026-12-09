#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# 把 6.18 内核模块目录打成可解进 rootfs 的 modules.tar.gz。
#
# 产物层级固定为 lib/modules/<release>/...，因此目标端可直接：
#     tar -xzf modules.tar.gz -C /             # 板端（或已挂载的 rootfs 根）
#     tar -xzf modules.tar.gz -C /path/rootfs  # 在别处做 rootfs 时
#
# 用法：
#   ./make-modules-tar.sh <模块来源> <输出 modules.tar.gz> [--release 6.18.67-mediabox_q7]
#
# <模块来源> 支持三种形态，脚本自动识别：
#   1) /usr/lib/modules 那样的父目录（下面直接是 6.18.67-mediabox_q7 等 release 目录）；
#   2) 某个 rootfs / 系统根（下面有 lib/modules/）；
#   3) 直接就是 6.18.67-mediabox_q7 这个 release 目录。
#
# 只打包选中的那一个 release，同级的其它 release（例如别的机型的 6.18.67-xxx，
# 或 7.4 线的 7.4.0-rc3-xxx）不会被带进来。
set -Eeuo pipefail

usage() { awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "$0"; }

[ $# -ge 2 ] || { usage; exit 2; }

SRC=$1
OUT=$2
shift 2
RELEASE=""
while [ $# -gt 0 ]; do
    case "$1" in
        --release) RELEASE=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "::error::未知参数: $1" >&2; exit 2 ;;
    esac
done

die() { echo "::error::$1" >&2; exit 1; }
[ -d "$SRC" ] || die "模块来源不存在: $SRC"

is_release_dir() { [ -n "$(find "$1" -maxdepth 2 -name '*.ko' -print -quit 2>/dev/null)" ] || [ -d "$1/kernel" ]; }

# --- 定位 release 所在的那一层 ---
RELDIR=""
POOL=""
if is_release_dir "$SRC"; then
    RELDIR=$SRC
    POOL=$(dirname "$SRC")
elif [ -d "$SRC/lib/modules" ]; then
    POOL=$SRC/lib/modules
elif [ -d "$SRC/modules" ] && [ ! -d "$SRC/kernel" ]; then
    POOL=$SRC/modules
else
    POOL=$SRC
fi

if [ -z "$RELDIR" ]; then
    [ -d "$POOL" ] || die "找不到模块目录（试过 $SRC / $SRC/lib/modules）"
    if [ -n "$RELEASE" ]; then
        RELDIR=$POOL/$RELEASE
    else
        for d in "$POOL"/*; do
            [ -d "$d" ] || continue
            if is_release_dir "$d"; then RELDIR=$d; break; fi
        done
    fi
fi
[ -n "$RELDIR" ] && [ -d "$RELDIR" ] || die "$SRC 下找不到内核 release 目录，请用 --release 指定"
RELEASE=$(basename "$RELDIR")

echo "release   : $RELEASE"
echo "来源目录  : $RELDIR"

KO_COUNT=$(find "$RELDIR" -type f -name '*.ko' | wc -l)
[ "$KO_COUNT" -gt 0 ] || die "$RELDIR 下没有任何 .ko，疑似不是模块目录"
echo "模块数    : $KO_COUNT，体积 $(du -sh "$RELDIR" | awk '{print $1}')"

# 同级其它 release 只做提示，不会被打进包
for d in "$POOL"/*; do
    [ -d "$d" ] || continue
    b=$(basename "$d")
    [ "$b" = "$RELEASE" ] && continue
    is_release_dir "$d" && echo "跳过同级  : $b（未打进包）"
done

# 架构校验：ELF64 小端 AArch64。
# 字节 0..3 魔数 7f454c46，4 class=02(64-bit)，5 data=01(小端)；
# e_machine 在字节 18..19，小端读出为 b7 00（EM_AARCH64=0xB7）。
# 不校验 e_type(16..17)：重定位 .ko 多为 01(REL)，硬编码会误报。
BAD=0
while IFS= read -r ko; do
    hdr=$(od -An -tx1 -N20 "$ko" | tr -d ' \n')
    magic=${hdr:0:12}          # 7f454c46 02 01 + 填充
    machine=${hdr:36:4}        # 字节18..19 -> hex 第36..39 字符
    if [ "$magic" != '7f454c460201' ] || [ "$machine" != 'b700' ]; then
        echo "::warning::架构可疑: ${ko#$RELDIR/}"
        BAD=$((BAD + 1))
    fi
done < <(find "$RELDIR" -type f -name '*.ko')
if [ "$BAD" -eq 0 ]; then
    echo "架构校验  : 全部 $KO_COUNT 个 .ko 均为 AArch64"
else
    echo "架构校验  : 有 $BAD 个模块架构可疑（已列出，未剔除）"
fi

# --- 打包 ---
if [ -f "$RELDIR/modules.dep" ]; then
    echo "依赖表    : 已随目录带上 modules.dep"
else
    echo "依赖表    : 目录里没有 modules.dep，首次开机请在目标端执行 depmod -a"
fi

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/lib/modules"
cp -a "$RELDIR" "$STAGE/lib/modules/$RELEASE"

mkdir -p "$(dirname "$OUT")"
tar --owner=0 --group=0 --numeric-owner -czf "$OUT" -C "$STAGE" lib

echo "已生成    : $OUT（$(stat -c%s "$OUT") 字节）"
tar -tzf "$OUT" | sed -n '1,4p'
echo "... 共 $(tar -tzf "$OUT" | wc -l) 个条目"
echo
echo "目标端解包（二选一）："
echo "  tar -xzf $(basename "$OUT") -C /             # 板端直接解到 /lib/modules/"
echo "  tar -xzf $(basename "$OUT") -C <rootfs 根>   # 在别处做 rootfs 时"
echo "随后如需重建依赖：depmod -a $RELEASE"
