#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""在 CoreELEC/uwe5631-aml 无线驱动源码上打 mainline linux-6.18.y 适配补丁（幂等）。

为什么需要这些补丁
------------------
CoreELEC 的 uwe5631-aml 同时面向 Amlogic 平台（含其 5.15 定制内核）与
Android common16-6.12。它的 Makefile 默认打开若干「给 5.15 vendor 内核
backport」的强制开关，而本项目跑的是 mainline linux-6.18.y，这些开关在
6.18 上会直接导致编译失败：

  1. BSP/Makefile  -DWCN_FILLDIR_RETURNS_INT
     6.18 的 filldir_t 返回 bool（include/linux/fs.h），强制 int 版
     find_callback 会「函数指针类型不兼容」编译失败。
  2. WIFI/Makefile -DWCN_CFG80211_CH_SWITCH_NOTIFY_HAS_PUNCT_BITMAP
     6.18 的 cfg80211_ch_switch_notify 只有 3 个参数，强制 4 参调用
     会「too many arguments」编译失败。
  3. WIFI/Makefile -DWCN_CFG80211_HAS_MLO_LINK_ID
     6.18 的 cfg80211_ops 本就带 MLO link_id，wcn_kcompat.h 的
     `#elif LINUX_VERSION_CODE >= 6.1` 已自动提供，强制多余。

另外 Goke + GK6323AB 分支（本板所走分支）引用了两个原厂私有符号，
mainline 无实现，必须抹平：

  4. gokechip_chip_power() / mmc_sdio_set_detect()

固件路径需要补丁：CoreELEC 源的固件搜索根与 request_firmware 名都写死
/lib/firmware/unisoc/（BSP/platform/wcn_boot.c 的 UNISOC_FW_PATH_DEFAULT
与 WCN_FW_REQUEST_NAME、WIFI/dbg_ini_util.c 的 wifi_dbg.ini），与本项目
rootfs 约定的 /lib/firmware/uwe5621ds/ 不一致，须改回 uwe5621ds，否则
request_firmware 找不到固件、报 marlin download timeout。

  5. 固件路径 unisoc -> uwe5621ds（wcn_boot.c / rf_marlin3.c / dbg_ini_util.c）

以下八组是 mainline 6.11~6.18 相对 5.15 又发生的变化，CoreELEC 源没覆盖
（第 13 组是运行期缺陷，其余为编译期/链接期）：

  6. MODULE_IMPORT_NS 参数须为字符串字面量（6.13 起；wcn_boot.c / wl_core.c）
  7. del_timer()/del_timer_sync() -> timer_delete()/timer_delete_sync()（6.15 移除旧名）
  8. from_timer() -> timer_container_of()（6.16 改名）
  9. cfg80211_ops::set_wiphy_params 增 int radio_idx 形参（6.17）
 10. wakeup_source 四个旧函数（create/add/remove/destroy）被删除，6.11 起只留
     wakeup_source_register(dev, name) / wakeup_source_unregister(ws)
     （BSP/platform/wcn_txrx.c、BSP/sdio/sdiohal_common.c、BSP/sleep/sdio_int.c）
 11. mmc_power_up()/mmc_power_off() 不再是公共/导出 API（6.x），
     sdiohal_resume() 里的主机电源循环在 mainline 上无法调用
     （BSP/sdio/sdiohal_main.c；该段只在系统 resume 时触发）
 12. sched_setscheduler() 自 5.9 起不再对模块导出，改用 sched_set_fifo()/
     sched_set_fifo_low()（BSP/sdio/sdiohal_tx.c、sdiohal_rx.c、WIFI/rx_msg.c、
     WIFI/tx_msg.c；BSP/usb/ 与 BSP/pcie/ 的同类调用不在 SDIO 编译范围，保持原样）
 13. BT/tty-sdio/tty.c 的 mtty_match_table 缺全零终止项（运行期缺陷）：
     of_match_node() 靠全零项判断表尾，缺了会沿 .rodata 越界读，踩到模块分配末尾
     之外的未映射页就在 of_match_node/platform_match 处 Oops —— 装载 sprdbt_tty 时崩。

 14. include/linux/of_gpio.h 被新内核删除（约 7.0-rc1 之后的 "Remove
     <linux/of_gpio.h>" 系列），而驱动里 9 个文件无条件包含它：
     在 6.18 上该头只剩 of_get_named_gpio() 一行声明，7.x 上内核连同这个符号
     一起移除 → 编译当场 fatal error: linux/of_gpio.h: No such file or directory。
     做法：按内核是否还提供该头自适应（__has_include）；7.x 起改用
     include/linux/gpio/legacy.h —— gpio_request()/gpio_direction_*()/
     gpio_to_irq()/gpio_is_valid()/gpio_free() 这些传统消费端接口的新家
     （CONFIG_GPIOLIB_LEGACY，drivers/gpio/Kconfig 里 def_bool y 默认开）。
     驱动真正编进 ko 的代码只用这些旧接口，of_get_named_gpio() 的调用点
     全部落在未启用的 CONFIG_WCN_PARSE_DTS 分支，不参与编译。

 15. strncpy() 被内核移除（7.2 起），驱动 8 个文件 15 处在调：
     按内核版本自适应补一个与旧内核 lib/string.c 逐字一致的 static inline
     strncpy()，7.1 及更早不定义。

 16. include/linux/kmod.h 不再包含 include/linux/umh.h（7.4 起；v7.3 及更早仍在）。
     call_usermodehelper() 与 UMH_WAIT_* 一直声明在 include/linux/umh.h 里，
     6.18 上驱动是顺 BSP/platform/mdbg_type.h -> <linux/module.h>
     -> <linux/kmod.h> -> <linux/umh.h> 这条间接链拿到声明的；7.4 砍掉末段
     （commit d6bfb4a05aff）后链断，编译报
       platform/rdc_debug.c:81:18: error: implicit declaration of function
       'call_usermodehelper' [-Werror=implicit-function-declaration]
       platform/rdc_debug.c:82:17: error: 'UMH_WAIT_PROC' undeclared
     做法：与第 14 条同一套自适应写法，凡出现 call_usermodehelper( 调用的文件
     都显式补一次 umh.h 的包含（老内核无此头时退回 kmod.h）。

 17. cfg80211_ops 若干回调的签名几经变动（7.1 设备参数 net_device* ->
     wireless_dev*、7.2 remain_on_channel 增 rx_addr、7.3 cookie 由 u64* 改按值、
     7.4 add/del_key 的 bool pairwise 改 enum nl80211_key_type），逐条按
     LINUX_VERSION_CODE 自适应；本板所用 7.4 上按新签名展开。设备参数差异收进
     WIFI/cfg80211.c 的 SPRDWL_CFG_DEV_PARAM / SPRDWL_CFG_NDEV_DECL /
     SPRDWL_CFG_DEVP 三个宏。

 18. 日志降噪（非适配必需，纯级别调整，不改功能与返回值）：sdiohal 的
     BITS/PageSize/order 打印误用 sdiohal_err（内容是编译期常量），del_key 的
     越界/空索引、cmdevt 取 vif 失败、main 的 peer ctx_id 不一致三处级别定为
     错误，均降为 info/debug。默认级别（sprdwl_debug_level=L_ERR、
     sdiohal_log_level=NORMAL）下不再输出，需要时提高级别仍可复现。

用法
----
  ./scripts/patch-uwe5621-mainline.py <源码根目录> [--check]
  --check  只报告会改什么，不落盘。
退出码 0 = 全部就位（含「已是目标态」），1 = 有未匹配项需人工核对。
"""
import os
import re
import sys


def main():
    argv = sys.argv[1:]
    positional = [a for a in argv if not a.startswith('--')]
    if len(positional) != 1:
        print(__doc__)
        return 2
    root = positional[0]
    check = '--check' in argv
    ok = True

    def patch(rel, old, new, label, count=1):
        nonlocal ok
        p = os.path.join(root, rel)
        if not os.path.exists(p):
            print(f'  ! 缺文件 {rel}（{label}）')
            ok = False
            return
        s = open(p, encoding='utf-8', errors='surrogateescape').read()
        if old not in s:
            if new in s:
                print(f'  = 已是目标态（幂等跳过）：{label}')
            else:
                print(f'  ? 未匹配到原文：{label}  ({rel})')
                ok = False
            return
        if check:
            print(f'  > 将改：{label}  ({rel})')
            return
        open(p, 'w', encoding='utf-8', errors='surrogateescape').write(
            s.replace(old, new, count))
        print(f'  + 已写入：{label}  ({rel})')

    def patch_token(rel, old, new, label):
        """整词替换，允许一个文件里出现多次；文件不含该词时视为通过。"""
        nonlocal ok
        p = os.path.join(root, rel)
        if not os.path.exists(p):
            print(f'  ! 缺文件 {rel}（{label}）')
            ok = False
            return
        s = open(p, encoding='utf-8', errors='surrogateescape').read()
        n = s.count(old)
        if n:
            if check:
                print(f'  > 将改 {n} 处：{label}  ({rel})')
                return
            open(p, 'w', encoding='utf-8', errors='surrogateescape').write(
                s.replace(old, new))
            print(f'  + 已写入 {n} 处：{label}  ({rel})')
        elif new in s:
            print(f'  = 已是目标态（幂等跳过）：{label}  ({rel})')
        else:
            print(f'  = 本文件不涉及：{label}  ({rel})')

    # P1: BSP/Makefile —— 去掉 filldir int 强制（6.18 是 bool）
    patch(
        'BSP/Makefile',
        '# filldir_t, comment the line back out.\n'
        'ccflags-y += -DWCN_FILLDIR_RETURNS_INT\n',
        '# filldir_t, comment the line back out.\n'
        '#\n'
        '# [mainline-6.18] 本行已注释：mainline 6.18 的 filldir_t 返回 bool\n'
        '# （include/linux/fs.h: typedef bool (*filldir_t)(struct dir_context *, ...)），\n'
        '# 而强制 -D 会让 wcn_parn_parser.c 选用 int 版 find_callback，编译期\n'
        '# 函数指针类型不兼容报错。注释掉后走源码里\n'
        '# `#elif LINUX_VERSION_CODE >= KERNEL_VERSION(5,1,0)` 的 bool 分支。\n'
        '#ccflags-y += -DWCN_FILLDIR_RETURNS_INT\n',
        'BSP/Makefile 去掉 -DWCN_FILLDIR_RETURNS_INT（6.18 filldir 返回 bool）')

    # P2: WIFI/Makefile —— 去掉两个 5.15 专属 cfg80211 开关
    patch(
        'WIFI/Makefile',
        'ccflags-y += -DWCN_CFG80211_HAS_MLO_LINK_ID\n'
        'ccflags-y += -DWCN_CFG80211_CH_SWITCH_NOTIFY_HAS_PUNCT_BITMAP\n',
        '# [mainline-6.18] 以下两行已注释，都是 CoreELEC Amlogic 5.15 内核的强制开关：\n'
        '#   -DWCN_CFG80211_CH_SWITCH_NOTIFY_HAS_PUNCT_BITMAP 让 cmdevt.c 按 4 参数调用\n'
        '#     cfg80211_ch_switch_notify(dev, chandef, link_id, punct_bitmap)，而 mainline\n'
        '#     6.18 的签名只有 3 参数（include/net/cfg80211.h），保留即 too many arguments。\n'
        '#   -DWCN_CFG80211_HAS_MLO_LINK_ID：mainline 6.18 的 cfg80211_ops 本就带 MLO\n'
        '#     link_id，wcn_kcompat.h 的 `#elif LINUX_VERSION_CODE >= 6.1` 自动提供，无需强制。\n'
        '#ccflags-y += -DWCN_CFG80211_HAS_MLO_LINK_ID\n'
        '#ccflags-y += -DWCN_CFG80211_CH_SWITCH_NOTIFY_HAS_PUNCT_BITMAP\n',
        'WIFI/Makefile 去掉两个 5.15 专属 cfg80211 开关')

    # P3: wcn_boot.c —— 去掉原厂私有符号 gokechip_chip_power
    patch(
        'BSP/platform/wcn_boot.c',
        'extern int gokechip_chip_power(void *pData, bool bBlocked);\n',
        '/* [mainline-6.18] gokechip_chip_power() 是原厂私有符号，mainline 无实现，\n'
        ' * 由下方 gk_gpio_set_value() 的空操作替代。 */\n',
        'wcn_boot.c 删除 gokechip_chip_power extern')
    patch(
        'BSP/platform/wcn_boot.c',
        'static unsigned int gk_gpio_set_value(unsigned int gpio, unsigned int value)\n'
        '{\n'
        '\tgokechip_chip_power(NULL, value ? 0 : 1);\n'
        '}\n',
        'static unsigned int gk_gpio_set_value(unsigned int gpio, unsigned int value)\n'
        '{\n'
        '\t/* [mainline-6.18] 原厂在此调 gokechip_chip_power()；mainline 无此符号。\n'
        '\t * 本板 WCN 上电由设备树 mmc-pwrseq(GPIO4_3) 完成，这里空操作。\n'
        '\t * 原函数本身缺 return，一并补齐。 */\n'
        '\t(void)gpio;\n'
        '\t(void)value;\n'
        '\treturn 0;\n'
        '}\n',
        'wcn_boot.c gk_gpio_set_value 改空操作')

    # P4: sdiohal_main.c —— 去掉原厂私有符号 mmc_sdio_set_detect
    patch(
        'BSP/sdio/sdiohal_main.c',
        'extern int mmc_sdio_set_detect(int sdio_det);\n',
        '/* [mainline-6.18] mmc_sdio_set_detect() 是原厂私有符号，mainline 无实现。 */\n',
        'sdiohal_main.c 删除 mmc_sdio_set_detect extern')
    patch(
        'BSP/sdio/sdiohal_main.c',
        'void sdiohal_set_card_present(bool enable)\n'
        '{\n'
        '\tsdiohal_info("%s enable:%d\\n", __func__, enable);\n'
        '\tmmc_sdio_set_detect(enable);\n'
        '}\n',
        'void sdiohal_set_card_present(bool enable)\n'
        '{\n'
        '\t/* [mainline-6.18] 原厂在此调 mmc_sdio_set_detect()；mainline 无此符号。\n'
        '\t * 本板 SDIO 在线检测由 dwmmc + mmc-pwrseq 负责，这里仅打日志。 */\n'
        '\tsdiohal_info("%s enable:%d\\n", __func__, enable);\n'
        '}\n',
        'sdiohal_main.c sdiohal_set_card_present 去调用')

    # P5: 固件路径 unisoc -> uwe5621ds
    # CoreELEC 源把固件搜索根与 request_firmware 名都写死 /lib/firmware/unisoc/，
    # 而本项目 rootfs 约定 /lib/firmware/uwe5621ds/。不改则 request_firmware()
    # 快路径（WCN_FW_REQUEST_NAME "unisoc/wcnmodem.bin"）与 filp_open 回退循环
    # 首候选（UNISOC_FW_PATH_DEFAULT）都指向不存在的目录，固件加载失败。
    # 只替换带目录前缀的串，避开 dts 属性名 "unisoc,uwe_bsp" 等。
    patch(
        'BSP/platform/wcn_boot.c',
        '/lib/firmware/unisoc',
        '/lib/firmware/uwe5621ds',
        'wcn_boot.c 固件搜索根 UNISOC_FW_PATH_DEFAULT 改 uwe5621ds', -1)
    patch(
        'BSP/platform/wcn_boot.c',
        'unisoc/wcnmodem.bin',
        'uwe5621ds/wcnmodem.bin',
        'wcn_boot.c request_firmware 名改 uwe5621ds/wcnmodem.bin', -1)
    patch(
        'BSP/platform/wcn_boot.c',
        'unisoc/wcnmodem_usb.bin',
        'uwe5621ds/wcnmodem_usb.bin',
        'wcn_boot.c request_firmware 名改 uwe5621ds/wcnmodem_usb.bin', -1)
    patch(
        'WIFI/rf_marlin3.c',
        '/lib/firmware/unisoc',
        '/lib/firmware/uwe5621ds',
        'rf_marlin3.c 板级 ini 默认目录 WIFI_BOARD_CFG_PATH 改 uwe5621ds', -1)
    patch(
        'WIFI/dbg_ini_util.c',
        '/lib/firmware/unisoc',
        '/lib/firmware/uwe5621ds',
        'dbg_ini_util.c wifi_dbg.ini 默认路径改 uwe5621ds', -1)

    # P6: MODULE_IMPORT_NS 参数改为字符串字面量（Linux 6.13 起）
    #   6.13（torvalds/linux@cdd30eb）把
    #     #define MODULE_IMPORT_NS(ns) MODULE_INFO(import_ns, __stringify(ns))
    #   改成
    #     #define MODULE_IMPORT_NS(ns) MODULE_INFO(import_ns, ns)
    #   即 ns 从「裸标识符」变成「字符串字面量」。继续写裸标识符，6.18 会把它
    #   展开成 `...="VFS_internal_..."` 的非法表达式，报
    #     error: expected ',' or ';' before 'VFS_internal_I_am_really_...'
    #   这个名字空间 import 本身仍需要（内核把 filp_open/kernel_read/
    #   kernel_write 挂在该名字空间下，不 import 会被 modpost 拒绝），只改写法。
    for rel in ('BSP/platform/wcn_boot.c', 'WIFI/wl_core.c'):
        patch(
            rel,
            'MODULE_IMPORT_NS(VFS_internal_I_am_really_a_filesystem_and_am_NOT_a_driver);',
            'MODULE_IMPORT_NS("VFS_internal_I_am_really_a_filesystem_and_am_NOT_a_driver");',
            'MODULE_IMPORT_NS 改字符串字面量（6.13+）')

    # P7/P8: timer API 改名
    #   mainline 6.15 移除 del_timer()/del_timer_sync()（改 timer_delete()/
    #   timer_delete_sync()），6.16 把 from_timer() 改名为 timer_container_of()。
    #   WIFI 侧这些调用都是无条件的（不在任何 <4.14 的 #else 分支内），6.18 无
    #   旧名、必须替换。setup_timer()/init_timer() 只出现在
    #   `#if LINUX_VERSION_CODE >= KERNEL_VERSION(4,14,0)` 的 #else（<4.14）
    #   分支，6.18 不编译那段，故保持原样。
    for rel in ('WIFI/cfg80211.c', 'WIFI/qos.c', 'WIFI/reorder.c'):
        patch_token(rel, 'del_timer_sync(', 'timer_delete_sync(',
                    'del_timer_sync -> timer_delete_sync（6.15 移除旧名）')
    for rel in ('WIFI/reorder.c', 'WIFI/tcp_ack.c'):
        patch_token(rel, 'del_timer(', 'timer_delete(',
                    'del_timer -> timer_delete（6.15 移除旧名）')
    for rel in ('WIFI/cfg80211.c', 'WIFI/qos.c', 'WIFI/reorder.c', 'WIFI/tcp_ack.c'):
        patch_token(rel, 'from_timer(', 'timer_container_of(',
                    'from_timer -> timer_container_of（6.16 改名）')

    # P9: cfg80211_ops::set_wiphy_params 增 int radio_idx 形参（6.17）
    #   mainline 6.17 起该回调签名变为
    #     (struct wiphy *wiphy, int radio_idx, u32 changed)
    #   驱动仍是 2 参版，会被 -Wincompatible-pointer-types 拒绝。
    patch(
        'WIFI/cfg80211.c',
        'static int sprdwl_cfg80211_set_wiphy_params(struct wiphy *wiphy, u32 changed)',
        'static int sprdwl_cfg80211_set_wiphy_params(struct wiphy *wiphy, int radio_idx,\n'
        '\t\t\t\t\t     u32 changed)',
        'set_wiphy_params 增 int radio_idx 形参（6.17）')

    # P10: wakeup_source API（mainline 6.11 起只保留 register/unregister）
    #   6.11 删除了 wakeup_source_create()/wakeup_source_destroy()/
    #   wakeup_source_add()/wakeup_source_remove()，只留
    #     struct wakeup_source *wakeup_source_register(struct device *dev,
    #                                                  const char *name);
    #     void wakeup_source_unregister(struct wakeup_source *ws);
    #   （见 include/linux/pm_wakeup.h；两者均 EXPORT_SYMBOL_GPL，模块可用）。
    #   register() 内部就是 create()+add()，且 dev 传 NULL 时跳过 sysfs 挂载
    #   （drivers/base/power/wakeup.c: `if (!dev || device_is_registered(dev))`），
    #   对这几个与设备无关的 mdbg/tx/rx/scan 唤醒锁正是原语义。
    #   旧四函数在 6.18 既无声明也无实现，继续调用直接断编译：
    #     error: implicit declaration of function 'wakeup_source_create'
    #     [-Werror=implicit-function-declaration]
    def patch_wakeup_api(rel):
        nonlocal ok
        p = os.path.join(root, rel)
        if not os.path.exists(p):
            print(f'  ! 缺文件 {rel}（wakeup_source API）')
            ok = False
            return
        s = open(p, encoding='utf-8', errors='surrogateescape').read()
        olds = ('wakeup_source_create(', 'wakeup_source_add(',
                'wakeup_source_remove(', 'wakeup_source_destroy(')
        if not any(o in s for o in olds):
            print(f'  = 已是目标态（幂等跳过）：wakeup_source API  ({rel})')
            return
        out = []
        changed = 0
        for line in s.split('\n'):
            stripped = line.lstrip()
            indent = line[:len(line) - len(stripped)]
            if 'wakeup_source_create(' in line:
                out.append(line.replace('wakeup_source_create(',
                                        'wakeup_source_register(NULL, '))
                changed += 1
            elif stripped.startswith('wakeup_source_add('):
                out.append(indent + '/* [mainline-6.18] wakeup_source_add 已并入 '
                                    'wakeup_source_register（6.11） */')
                changed += 1
            elif stripped.startswith('wakeup_source_remove('):
                out.append(indent + '/* [mainline-6.18] wakeup_source_remove 已并入 '
                                    'wakeup_source_unregister（6.11） */')
                changed += 1
            elif 'wakeup_source_destroy(' in line:
                out.append(line.replace('wakeup_source_destroy(',
                                        'wakeup_source_unregister('))
                changed += 1
            else:
                out.append(line)
        if check:
            print(f'  > 将改 {changed} 处：wakeup_source API  ({rel})')
            return
        open(p, 'w', encoding='utf-8', errors='surrogateescape').write(
            '\n'.join(out))
        print(f'  + 已写入 {changed} 处：wakeup_source API  ({rel})')

    for _rel in ('BSP/platform/wcn_txrx.c',
                 'BSP/sdio/sdiohal_common.c',
                 'BSP/sleep/sdio_int.c'):
        patch_wakeup_api(_rel)

    # P11: sdiohal_resume() 里的 mmc_power_off()/mmc_power_up()
    #   6.18.67 实测：include/linux/mmc/*.h 里已无 mmc_power_up/off 的声明，
    #   drivers/mmc/core/core.c 里二者虽仍有实现，但都**没有** EXPORT_SYMBOL
    #   （该文件导出的只有 mmc_detect_change / mmc_detect_card_removed 等）。
    #   驱动自己补的 extern 声明只能骗过编译，链接 modpost 阶段会被拒：
    #     ERROR: modpost: "mmc_power_up" [uwe5621_bsp_sdio.ko] undefined!
    #   这段只出现在 sdiohal_resume()（系统 resume 时执行；GK6323V100C 的
    #   bring-up 不经过）。做法：给厂商专属的 #if 块再套一层
    #   `#if LINUX_VERSION_CODE < KERNEL_VERSION(6, 0, 0)`，mainline(>=6.0)
    #   跳过电源循环，厂商内核（<6.0）原样保留。
    def patch_guard_6x(rel, old, tag, label):
        nonlocal ok
        p = os.path.join(root, rel)
        if not os.path.exists(p):
            print(f'  ! 缺文件 {rel}（{label}）')
            ok = False
            return
        s = open(p, encoding='utf-8', errors='surrogateescape').read()
        marker = 'mmc-power-cycle-%s' % tag
        if marker in s:
            print(f'  = 已是目标态（幂等跳过）：{label}')
            return
        if s.count(old) != 1:
            print(f'  ? 未匹配到唯一原文：{label}  ({rel}，命中 {s.count(old)} 次)')
            ok = False
            return
        if check:
            print(f'  > 将改：{label}  ({rel})')
            return
        guard = (
            '/* [mainline-6.18] %s: mmc_power_up()/mmc_power_off() 已不是\n'
            '\t * 公共/导出 API（6.18.67 无头文件声明、无 EXPORT_SYMBOL），树外模块\n'
            '\t * 调用会在 modpost 报 undefined symbol。本段只在系统 resume 时触发，\n'
            '\t * 本板 bring-up 不经过；仅厂商内核（<6.0）保留主机电源循环。 */\n'
            '#if LINUX_VERSION_CODE < KERNEL_VERSION(6, 0, 0)\n' % marker)
        open(p, 'w', encoding='utf-8', errors='surrogateescape').write(
            s.replace(old, guard + old + '#endif\n', 1))
        print(f'  + 已写入：{label}  ({rel})')

    patch_guard_6x(
        'BSP/sdio/sdiohal_main.c',
        '#if KERNEL_VERSION(4, 18, 20) >= LINUX_VERSION_CODE\n'
        '\tmmc_power_save_host(p_data->sdio_dev_host);\n'
        '#else\n'
        '\tmmc_power_off(p_data->sdio_dev_host);\n'
        '#endif\n',
        'off',
        'sdiohal_main.c resume 电源关上（mainline 跳过主机电源循环）')
    patch_guard_6x(
        'BSP/sdio/sdiohal_main.c',
        '#if KERNEL_VERSION(4, 18, 20) >= LINUX_VERSION_CODE\n'
        '\tmmc_power_restore_host(p_data->sdio_dev_host);\n'
        '#else\n'
        '\tmmc_power_up(p_data->sdio_dev_host, p_data->sdio_dev_host->card->ocr);\n'
        '#endif\n',
        'on',
        'sdiohal_main.c resume 电源打开（mainline 跳过主机电源循环）')

    # P12: sched_setscheduler() -> sched_set_fifo[_low]（mainline >= 5.9 不再导出）
    #   5.9 起内核移除 sched_setscheduler()/sched_setscheduler_nocheck()/
    #   sched_setattr() 的导出（理由：不让各驱动自设实时优先级），改用
    #   意图明确、继续对模块开放的（含 include/linux/sched.h；均
    #   EXPORT_SYMBOL_GPL）：
    #     void sched_set_fifo(struct task_struct *p);       // SCHED_FIFO, prio 50
    #     void sched_set_fifo_low(struct task_struct *p);   // SCHED_FIFO, prio 1
    #     void sched_set_normal(struct task_struct *p, int nice);
    #   驱动自己补的 extern 声明只能骗过编译，链接 modpost 会拒：
    #     ERROR: modpost: "sched_setscheduler" [uwe5621_bsp_sdio.ko] undefined!
    #   本板走 Goke + GK6323AB 的 SDIO 分支，实际编译到的调用只有四处：
    #     BSP/sdio/sdiohal_tx.c  SDIO_TX_TASK_PRIO=89 -> sched_set_fifo
    #     BSP/sdio/sdiohal_rx.c  SDIO_RX_TASK_PRIO=90 -> sched_set_fifo
    #     WIFI/rx_msg.c          优先级 1            -> sched_set_fifo_low
    #     WIFI/tx_msg.c          优先级 1            -> sched_set_fifo_low
    #   （BSP/usb/wcn_usb_rx_tx.c 的 SCHED_RR 调用与 BSP/pcie/edma_engine.c 的
    #    私有形态调用都不在 CONFIG_WCN_SDIO 的编译范围，未触碰。）
    #   helper 不接优先级参数：原值 1 用 _low 完全等价；89/90 内核未提供对应
    #   helper，取 sched_set_fifo（prio 50，仍远高于普通进程）。只服务这一行的
    #   struct sched_param 声明与 param.sched_priority 赋值一并删除，避免
    #   unused-but-set-variable 之类告警。
    def patch_sched_fifo(rel, helper):
        nonlocal ok
        p = os.path.join(root, rel)
        if not os.path.exists(p):
            print(f'  ! 缺文件 {rel}（sched_setscheduler）')
            ok = False
            return
        s = open(p, encoding='utf-8', errors='surrogateescape').read()
        if 'sched_setscheduler(' not in s:
            print(f'  = 已是目标态（幂等跳过）：sched_setscheduler -> {helper}  ({rel})')
            return
        out, n_call, n_clean = [], 0, 0
        for line in s.split('\n'):
            stripped = line.lstrip()
            indent = line[:len(line) - len(stripped)]
            if stripped.startswith('sched_setscheduler(') and 'SCHED_FIFO' in stripped:
                out.append(indent + helper + '(current);')
                n_call += 1
            elif stripped.startswith('param.sched_priority') and '=' in stripped:
                n_clean += 1
            elif stripped.startswith('struct sched_param') and stripped.endswith('param;'):
                n_clean += 1
            else:
                out.append(line)
        if check:
            print(f'  > 将改 {n_call} 处调用、清理 {n_clean} 处声明/赋值 -> {helper}  ({rel})')
            return
        open(p, 'w', encoding='utf-8', errors='surrogateescape').write('\n'.join(out))
        print(f'  + 已写入 {n_call} 处调用、清理 {n_clean} 处声明/赋值 -> {helper}  ({rel})')

    for _rel in ('BSP/sdio/sdiohal_tx.c', 'BSP/sdio/sdiohal_rx.c'):
        patch_sched_fifo(_rel, 'sched_set_fifo')
    for _rel in ('WIFI/rx_msg.c', 'WIFI/tx_msg.c'):
        patch_sched_fifo(_rel, 'sched_set_fifo_low')

    # P13: BT/tty-sdio/tty.c —— mtty_match_table 补齐全零终止项
    #   驱动里一共四张 of_device_id 表（BSP 两张、WIFI 一张、BT 一张），只有这张
    #   漏了终止项。of_match_node() 的遍历是（drivers/of/base.c，6.18.67 同款）：
    #     for (; matches->name[0] || matches->type[0] || matches->compatible[0]; matches++)
    #   靠末尾一条全零项收尾；缺了它会一直往 .rodata 后面越界读，一旦踩到模块
    #   分配末尾之外的未映射页就 Oops：
    #     Unable to handle kernel paging request ... of_match_node+0x6c
    #     <- of_match_device <- platform_match <- __driver_attach
    #     <- __platform_driver_register <- init_module [sprdbt_tty]
    #   表现为 insmod sprdbt_tty.ko 段错误、蓝牙出不来（无 hci0），且该模块会以
    #   Loading 态残留在 /proc/modules。补一条 { } 即可。
    patch(
        'BT/tty-sdio/tty.c',
        'static const struct of_device_id mtty_match_table[] =\n'
        '{\n'
        '    { .compatible = "sprd,mtty", },\n'
        '};\n',
        'static const struct of_device_id mtty_match_table[] =\n'
        '{\n'
        '    { .compatible = "sprd,mtty", },\n'
        '    /* [mainline-6.18] 必须有全零终止项：of_match_node() 靠它判断表尾，\n'
        '     * 缺了会沿 .rodata 越界读，踩到模块末尾未映射页即 Oops（装载即崩）。 */\n'
        '    { },\n'
        '};\n',
        'tty.c 给 mtty_match_table 补 of_match_node 终止项')

    # P14: 头文件兼容 —— 新内核（约 7.x 起）已删除 include/linux/of_gpio.h
    #   6.18 里该头只剩 of_get_named_gpio() 一行声明；到 7.0-rc1 之后的
    #   "Remove <linux/of_gpio.h>" 系列把它连同这个符号一起移除
    #   （drivers/gpio/gpiolib-of.c 里对模块可见的 EXPORT_SYMBOL_GPL 也没了）。
    #   驱动里 9 个文件顶部无条件包含它，在新内核上直接
    #     fatal error: linux/of_gpio.h: No such file or directory
    #   编译当场中断（第一个撞上的是 BSP/platform/wcn_boot.c:22）。
    #
    #   本驱动真正编进 ko 的代码只用传统消费端接口：gpio_request() /
    #   gpio_direction_input() / gpio_direction_output() / gpio_to_irq() /
    #   gpio_is_valid() / gpio_free()。这些在新内核归
    #   include/linux/gpio/legacy.h（由 CONFIG_GPIOLIB_LEGACY 提供，
    #   drivers/gpio/Kconfig 里是 `def_bool y`，默认开）；而 of_get_named_gpio()
    #   的调用点全部落在未启用的 CONFIG_WCN_PARSE_DTS 分支
    #   （Goke + GK6323AB 分支不定义该宏），不参与编译。
    #
    #   做法：按内核是否还提供该头自适应，老内核照旧、新内核换 legacy.h，
    #   同一份源码在 6.18 与 7.x 两个内核树上都能编。
    OF_GPIO_OLD = '#include <linux/of_gpio.h>\n'
    OF_GPIO_NEW = (
        '/* [mainline-7.x] include/linux/of_gpio.h 已从内核移除（其中仅剩的\n'
        ' * of_get_named_gpio() 也一并删除）。按内核是否还提供该头自适应：\n'
        ' *   - 6.18 及更早：头文件还在，照旧包含；\n'
        ' *   - 7.x 起：换用 include/linux/gpio/legacy.h —— 传统 gpio_request()/\n'
        ' *     gpio_direction_input()/gpio_direction_output()/gpio_to_irq()/\n'
        ' *     gpio_is_valid()/gpio_free() 的新家，由 CONFIG_GPIOLIB_LEGACY 提供\n'
        ' *     （drivers/gpio/Kconfig 里 def_bool y，默认开）。本驱动编进 ko 的\n'
        ' *     代码只用这些旧接口，of_get_named_gpio() 的调用点都在未启用的\n'
        ' *     CONFIG_WCN_PARSE_DTS 分支。 */\n'
        '#if defined(__has_include)\n'
        '#  if __has_include(<linux/of_gpio.h>)\n'
        '#    include <linux/of_gpio.h>\n'
        '#  else\n'
        '#    include <linux/gpio/legacy.h>\n'
        '#    include <linux/of.h>\n'
        '#  endif\n'
        '#else\n'
        '#  include <linux/of_gpio.h>\n'
        '#endif\n'
    )
    for _rel in ('BSP/boot/wcn_integrate.h',
                 'BSP/boot/wcn_integrate_dev.c',
                 'BSP/platform/gnss/gnss_pmnotify_ctl.c',
                 'BSP/platform/mem_pd_mgr.c',
                 'BSP/platform/wcn_boot.c',
                 'BSP/sdio/sdiohal_ctl.c',
                 'BSP/sdio/sdiohal_main.c',
                 'BSP/sleep/slp_mgr.c',
                 'BT/tty-sdio/rfkill.c'):
        patch(_rel, OF_GPIO_OLD, OF_GPIO_NEW,
              'of_gpio.h 兼容包含（新内核改用 gpio/legacy.h）')

    # P15: strncpy() 被内核 7.2 移除 —— 全树自适应补丁
    #   Linux 7.2（2026-06-20 合并，commit 1a3746ccbb0a）在历时六年、360+ 补丁
    #   之后彻底删除了 strncpy()：include/linux/string.h 里不再有声明，各架构
    #   专属实现也一并移除。驱动里若还在调 strncpy()，在 7.2+ 上就成了
    #   「隐式声明」，而构建系统把 implicit-function-declaration 当错误，
    #   编译当场中断：
    #     platform/wcn_dump.c:473:9: error: implicit declaration of function
    #     'strncpy' [-Werror=implicit-function-declaration]
    #   （第一个撞上的是 BSP/platform/wcn_dump.c:473 的
    #    `strncpy(head->version, WCN_DUMP_VERSION_NAME, ...)`。）
    #
    #   官方替代是 strscpy()/strscpy_pad()，但两者与 strncpy() 的边界语义并不
    #   等价（源串过长时 strscpy 只写 count-1 字节并保证 NUL，而 strncpy 写满
    #   count 字节且不终止），逐点替换必须逐个核对用法、风险高。这里改用零语义
    #   变化的做法：按内核版本自适应，7.2 起在文件里补一个与旧内核 lib/string.c
    #   实现逐字一致的 static inline strncpy()，7.1 及更早仍用内核自带的
    #   （不定义，避免重复声明）。
    #
    #   扫描整棵源码树（BSP/ + WIFI/ + BT/），凡出现 strncpy( 调用的 .c/.h 都补；
    #   插入点取该文件第一条 #include 之前，确保任何调用点都在定义之后。
    STRNCPY_MARK = '[mainline-7.2]'
    STRNCPY_BLOCK = (
        '/* [mainline-7.2] Linux 7.2 起内核彻底移除了 strncpy()（历时六年、\n'
        ' * 360+ 补丁的收尾，见 commit 1a3746ccbb0a），include/linux/string.h\n'
        ' * 里已无该声明，本文件里的 strncpy() 调用会变成「隐式声明」，而构建\n'
        ' * 系统把 -Wimplicit-function-declaration 当错误，编译当场中断。\n'
        ' * 这里按内核版本自适应：7.2 起补一个与旧内核 lib/string.c 逐字一致的\n'
        ' * 本地实现（语义零变化），7.1 及更早仍用内核自带的。\n'
        ' * 官方推荐的新接口是 strscpy()/strscpy_pad()；驱动上游跟进后可删本段。 */\n'
        '#include <linux/version.h>\n'
        '#include <linux/types.h>\n'
        '#if LINUX_VERSION_CODE >= KERNEL_VERSION(7, 2, 0)\n'
        'static inline char *strncpy(char *dest, const char *src, size_t count)\n'
        '{\n'
        '\tchar *tmp = dest;\n'
        '\n'
        '\twhile (count) {\n'
        '\t\tif ((*tmp = *src) != 0)\n'
        '\t\t\tsrc++;\n'
        '\t\ttmp++;\n'
        '\t\tcount--;\n'
        '\t}\n'
        '\treturn dest;\n'
        '}\n'
        '#endif\n'
        '\n'
    )
    # 只认「独立的 strncpy(」：前面的 \w 与 . 用后顾断言排除，
    # 免得连带匹配 xxx_strncpy( 或 obj.strncpy(。
    _sc_call = re.compile(r'(?<![\w.])strncpy\s*\(')
    _sc_inc = re.compile(r'^[ \t]*#[ \t]*include\b', re.M)
    _sc_todo = _sc_done = 0
    for _dp, _dns, _fns in os.walk(root):
        _dns[:] = [d for d in _dns if d != '.git']
        for _fn in sorted(_fns):
            if not _fn.endswith(('.c', '.h')):
                continue
            _p = os.path.join(_dp, _fn)
            _rel = os.path.relpath(_p, root).replace(os.sep, '/')
            # BT/tools/ 是主机端 btsuite 测试工具源码（不参与内核模块编译，
            # 里面也有 strncpy），不注入，免得给 host 编译引入 <linux/*.h>。
            if _rel.startswith('BT/tools/'):
                continue
            try:
                _s = open(_p, encoding='utf-8', errors='surrogateescape').read()
            except OSError:
                print(f'  ! 读不了 {_rel}（strncpy 兼容层）')
                ok = False
                continue
            if STRNCPY_MARK in _s:
                _sc_done += 1
                continue
            _n = len(_sc_call.findall(_s))
            if not _n:
                continue
            _sc_todo += 1
            if check:
                print(f'  > 将补 strncpy 兼容层（{_n} 处调用）：{_rel}')
                continue
            _m = _sc_inc.search(_s)
            _at = _m.start() if _m else 0
            with open(_p, 'w', encoding='utf-8',
                      errors='surrogateescape') as _f:
                _f.write(_s[:_at] + STRNCPY_BLOCK + _s[_at:])
            print(f'  + 已补 strncpy 兼容层（{_n} 处调用）：{_rel}')
    if _sc_todo == 0:
        if _sc_done:
            print(f'  = 已是目标态（幂等跳过）：strncpy 兼容层'
                  f'（{_sc_done} 个文件）')
        else:
            print('  = 全树未见 strncpy( 调用（上游可能已改用 strscpy）')

    # P16: 新内核 linux/kmod.h 不再包含 linux/umh.h（7.4 起）—— call_usermodehelper()
    #   call_usermodehelper() 与 UMH_WAIT_* 一直声明在 include/linux/umh.h 里
    #   （6.18 同、master 同），而驱动并没有直接包含这个头。6.18 上它拿到声明
    #   靠的是这条间接链：
    #     BSP/platform/mdbg_type.h -> <linux/module.h> -> <linux/kmod.h>
    #       -> <linux/umh.h>
    #   （mdbg_type.h 里那行 #include <linux/module.h> 是链头，module.h 里
    #     #include <linux/kmod.h> 在 6.18 与 7.4 都在第 18 行、没变。）
    #   7.4 把最后一段砍掉了：上游 commit d6bfb4a05aff "module: Bring includes
    #   in linux/kmod.h up to date"（Petr Pavlu，2026-09-11）为把 kmod.h 单独
    #   预处理的输出从 1.5 MB 压到 10 kB，删掉了其中的 #include <linux/umh.h>
    #   （同时删掉 gfp.h/stddef.h/compiler.h/workqueue.h/sysctl.h，只留
    #   compiler_attributes.h / errno.h / types.h）。链在这里断掉，编译报：
    #     platform/rdc_debug.c:81:18: error: implicit declaration of function
    #     'call_usermodehelper' [-Werror=implicit-function-declaration]
    #     platform/rdc_debug.c:82:17: error: 'UMH_WAIT_PROC' undeclared
    #   实测版本边界：v7.3 及更早的 kmod.h 仍在包含 umh.h（972 字节），
    #   v7.4-rc1 起已是 849 字节、无 umh.h —— 只有 7.4 才暴露。
    #   做法：与 P14 同一套自适应写法 —— 显式补一次 umh.h 的包含；万一某个老
    #   内核没有这个头（5.15 已有，此处只是兜底）则退回 kmod.h，两个分支都不会
    #   重复声明。扫描整棵源码树，凡出现独立 call_usermodehelper( 调用的 .c/.h
    #   都补，插入点取该文件第一条 #include 之前。
    UMH_MARK = '[mainline-7.4-umh]'
    UMH_BLOCK = (
        '/* [mainline-7.4-umh] Linux 7.4 起 include/linux/kmod.h 不再包含\n'
        ' * include/linux/umh.h（上游 commit d6bfb4a05aff "module: Bring includes\n'
        ' * in linux/kmod.h up to date"，为压缩 kmod.h 的预处理输出）。\n'
        ' * call_usermodehelper() 与 UMH_* 声明在 umh.h；本文件在 6.18 上是顺\n'
        ' * <linux/module.h> -> <linux/kmod.h> -> <linux/umh.h> 这条间接链拿到\n'
        ' * 声明的，7.4 砍掉末段后链断，调用会变成「隐式声明」而报错：\n'
        ' *   error: implicit declaration of function \'call_usermodehelper\'\n'
        ' *   error: \'UMH_WAIT_PROC\' undeclared\n'
        ' * 这里显式补一次包含（老内核若无 umh.h 则退回 kmod.h）。 */\n'
        '#if defined(__has_include)\n'
        '#  if __has_include(<linux/umh.h>)\n'
        '#    include <linux/umh.h>\n'
        '#  else\n'
        '#    include <linux/kmod.h>\n'
        '#  endif\n'
        '#else\n'
        '#  include <linux/kmod.h>\n'
        '#endif\n'
        '\n'
    )
    # 只认「独立的 call_usermodehelper(」：前面的 \w 与 . 用后顾断言排除，
    # 免得连带匹配 xxx_call_usermodehelper( 或 obj.call_usermodehelper(。
    _umh_call = re.compile(r'(?<![\w.])call_usermodehelper\s*\(')
    _umh_inc = re.compile(r'^[ \t]*#[ \t]*include\b', re.M)
    _umh_todo = _umh_done = 0
    for _dp, _dns, _fns in os.walk(root):
        _dns[:] = [d for d in _dns if d != '.git']
        for _fn in sorted(_fns):
            if not _fn.endswith(('.c', '.h')):
                continue
            _p = os.path.join(_dp, _fn)
            _rel = os.path.relpath(_p, root).replace(os.sep, '/')
            # BT/tools/ 是主机端 btsuite 测试工具源码，不参与内核模块编译。
            if _rel.startswith('BT/tools/'):
                continue
            try:
                _s = open(_p, encoding='utf-8', errors='surrogateescape').read()
            except OSError:
                print(f'  ! 读不了 {_rel}（umh.h 兼容包含）')
                ok = False
                continue
            if UMH_MARK in _s:
                _umh_done += 1
                continue
            _n = len(_umh_call.findall(_s))
            if not _n:
                continue
            _umh_todo += 1
            if check:
                print(f'  > 将补 umh.h 兼容包含（{_n} 处调用）：{_rel}')
                continue
            _m = _umh_inc.search(_s)
            _at = _m.start() if _m else 0
            with open(_p, 'w', encoding='utf-8',
                      errors='surrogateescape') as _f:
                _f.write(_s[:_at] + UMH_BLOCK + _s[_at:])
            print(f'  + 已补 umh.h 兼容包含（{_n} 处调用）：{_rel}')
    if _umh_todo == 0:
        if _umh_done:
            print(f'  = 已是目标态（幂等跳过）：umh.h 兼容包含'
                  f'（{_umh_done} 个文件）')
        else:
            print('  = 全树未见 call_usermodehelper( 调用')

    # P17: cfg80211_ops 回调签名 —— mainline 7.1~7.4 之间分批改动
    #   与 6.18 逐字段比对真身旁接口头 linux/include/net/cfg80211.h 得到，驱动
    #   ops 表 48 项里命中 8 项（其余两版一致），另有 2 处 helper 调用点：
    #     - 7.1 起：add_key/del_key/add_station/del_station/change_station/
    #       get_station 的首个设备参数 net_device -> wireless_dev；
    #       cfg80211_new_sta()/cfg80211_del_sta() 两个 helper 同样改收 wireless_dev；
    #     - 7.2 起：remain_on_channel 追加 const u8 *rx_addr；
    #     - 7.3 起：remain_on_channel/mgmt_tx 的 cookie 由 u64* 改为按值 u64
    #       （cookie 改由 cfg80211 预分配后传入，驱动只需沿用）；
    #     - 7.4 起：add_key/del_key 的 bool pairwise 改为 enum nl80211_key_type。
    #   驱动这些回调的**函数体一律沿用旧的 ndev / pairwise / *cookie 写法**：
    #   设备参数差异收进下面三个宏；cookie/keytype 用少量 #if 折回旧语义
    #   （keytype 折回 bool 的口径与 6.18 由 cfg80211 传入的逐位一致，
    #    cookie 改为沿用 cfg80211 预分配值，不改运行时行为）。
    #   守卫全部是 >= 7.x，6.18 及更早展开为原样、完全无变化。
    _DEV_MACRO = (
        '/*\n'
        ' * [mainline-7.x] cfg80211 在 7.1~7.4 之间分批改了本文件若干回调的\n'
        ' * 设备参数类型（net_device -> wireless_dev）。差异集中到下面三个宏，\n'
        ' * 回调体一律沿用旧的 ndev 写法；7.1 以下展开为原样。\n'
        ' */\n'
        '#if LINUX_VERSION_CODE >= KERNEL_VERSION(7, 1, 0)\n'
        '#define SPRDWL_CFG_DEV_PARAM   struct wireless_dev *wdev\n'
        '#define SPRDWL_CFG_NDEV_DECL   struct net_device *ndev = wdev->netdev;\n'
        '#define SPRDWL_CFG_DEVP(vif)   (&(vif)->wdev)\n'
        '#else\n'
        '#define SPRDWL_CFG_DEV_PARAM   struct net_device *ndev\n'
        '#define SPRDWL_CFG_NDEV_DECL\n'
        '#define SPRDWL_CFG_DEVP(vif)   ((vif)->ndev)\n'
        '#endif\n'
    )

    patch(
        'WIFI/cfg80211.c',
        '#if defined(WCN_HAVE_CFG80211_MLO_LINK_ID)\n'
        'static int sprdwl_cfg80211_add_key(struct wiphy *wiphy, struct net_device *ndev,\n'
        '\t\t\t\t   int link_id, u8 key_index, bool pairwise,\n'
        '\t\t\t\t   const u8 *mac_addr,\n'
        '\t\t\t\t   struct key_params *params)\n'
        '#else\n'
        'static int sprdwl_cfg80211_add_key(struct wiphy *wiphy, struct net_device *ndev,\n'
        '\t\t\t\t   u8 key_index, bool pairwise,\n'
        '\t\t\t\t   const u8 *mac_addr,\n'
        '\t\t\t\t   struct key_params *params)\n'
        '#endif\n'
        '{\n'
        '\tstruct sprdwl_vif *vif = netdev_priv(ndev);\n',
        _DEV_MACRO +
        '#if LINUX_VERSION_CODE >= KERNEL_VERSION(7, 4, 0)\n'
        'static int sprdwl_cfg80211_add_key(struct wiphy *wiphy,\n'
        '\t\t\t\t   SPRDWL_CFG_DEV_PARAM,\n'
        '\t\t\t\t   int link_id, u8 key_index,\n'
        '\t\t\t\t   enum nl80211_key_type type,\n'
        '\t\t\t\t   const u8 *mac_addr,\n'
        '\t\t\t\t   struct key_params *params)\n'
        '#elif defined(WCN_HAVE_CFG80211_MLO_LINK_ID)\n'
        'static int sprdwl_cfg80211_add_key(struct wiphy *wiphy,\n'
        '\t\t\t\t   SPRDWL_CFG_DEV_PARAM,\n'
        '\t\t\t\t   int link_id, u8 key_index, bool pairwise,\n'
        '\t\t\t\t   const u8 *mac_addr,\n'
        '\t\t\t\t   struct key_params *params)\n'
        '#else\n'
        'static int sprdwl_cfg80211_add_key(struct wiphy *wiphy,\n'
        '\t\t\t\t   SPRDWL_CFG_DEV_PARAM,\n'
        '\t\t\t\t   u8 key_index, bool pairwise,\n'
        '\t\t\t\t   const u8 *mac_addr,\n'
        '\t\t\t\t   struct key_params *params)\n'
        '#endif\n'
        '{\n'
        '\tSPRDWL_CFG_NDEV_DECL\n'
        '#if LINUX_VERSION_CODE >= KERNEL_VERSION(7, 4, 0)\n'
        '\t/* [mainline-7.4] bool pairwise -> enum nl80211_key_type，折回 bool：\n'
        '\t * 与 6.18 由 cfg80211 传入的口径一致（PAIRWISE=1，GROUP/PEERKEY=0）。 */\n'
        '\tbool pairwise = (type == NL80211_KEYTYPE_PAIRWISE);\n'
        '#endif\n'
        '\tstruct sprdwl_vif *vif = netdev_priv(ndev);\n',
        'cfg80211.c add_key 签名适配 7.1（wdev）/ 7.4（key type）')

    patch(
        'WIFI/cfg80211.c',
        '#if defined(WCN_HAVE_CFG80211_MLO_LINK_ID)\n'
        'static int sprdwl_cfg80211_del_key(struct wiphy *wiphy, struct net_device *ndev,\n'
        '\t\t\t\t   int link_id, u8 key_index, bool pairwise,\n'
        '\t\t\t\t   const u8 *mac_addr)\n'
        '#else\n'
        'static int sprdwl_cfg80211_del_key(struct wiphy *wiphy, struct net_device *ndev,\n'
        '\t\t\t\t   u8 key_index, bool pairwise,\n'
        '\t\t\t\t   const u8 *mac_addr)\n'
        '#endif\n'
        '{\n'
        '\tstruct sprdwl_vif *vif = netdev_priv(ndev);\n',
        '#if LINUX_VERSION_CODE >= KERNEL_VERSION(7, 4, 0)\n'
        'static int sprdwl_cfg80211_del_key(struct wiphy *wiphy,\n'
        '\t\t\t\t   SPRDWL_CFG_DEV_PARAM,\n'
        '\t\t\t\t   int link_id, u8 key_index,\n'
        '\t\t\t\t   enum nl80211_key_type type,\n'
        '\t\t\t\t   const u8 *mac_addr)\n'
        '#elif defined(WCN_HAVE_CFG80211_MLO_LINK_ID)\n'
        'static int sprdwl_cfg80211_del_key(struct wiphy *wiphy,\n'
        '\t\t\t\t   SPRDWL_CFG_DEV_PARAM,\n'
        '\t\t\t\t   int link_id, u8 key_index, bool pairwise,\n'
        '\t\t\t\t   const u8 *mac_addr)\n'
        '#else\n'
        'static int sprdwl_cfg80211_del_key(struct wiphy *wiphy,\n'
        '\t\t\t\t   SPRDWL_CFG_DEV_PARAM,\n'
        '\t\t\t\t   u8 key_index, bool pairwise,\n'
        '\t\t\t\t   const u8 *mac_addr)\n'
        '#endif\n'
        '{\n'
        '\tSPRDWL_CFG_NDEV_DECL\n'
        '#if LINUX_VERSION_CODE >= KERNEL_VERSION(7, 4, 0)\n'
        '\t/* [mainline-7.4] bool pairwise -> enum nl80211_key_type，折回 bool */\n'
        '\tbool pairwise = (type == NL80211_KEYTYPE_PAIRWISE);\n'
        '#endif\n'
        '\tstruct sprdwl_vif *vif = netdev_priv(ndev);\n',
        'cfg80211.c del_key 签名适配 7.1（wdev）/ 7.4（key type）')

    patch(
        'WIFI/cfg80211.c',
        'static int sprdwl_cfg80211_add_station(struct wiphy *wiphy,\n'
        '\t\t\t\t       struct net_device *ndev,\n',
        'static int sprdwl_cfg80211_add_station(struct wiphy *wiphy,\n'
        '\t\t\t\t       SPRDWL_CFG_DEV_PARAM,\n',
        'cfg80211.c add_station 设备参数适配 7.1（wdev）')

    patch(
        'WIFI/cfg80211.c',
        'sprdwl_cfg80211_change_station(struct wiphy *wiphy,\n'
        '\t\t\t       struct net_device *ndev,\n',
        'sprdwl_cfg80211_change_station(struct wiphy *wiphy,\n'
        '\t\t\t       SPRDWL_CFG_DEV_PARAM,\n',
        'cfg80211.c change_station 设备参数适配 7.1（wdev）')

    patch(
        'WIFI/cfg80211.c',
        'static int sprdwl_cfg80211_del_station(struct wiphy *wiphy,\n'
        '\t\t\t\t       struct net_device *ndev,\n',
        'static int sprdwl_cfg80211_del_station(struct wiphy *wiphy,\n'
        '\t\t\t\t       SPRDWL_CFG_DEV_PARAM,\n',
        'cfg80211.c del_station 设备参数适配 7.1（wdev）')
    patch(
        'WIFI/cfg80211.c',
        '\t\t\t\t\t)\n'
        '\n'
        '{\n'
        '\tstruct sprdwl_vif *vif = netdev_priv(ndev);\n'
        '#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 4, 83)\n'
        '\tif (!params->mac) {\n',
        '\t\t\t\t\t)\n'
        '\n'
        '{\n'
        '\tSPRDWL_CFG_NDEV_DECL\n'
        '\tstruct sprdwl_vif *vif = netdev_priv(ndev);\n'
        '#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 4, 83)\n'
        '\tif (!params->mac) {\n',
        'cfg80211.c del_station 回取 ndev（wdev）')

    patch(
        'WIFI/cfg80211.c',
        '#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 4, 83)\n'
        'static int sprdwl_cfg80211_get_station(struct wiphy *wiphy,\n'
        '\t\t\t\t       struct net_device *ndev, const u8 *mac,\n'
        '\t\t\t\t       struct station_info *sinfo)\n'
        '{\n'
        '\tstruct sprdwl_vif *vif = netdev_priv(ndev);\n',
        '#if LINUX_VERSION_CODE >= KERNEL_VERSION(4, 4, 83)\n'
        'static int sprdwl_cfg80211_get_station(struct wiphy *wiphy,\n'
        '\t\t\t\t       SPRDWL_CFG_DEV_PARAM, const u8 *mac,\n'
        '\t\t\t\t       struct station_info *sinfo)\n'
        '{\n'
        '\tSPRDWL_CFG_NDEV_DECL\n'
        '\tstruct sprdwl_vif *vif = netdev_priv(ndev);\n',
        'cfg80211.c get_station（>=4.4.83）设备参数适配 7.1（wdev）')
    patch(
        'WIFI/cfg80211.c',
        'static int sprdwl_cfg80211_get_station(struct wiphy *wiphy,\n'
        '\t\t\t\t       struct net_device *ndev,\n'
        '#if LINUX_VERSION_CODE >= KERNEL_VERSION(3, 16, 0)\n'
        '\t\t\t\t\t   const u8 *mac,\n'
        '#else\n'
        '\t\t\t\t\t   u8 *mac,\n'
        '#endif\n'
        '\t\t\t\t       struct station_info *sinfo)\n'
        '{\n'
        '\tstruct sprdwl_vif *vif = netdev_priv(ndev);\n',
        'static int sprdwl_cfg80211_get_station(struct wiphy *wiphy,\n'
        '\t\t\t\t       SPRDWL_CFG_DEV_PARAM,\n'
        '#if LINUX_VERSION_CODE >= KERNEL_VERSION(3, 16, 0)\n'
        '\t\t\t\t\t   const u8 *mac,\n'
        '#else\n'
        '\t\t\t\t\t   u8 *mac,\n'
        '#endif\n'
        '\t\t\t\t       struct station_info *sinfo)\n'
        '{\n'
        '\tSPRDWL_CFG_NDEV_DECL\n'
        '\tstruct sprdwl_vif *vif = netdev_priv(ndev);\n',
        'cfg80211.c get_station（<4.4.83）设备参数适配 7.1（wdev）')

    patch(
        'WIFI/cfg80211.c',
        '\t\tcfg80211_new_sta(vif->ndev, addr, &sinfo, GFP_KERNEL);\n',
        '\t\tcfg80211_new_sta(SPRDWL_CFG_DEVP(vif), addr, &sinfo, GFP_KERNEL);\n',
        'cfg80211.c report_softap new_sta 适配 7.1（wdev）')
    patch(
        'WIFI/cfg80211.c',
        '\t\tcfg80211_del_sta(vif->ndev, addr, GFP_KERNEL);\n',
        '\t\tcfg80211_del_sta(SPRDWL_CFG_DEVP(vif), addr, GFP_KERNEL);\n',
        'cfg80211.c report_softap del_sta 适配 7.1（wdev）')

    patch(
        'WIFI/cfg80211.c',
        'static int sprdwl_cfg80211_remain_on_channel(struct wiphy *wiphy,\n'
        '\t\t\t\t\t     struct wireless_dev *wdev,\n'
        '\t\t\t\t\t     struct ieee80211_channel *chan,\n'
        '\t\t\t\t\t     unsigned int duration, u64 *cookie)\n'
        '{\n'
        '\tstruct sprdwl_vif *vif = container_of(wdev, struct sprdwl_vif, wdev);\n'
        '\tenum nl80211_channel_type channel_type = 0;\n'
        '\tstatic u64 remain_index;\n'
        '\tint ret;\n'
        '\n'
        '\t*cookie = vif->listen_cookie = ++remain_index;\n',
        '#if LINUX_VERSION_CODE >= KERNEL_VERSION(7, 3, 0)\n'
        'static int sprdwl_cfg80211_remain_on_channel(struct wiphy *wiphy,\n'
        '\t\t\t\t\t     struct wireless_dev *wdev,\n'
        '\t\t\t\t\t     struct ieee80211_channel *chan,\n'
        '\t\t\t\t\t     unsigned int duration, u64 cookie_in,\n'
        '\t\t\t\t\t     const u8 *rx_addr)\n'
        '#elif LINUX_VERSION_CODE >= KERNEL_VERSION(7, 2, 0)\n'
        'static int sprdwl_cfg80211_remain_on_channel(struct wiphy *wiphy,\n'
        '\t\t\t\t\t     struct wireless_dev *wdev,\n'
        '\t\t\t\t\t     struct ieee80211_channel *chan,\n'
        '\t\t\t\t\t     unsigned int duration, u64 *cookie,\n'
        '\t\t\t\t\t     const u8 *rx_addr)\n'
        '#else\n'
        'static int sprdwl_cfg80211_remain_on_channel(struct wiphy *wiphy,\n'
        '\t\t\t\t\t     struct wireless_dev *wdev,\n'
        '\t\t\t\t\t     struct ieee80211_channel *chan,\n'
        '\t\t\t\t\t     unsigned int duration, u64 *cookie)\n'
        '#endif\n'
        '{\n'
        '\tstruct sprdwl_vif *vif = container_of(wdev, struct sprdwl_vif, wdev);\n'
        '\tenum nl80211_channel_type channel_type = 0;\n'
        '#if LINUX_VERSION_CODE < KERNEL_VERSION(7, 3, 0)\n'
        '\tstatic u64 remain_index;\n'
        '#else\n'
        '\t/* [mainline-7.3] cookie 改由 cfg80211 预分配并按值传入：复制到本地，\n'
        '\t * 下面仍按 u64* 交给固件命令，且不再自行编号。 */\n'
        '\tu64 cookie_buf = cookie_in;\n'
        '\tu64 *cookie = &cookie_buf;\n'
        '#endif\n'
        '\tint ret;\n'
        '\n'
        '#if LINUX_VERSION_CODE >= KERNEL_VERSION(7, 3, 0)\n'
        '\tvif->listen_cookie = cookie_buf;\n'
        '#else\n'
        '\t*cookie = vif->listen_cookie = ++remain_index;\n'
        '#endif\n',
        'cfg80211.c remain_on_channel 适配 7.2（rx_addr）/ 7.3（cookie 按值）')

    patch(
        'WIFI/cfg80211.c',
        '#if LINUX_VERSION_CODE >= KERNEL_VERSION(3, 14, 0)\n'
        'static int sprdwl_cfg80211_mgmt_tx(struct wiphy *wiphy,\n'
        '\t\t\t\t   struct wireless_dev *wdev,\n'
        '\t\t\t\t   struct cfg80211_mgmt_tx_params *params,\n'
        '\t\t\t\t   u64 *cookie)\n'
        '#else\n',
        '#if LINUX_VERSION_CODE >= KERNEL_VERSION(7, 3, 0)\n'
        'static int sprdwl_cfg80211_mgmt_tx(struct wiphy *wiphy,\n'
        '\t\t\t\t   struct wireless_dev *wdev,\n'
        '\t\t\t\t   struct cfg80211_mgmt_tx_params *params,\n'
        '\t\t\t\t   u64 cookie_in)\n'
        '#elif LINUX_VERSION_CODE >= KERNEL_VERSION(3, 14, 0)\n'
        'static int sprdwl_cfg80211_mgmt_tx(struct wiphy *wiphy,\n'
        '\t\t\t\t   struct wireless_dev *wdev,\n'
        '\t\t\t\t   struct cfg80211_mgmt_tx_params *params,\n'
        '\t\t\t\t   u64 *cookie)\n'
        '#else\n',
        'cfg80211.c mgmt_tx 签名适配 7.3（cookie 按值）')
    patch(
        'WIFI/cfg80211.c',
        '\tstatic u64 mgmt_index;\n'
        '\tint ret = 0;\n',
        '#if LINUX_VERSION_CODE < KERNEL_VERSION(7, 3, 0)\n'
        '\tstatic u64 mgmt_index;\n'
        '#else\n'
        '\t/* [mainline-7.3] cookie 改由 cfg80211 预分配并按值传入：复制到本地，\n'
        '\t * 下面仍按 u64* 交给固件命令，且不再自行编号。 */\n'
        '\tu64 cookie_buf = cookie_in;\n'
        '\tu64 *cookie = &cookie_buf;\n'
        '#endif\n'
        '\tint ret = 0;\n',
        'cfg80211.c mgmt_tx 沿用 cfg80211 的 cookie（7.3 按值）')
    patch(
        'WIFI/cfg80211.c',
        '\t*cookie = ++mgmt_index;\n',
        '#if LINUX_VERSION_CODE >= KERNEL_VERSION(7, 3, 0)\n'
        '\t/* [mainline-7.3] cookie 已由 cfg80211 预分配，沿用之 */\n'
        '#else\n'
        '\t*cookie = ++mgmt_index; /* [mainline-<7.3] 驱动自行编号，行尾注释用于幂等 */\n'
        '#endif\n',
        'cfg80211.c mgmt_tx 不再自行编号（7.3）')

    # ---- 第 18 组：日志降噪（只调打印级别，不改任何功能与返回值） ----
    # 这些消息在每次开机的正常流程里都会出现，级别却定成错误/无条件打印，
    # 淹没了真正的故障信息；逐条按语义降到 info/debug 级别：
    #   - sdiohal 的 BITS/PageSize/order 是编译期常量，本用 sdiohal_err 漏了级别；
    #   - del_key 的越界/空索引是 wpa_supplicant 关联前清理全部 key 的正常调用；
    #   - vif 取不到、peer ctx_id 不一致均属初始化早期上下文尚未建立。
    # 降级后默认级别（sprdwl_debug_level=L_ERR、sdiohal_log_level=NORMAL）下不再输出，
    # 需要时仍可提高级别复现，可观测性不丢。
    patch(
        'BSP/sdio/sdiohal_common.c',
        '\tsdiohal_err(" sdio, BITS =%u, PageSize =%lu, order=%u, %u\\n",',
        '\tsdiohal_debug(" sdio, BITS =%u, PageSize =%lu, order=%u, %u\\n",',
        'sdiohal_common.c 版本信息改用调试级别（原误用 sdiohal_err，内容是编译期常量）')

    patch(
        'WIFI/cfg80211.c',
        '\t\twl_ndev_log(L_ERR, ndev, "%s key index %d out of bounds!\\n", __func__,',
        '\t\twl_ndev_log(L_INFO, ndev, "%s key index %d out of bounds!\\n", __func__,',
        'cfg80211.c del_key 越界索引降为 info（wpa_supplicant 清理全部 key 的正常调用）')

    patch(
        'WIFI/cfg80211.c',
        '\t\twl_ndev_log(L_ERR, ndev, "%s key index %d is empty!\\n", __func__,',
        '\t\twl_ndev_log(L_INFO, ndev, "%s key index %d is empty!\\n", __func__,',
        'cfg80211.c del_key 空 key 降为 info')

    patch(
        'WIFI/cmdevt.c',
        '\t\t\twl_err("%s cant\'t get vif, ctx_id: %d\\n",',
        '\t\t\twl_debug("%s cant\'t get vif, ctx_id: %d\\n",',
        'cmdevt.c 取 vif 失败降为 debug（初始化早期 vif 尚未建立）')

    patch(
        'WIFI/main.c',
        '\t\t\t\t\twl_err("ctx_id(%d) mismatch\\n",',
        '\t\t\t\t\twl_debug("ctx_id(%d) mismatch\\n",',
        'main.c peer ctx_id 不一致降为 debug')

    print('OK' if ok else 'PARTIAL/FAIL')
    return 0 if ok else 1


sys.exit(main())
