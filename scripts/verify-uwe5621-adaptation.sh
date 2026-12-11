#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# 校验树外 UWE5621DS 无线驱动（CoreELEC/uwe5631-aml 源）是否已按
# mainline 6.18 / 7.x 适配到位。
#
# 为什么要有这一步
# ----------------
# scripts/fetch-uwe5622.sh 里的适配补丁一旦没生效（脚本没被调用、补丁脚本
# 缺失、上游源码改动导致某条规则匹配不上、拉取步骤被跳过……），编译只会在
# 几十秒后甩出一句
#     platform/wcn_boot.c:22:10: fatal error: linux/of_gpio.h: No such file or directory
# 看起来像「内核头文件有问题」，实际是「补丁根本没跑」。本脚本把这种静默
# 失效提前暴露成一步明确的失败：先按内容查残留标记，再让补丁脚本自己
# 以 --check 复述还有哪些项没落盘。
#
# 用法：
#   ./scripts/verify-uwe5621-adaptation.sh [驱动源码根目录]
#   默认：<仓库根>/drivers-external/uwe5621
#
# 退出码：
#   0 = 已适配到位，或驱动未拉取（视为「本步不适用」，不阻断内核本体构建）
#   1 = 驱动已拉取但未完成适配（此时继续构建必然编译失败，应中止）
set -Eeuo pipefail

ROOT=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
SRC=${1:-$ROOT/drivers-external/uwe5621}
PATCHER="$ROOT/scripts/patch-uwe5621-mainline.py"

# 驱动没拉下来（例如离线构建、或故意跳过无线）——本步不适用，直接放行。
if [[ ! -f "$SRC/BSP/Makefile" ]]; then
    echo "未拉取树外无线驱动（未见 $SRC/BSP/Makefile），跳过适配校验"
    exit 0
fi

fail=0

# ---------------------------------------------------------------------------
# 1) 未打补丁的裸包含：7.x 内核已删除 include/linux/of_gpio.h，
#    任何一行「行首就是 #include」的引用都会让编译当场 fatal error。
#    （打过补丁的位置写作缩进在 __has_include 分支里的 `#  include`，
#      行首不是 #include，因此不会被这里误判。）
# ---------------------------------------------------------------------------
bad=$(grep -rn '^#include <linux/of_gpio.h>' "$SRC" \
        --include='*.c' --include='*.h' 2>/dev/null || true)
if [[ -n "$bad" ]]; then
    echo "::error::适配补丁未生效：仍有未包裹的 <linux/of_gpio.h> 包含（7.x 上必然 fatal error）"
    printf '%s\n' "$bad" | sed 's/^/  /'
    fail=1
fi

# ---------------------------------------------------------------------------
# 2) 5.15 专属编译开关仍处于生效状态（应已被注释掉）。
#    这些开关会让驱动按 5.15 vendor 内核的接口编译，在 mainline 上必然报错。
# ---------------------------------------------------------------------------
bad=$(grep -rn '^[[:space:]]*ccflags-y.*-DWCN_\(FILLDIR_RETURNS_INT\|CFG80211_CH_SWITCH_NOTIFY_HAS_PUNCT_BITMAP\|CFG80211_HAS_MLO_LINK_ID\)' \
        "$SRC/BSP/Makefile" "$SRC/WIFI/Makefile" 2>/dev/null || true)
if [[ -n "$bad" ]]; then
    echo "::error::适配补丁未生效：5.15 专属编译开关仍在生效（mainline 上必然编译失败）"
    printf '%s\n' "$bad" | sed 's/^/  /'
    fail=1
fi

# ---------------------------------------------------------------------------
# 3) 兜底：让补丁脚本自己以 --check 复述。--check 恒返回 0，所以看的是
#    输出里还有没有「> 将改」——凡是还有待改项，就说明这份源码没打到位。
# ---------------------------------------------------------------------------
if [[ -f "$PATCHER" ]]; then
    out=$(python3 "$PATCHER" "$SRC" --check 2>&1 || true)
    pending=$(printf '%s\n' "$out" | grep -c '> 将改' || true)
    if [[ "${pending:-0}" -gt 0 ]]; then
        echo "::error::适配补丁仍有 ${pending} 项未落盘："
        printf '%s\n' "$out" | grep '> 将改' | sed 's/^/  /'
        fail=1
    fi
    unmatched=$(printf '%s\n' "$out" | grep -c '未匹配' || true)
    if [[ "${unmatched:-0}" -gt 0 ]]; then
        echo "::error::适配补丁有 ${unmatched} 项匹配不上上游源码（上游可能已改动）："
        printf '%s\n' "$out" | grep '未匹配' | sed 's/^/  /'
        fail=1
    fi
else
    echo "::error::缺少 $PATCHER，无法完成/核对适配补丁"
    fail=1
fi

if [[ $fail -ne 0 ]]; then
    echo "树外无线驱动未完成 mainline 适配 —— 已中止，避免带出一个必然编译失败的内核包。"
    echo "请确认：①仓库里 scripts/patch-uwe5621-mainline.py 是最新版；"
    echo "        ②scripts/fetch-uwe5622.sh 的「打补丁」一步确实执行了（--check 可预演）。"
    exit 1
fi

echo "树外无线驱动适配校验通过：of_gpio.h / strncpy / umh / cfg80211 等适配均已就位。"
