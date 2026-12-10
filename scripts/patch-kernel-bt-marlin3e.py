#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
#
# 给官方 linux-6.18.y 内核树打一个小补丁：让 UWE5621DS（Marlin3E）固件
# 不支持的两条 HCI 初始化命令被跳过，避免控制器 init 超时、hci0 无法就绪。
#
# 背景（参照 30395597/uwe5621ds-wifi-bt 的实测结论）：
#   * HCI_OP_WRITE_INQUIRY_MODE（opcode 0x0C45 = OGF 0x03 << 10 | OCF 0x0045）
#     Marlin3E 固件不响应，BlueZ 的 hci_sync 初始序列会一直等到
#     HCI_CMD_TIMEOUT（2 s）后失败 -> 控制器 init 失败 -> hci0 起不来。
#   * HCI_OP_WRITE_DEF_LINK_POLICY（opcode 0x080F = OGF 0x02 << 10 | OCF 0x000F）
#     芯片返回 EINVAL，同样让 init 序列报错。
#   该库用 kretprobe（skip_inq_mode.ko）拦这两个 net/bluetooth 静态函数强返 0，
#   原因是它只能用 ophub 预编译内核包、改不了源码。
#
#   本仓库是自编内核，能直接改源码，因此不必依赖 kprobes：
#   官方 linux-6.18.y（HiSilicon-Development）把 kprobes 的 Kconfig 裁掉了
#   （kernel/Kconfig.kprobes 不在树里，CONFIG_KPROBES 无法配置），
#   kretprobe 反而不可用。改为编译期跳过两条命令，行为与 kretprobe 等价，
#   且不引入任何外部 .ko。
#
# 改动两处：
#   1) net/bluetooth/hci_sync.c
#      - hci_write_inquiry_mode_sync() 的函数体用
#        #ifdef CONFIG_BT_SKIP_UWE5621DS_INIT_CMDS / #else / #endif 包裹，
#        开宏时直接 return 0。
#      - hci_setup_link_policy_sync() 同样处理。
#   2) net/bluetooth/Kconfig
#      - 新增 config BT_SKIP_UWE5621DS_INIT_CMDS（bool，默认 n）。
#
# 用法：
#   ./scripts/patch-kernel-bt-marlin3e.py <内核树路径>            应用补丁
#   ./scripts/patch-kernel-bt-marlin3e.py <内核树路径> --check    只报告会改什么
#
# 幂等：已打过就跳过，重复执行不会重复插入。
# 匹配失败（内核版本变化导致原文不符）会报错退出，不静默放过。
#
import argparse
import os
import sys

CFG = 'CONFIG_BT_SKIP_UWE5621DS_INIT_CMDS'

# (函数名, 该函数对应跳过的那条 HCI 命令) —— 顺序即报告顺序
TARGETS = [
    ('hci_write_inquiry_mode_sync',
     'HCI_OP_WRITE_INQUIRY_MODE（0x0C45）'),
    ('hci_setup_link_policy_sync',
     'HCI_OP_WRITE_DEF_LINK_POLICY（0x080F）'),
]

KCONFIG_ANCHOR = 'source "drivers/bluetooth/Kconfig"'

KCONFIG_BLOCK = f'''config BT_SKIP_UWE5621DS_INIT_CMDS
\tbool "Skip unsupported HCI init commands for UWE5621DS (Marlin3E)"
\tdepends on BT
\tdefault n
\thelp
\t  UWE5621DS (Marlin3E, SDIO Wi-Fi + BT combo) firmware does not
\t  answer HCI_OP_WRITE_INQUIRY_MODE (0x0C45) and rejects
\t  HCI_OP_WRITE_DEF_LINK_POLICY (0x080F). Both hang/abort the HCI
\t  init sequence, so hci0 never becomes ready. Say Y to skip these
\t  two init commands at compile time. Equivalent to the skip_inq_mode
\t  kretprobe of the 30395597/uwe5621ds-wifi-bt recipe, but built into
\t  the kernel and not requiring kprobes.

\t  If unsure, say N.

'''


def find_func_body(src, sig):
    """返回 (函数体开括号 index, 配对的闭括号 index)。"""
    i = src.find(sig)
    if i < 0:
        raise SystemExit(f'错误：找不到函数签名 {sig!r}，内核源码与本补丁不匹配')
    j = src.find('{', i)
    depth = 0
    k = j
    while k < len(src):
        c = src[k]
        if c == '{':
            depth += 1
        elif c == '}':
            depth -= 1
            if depth == 0:
                return j, k
        k += 1
    raise SystemExit(f'错误：{sig} 的括号不配对')


def patch_hci_sync(path, check):
    with open(path, encoding='utf-8') as f:
        src = f.read()

    changed = []
    for func, cmd in TARGETS:
        sig = f'static int {func}(struct hci_dev *hdev)\n'
        head = f'#ifdef {CFG}'
        # 已打过就跳过
        seg_start = src.find(sig)
        if seg_start >= 0 and src.find(head, seg_start, seg_start + len(sig) + 200) >= 0:
            print(f'  = {func}：已是打过补丁的形态，跳过')
            continue

        j, k = find_func_body(src, sig)
        note = (f'\t/* UWE5621DS（Marlin3E）固件不支持 {cmd}，会等到\n'
                f'\t * HCI_CMD_TIMEOUT 并把控制器 init 拖失败。\n'
                f'\t * 等价于 30395597/uwe5621ds-wifi-bt 的 skip_inq_mode kretprobe。\n'
                f'\t */\n'
                f'\treturn 0;\n'
                f'#else\n')
        # 开括号后插入 #ifdef...#else，闭括号前插入 #endif
        src = src[:j + 1] + '\n' + head + '\n' + note + src[j + 1:k] + '#endif\n' + src[k:]
        changed.append(func)
        print(f'  + {func}：已用 {CFG} 包裹函数体（开宏即跳过）')

    if changed and not check:
        with open(path, 'w', encoding='utf-8') as f:
            f.write(src)
    return bool(changed)


def patch_kconfig(path, check):
    with open(path, encoding='utf-8') as f:
        src = f.read()

    if f'config {CFG[7:]}' in src or f'config {CFG}' in src:
        print(f'  = net/bluetooth/Kconfig：已有 {CFG}，跳过')
        return False
    if KCONFIG_ANCHOR not in src:
        raise SystemExit(f'错误：net/bluetooth/Kconfig 里找不到锚点 {KCONFIG_ANCHOR!r}')

    src = src.replace(KCONFIG_ANCHOR, KCONFIG_BLOCK + KCONFIG_ANCHOR, 1)
    if not check:
        with open(path, 'w', encoding='utf-8') as f:
            f.write(src)
    print(f'  + net/bluetooth/Kconfig：新增 {CFG}')
    return True


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('kernel', help='linux-6.18.y 内核树路径')
    ap.add_argument('--check', action='store_true', help='只报告，不写文件')
    args = ap.parse_args()

    tree = os.path.abspath(args.kernel)
    hci = os.path.join(tree, 'net/bluetooth/hci_sync.c')
    kconf = os.path.join(tree, 'net/bluetooth/Kconfig')
    for p in (hci, kconf):
        if not os.path.isfile(p):
            raise SystemExit(f'错误：找不到 {p}，{tree} 不像是 linux-6.18.y 源码树')

    print(f'== 给内核树打 UWE5621DS 蓝牙 init 补丁（{"检查" if args.check else "应用"}）')
    print(f'   内核树：{tree}')
    a = patch_hci_sync(hci, args.check)
    b = patch_kconfig(kconf, args.check)

    if a or b:
        print(f'== 完成：{CFG} 需要在 defconfig 里置 y 才生效')
    else:
        print('== 无需改动（补丁已应用）')


if __name__ == '__main__':
    main()
