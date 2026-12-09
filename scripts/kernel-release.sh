#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# 计算本仓统一的内核 / 模块版本串：<内核版本>-mediabox_q7
#   6.18 线：6.18.67-mediabox_q7
#   7.4  线：7.4.0-rc3-mediabox_q7
#
# ── 为什么板名只能放在内核版本「之后」──────────────────────────────
# depmod 只接受一种版本串形态。kmod 源码 tools/depmod.c 里：
#     static int is_version_number(const char *version)
#     {
#         unsigned int d1, d2;
#         return (sscanf(version, "%u.%u", &d1, &d2) == 2);
#     }
# 即「必须以 数字.数字 开头」。该函数在 kmod 28 与 kmod 34.4 中逐字相同，
# 属长期稳定约束；不满足就直接终止 make modules_install：
#     depmod: ERROR: Bad version passed mediabox_q7_6.18.67
#     make[2]: *** [scripts/Makefile.modinst:132: depmod] Error 1
# 所以「板名前置」的 mediabox_q7_6.18.67 不可用，板名只能作后缀：
# 6.18.67-mediabox_q7（sscanf 只解析最前面的 6.18，后面任意字符不参与校验）。
# 该形态与作者原版 6.18.67-cm311-5s 同构，一眼可辨同源内核 + 自定义板名。
#
# ── 为什么用「命令行接管 KERNELRELEASE」而不是 CONFIG_LOCALVERSION ──
# 若改用 .config 里 CONFIG_LOCALVERSION="-mediabox_q7"，release 串 =
# KERNELVERSION + setlocalversion 的 scm 后缀；本仓在构建前会把
# dts/defconfig 拷进源码树（树变脏），setlocalversion 可能追加 "+"，
# 版本串就变成 6.18.67-mediabox_q7+，随之污染 uname -r 与模块目录名。
# 命令行传入 KERNELRELEASE 时，顶层 Makefile 走
#     ifeq ($(origin KERNELRELEASE),file)
#     ... else filechk_kernel.release = echo $(KERNELRELEASE)
# 的 else 分支，该值被原样写进 include/config/kernel.release 与
# include/generated/utsrelease.h，于是 uname -r、模块 vermagic、
# /lib/modules/<release> 三者严格一致且完全可控。
# 因此 build-kernel.sh / CI 里每一次 make（含 modules_install）都要带
# KERNELRELEASE="$REL"；defconfig 里 CONFIG_LOCALVERSION 必须留空，
# 避免两处同时生效。
#
# 用法：
#   ./scripts/kernel-release.sh <内核源码树>
#   -> 6.18.67-mediabox_q7
#
# 板名可用环境变量 RELEASE_SUFFIX 覆盖（默认 mediabox_q7，兼容旧名
# RELEASE_PREFIX）。7.4 线共用本脚本，得到同构的 7.4.0-rc3-mediabox_q7。
set -Eeuo pipefail

KSRC=${1:?用法: kernel-release.sh <内核源码树>}
SUFFIX=${RELEASE_SUFFIX:-${RELEASE_PREFIX:-mediabox_q7}}

[ -d "$KSRC" ] || { echo "::error::内核源码树不存在: $KSRC" >&2; exit 1; }
[ -f "$KSRC/Makefile" ] || { echo "::error::$KSRC 下没有顶层 Makefile，不是内核源码树" >&2; exit 1; }

KVER=""
if command -v make >/dev/null 2>&1; then
    # 内核自带 target，且属无 .config 也可执行的集合
    KVER=$(make -s -C "$KSRC" kernelversion 2>/dev/null || true)
fi

if [ -z "$KVER" ]; then
    # 退路：按顶层 Makefile 的拼法读四个字段（KERNELVERSION 就是这么拼的）
    get() { sed -n "s/^$1[[:space:]]*=[[:space:]]*//p" "$KSRC/Makefile" | head -1; }
    V=$(get VERSION); P=$(get PATCHLEVEL); S=$(get SUBLEVEL); E=$(get EXTRAVERSION)
    [ -n "$V" ] && [ -n "$P" ] || {
        echo "::error::无法从 $KSRC/Makefile 解析 VERSION/PATCHLEVEL" >&2; exit 1; }
    KVER="$V.$P.$S$E"
fi

case "$KVER" in
    *[!0-9A-Za-z.\-+_]*)
        echo "::error::解析出的内核版本串含异常字符: $KVER" >&2; exit 1 ;;
esac

REL="${KVER}-${SUFFIX}"

# 自检：depmod 要求版本串以「数字.数字」开头，否则整套构建会在
# modules_install 的最后一步失败（Bad version passed）。
if [[ ! "$REL" =~ ^[0-9]+\.[0-9]+ ]]; then
    echo "::error::版本串 $REL 不以 数字.数字 开头，make modules_install 会被 depmod 拒绝（Bad version passed）" >&2
    exit 1
fi

echo "$REL"
