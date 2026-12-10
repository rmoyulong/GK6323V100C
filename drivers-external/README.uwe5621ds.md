# 板载无线：UNISOC UWE5621DS 外置驱动接入说明

本目录用于放置 **不在 Linux 主线** 的板载无线模组驱动源码，固件放
`firmware-external/uwe5621/`。内核树（官方 `linux-6.18.y`）只提供 SDIO 总线、
上电时序与 `cfg80211`/`mac80211` 框架，不含展锐 UWE5621DS 的驱动本体。

接入三步：**拉取 → 打 mainline 适配补丁 → 交给构建**，由 `scripts/fetch-uwe5622.sh`
与 `scripts/patch-uwe5621-mainline.py` 自动完成。

## 1. 硬件事实（已据主板照片与规格书确认）

| 项目 | 内容 |
| --- | --- |
| 模组 | 紫光展锐 UNISOC **UWE5621DS**（Wi-Fi + BT combo） |
| 芯片 ID | **0x56630001**（同款芯片在另一平台实测的 SDIO 设备 ID，用于核对芯片与 ini 文件名） |
| Wi-Fi | 802.11 a/b/g/n/ac，2.4G + 5G，2T2R，走 **SDIO**（mmc1） |
| 蓝牙 | 经典蓝牙 + BLE，走 **TTY over SDIO**（配合内核 `hci_uart`） |
| 参考晶振 | 模组旁 26 MHz |
| SDIO 控制器 | mmc1 `0xf9c40000`，中断 86，CRG ciu/biu 双时钟，复位 `0x28c/bit4` |
| 模组上电复位 | **GPIO4_3**，低→高，`post-power-on-delay-ms = 100` |
| SDIO 中断 | **in-band**（复用 DAT[1]，`cap-sdio-irq`），GK6323AB 分支亦编译期选 INBAND_INT |
| 起机频率 | 25 MHz（枚举稳定后再评估 50 MHz） |

## 2. 为什么内核树里没有、也不能直接编

- 官方 `linux-6.18.y` 的 `drivers/net/wireless/` 下无展锐 SDIO Wi-Fi 目录；
  `cm311_5s_defconfig` 只开 `CONFIG_CFG80211=m`、`CONFIG_BT=m`。
- 官方 manifest 曾引用独立无线驱动仓库 `mt7668`（路径 `drivers-ext/mt7668`），
  该仓库现已不可公开访问（404）。它证明官方的做法就是 **树外 ko**，
  本目录沿用同一约定，路径取 `drivers-external/uwe5621/`。
- 展锐原厂驱动早期只在 4.19 / 5.10 内核验证；本项目选用的这份仓库已把
  Goke/GK6323 平台分支补全，但仍需按 §5 抹平 5 组 mainline 差异才能编译。

## 3. 驱动出处

| 项目 | 内容 |
| --- | --- |
| 主仓库 | `https://github.com/CoreELEC/uwe5631-aml`（分支 `linux-5.15`） |
| 选它的原因 | 它带完整的 **Goke 平台分支**（`CFG_GK_WIFI_DEVICE_UWE5621`）+ **GK6323AB 子分支**，并在真机上验证过 `chipid: 0x56630001`、`sdiohal:probe ok`（见其 `PORTING_NOTES.md`） |
| 被淘汰的源 | `armbian/uwe5622`（及 fork `EvilOlaf/uwe5622`）只有全志 AW / 瑞芯微 RK 分支。GK6323 上 `marlin_chip_en()` 落到 dummy 分支、芯片不上电，表现为 `marlin download timeout` / `chipid = 0` / `sprdwl_ng` 段错误。 |
| 源码分块 | `BSP/`（WCN 核心：`platform/ sdio/ boot/ fw/`）、`WIFI/`（Wi-Fi，基于 cfg80211，产出 `sprdwl_ng`）、`BT/tty-sdio/`（蓝牙 TTY over SDIO，产出 `sprdbt_tty`） |
| 分支选择 | BSP 由 `CFG_GK_WIFI_DEVICE_UWE5621=y`（→ `BSP_CHIP_ID=uwe5621`，模块名 `uwe5621_bsp_sdio`）叠加 `CFG_GK_WIFI_GK6323AB=y`（开 `-DCONFIG_GK6323AB`）选定 |

> **ref 固定 `linux-5.15`**（远端默认分支）：本仓补丁就是按它写的，`fetch-uwe5622.sh`
> 也默认为它。`master` 是更早一代——固件名做成「子目录写进 `WCN_FW_NAME`」、
> 没有 `WCN_FW_REQUEST_NAME` 与两处 `/lib/firmware/unisoc` 路径、也没有 Amlogic 5.15
> backport 开关；套本仓补丁会多处不匹配，且固件路径改不到 `uwe5621ds`，别用。

**本项目接入方式**：`scripts/fetch-uwe5622.sh` 把该仓库拉到 `drivers-external/uwe5621/`，
再调 `scripts/patch-uwe5621-mainline.py` 打 §5 的补丁；已存在的目录做增量处理。

> 许可与版本：驱动为第三方源码，仓库本体不内置副本；请自行确认其许可证与所拉 ref。
> **驱动与固件必须同源**（见 §4）。

## 4. 固件路径与文件

固件进 **rootfs**，不进 `Image`，也不进 `modules.tar.gz`：

| 项目 | 内容 |
| --- | --- |
| 目录 | `/lib/firmware/uwe5621ds/` |
| 主固件 | `wcnmodem.bin`（WCN 一体固件，WiFi + 蓝牙共用） |
| 射频校准 | `wifi_56630001_3ant.ini`（文件名中 `56630001` 即芯片 ID，`3ant` 为三天线） |
| 源码自带 | 本仓库 `BSP/fw/wcnmodem.bin`（可直接拷进 rootfs） |

**实际只需要上面两个文件**：

- `wcnmodem.bin`：WCN 核主固件，WiFi 与蓝牙共用，无需单独蓝牙固件；本方案不启用
  GNSS，也不需要 `gnssmodem.bin`。
- `wifi_56630001_3ant.ini`：驱动运行时按芯片 ID 与天线数动态拼名
  `wifi_<chipid>_<n>ant.ini`，必须与本机天线匹配，从原厂固件取。
- 原厂目录里的 **`wifi.cfg` 不需要**：它是展锐原厂安卓老驱动读的板级配置，
  这份驱动（`rf_marlin3.c`）只读 ini。
- 同目录的 `rtl88xx_*`、`MT76xx` 等是**外接 USB 网卡**固件，与板载 UWE5621DS 无关。

**两条取固件路径由补丁改回 `uwe5621ds`**：CoreELEC 源把固件搜索根与
`request_firmware` 名都写死 `/lib/firmware/unisoc/`（`BSP/platform/wcn_boot.c` 的
`UNISOC_FW_PATH_DEFAULT` 与 `WCN_FW_REQUEST_NAME`、`WIFI/dbg_ini_util.c` 的
`wifi_dbg.ini`），与本项目 rootfs 约定不符；`scripts/patch-uwe5621-mainline.py`
第 5 组补丁把它们统一改为 `/lib/firmware/uwe5621ds/`。
校准 ini 目录由编译宏 `UNISOC_WIFI_CUS_CONFIG=/lib/firmware/uwe5621ds` 指定（只给目录，
驱动在后再拼文件名），构建脚本与 CI 已带上此宏。

**来源**：最稳是这台盒子**原厂固件**里的固件目录（安卓多在 `/vendor/firmware`、
`/vendor/etc/firmware` 或 `/system/etc/firmware`；Linux rootfs 则在其 `lib/firmware/`
下）——射频校准与本机天线一致。

> 备用位置：把两个固件放进 `firmware-external/uwe5621/`，构建后随 rootfs 分发到
> `/lib/firmware/uwe5621ds/`。

## 5. mainline 适配补丁（16 组）

CoreELEC 源同时面向 Amlogic 5.15 定制内核与 Android common16-6.12，其 Makefile
默认打开若干「给 5.15 vendor backport」的开关；本项目跑 mainline 6.18.y（6.18 库）
与 7.x（7.4 库），这些开关必须抹平。
另外 Goke + GK6323AB 分支引用了两个原厂私有符号，主线无实现；且源的固件路径写死
`/lib/firmware/unisoc/`，与本项目 rootfs 约定不符。以上五组（5.1~5.5）之外，
6.18 相对 5.15 又有多处变化（5.6~5.13）；5.14、5.15 是 7.x 相对 6.18 的变化
（内核先后删掉了 `include/linux/of_gpio.h` 与 `strncpy()`）。十五组均由
`scripts/patch-uwe5621-mainline.py` 就地修改（幂等）。

### 5.1 去掉 `-DWCN_FILLDIR_RETURNS_INT`（`BSP/Makefile`）

- **现象**：`wcn_parn_parser.c` 报 `incompatible function pointer types initializing 'filldir_t'`，编译失败。
- **根因**：mainline 6.18 的 `filldir_t` 返回 **bool**（`include/linux/fs.h`）；
  该宏强制选用 **int** 版 `find_callback`，与内核类型不符。
- **修法**：注释掉该行，落到源码里的
  `#elif LINUX_VERSION_CODE >= KERNEL_VERSION(5, 1, 0)` bool 分支。

### 5.2 去掉 `-DWCN_CFG80211_CH_SWITCH_NOTIFY_HAS_PUNCT_BITMAP`（`WIFI/Makefile`）

- **现象**：`cmdevt.c` 报 `too many arguments to function 'cfg80211_ch_switch_notify'`。
- **根因**：mainline 6.18 的该函数只有 3 个参数
  （`cfg80211_ch_switch_notify(dev, chandef, link_id)`）；此宏让它按 4 参数
  （多一个 `punct_bitmap`）调用，那是 Amlogic 5.15 的签名。
- **修法**：注释掉该行，落到 `#elif defined(WCN_HAVE_CFG80211_MLO_LINK_ID)` 的 3 参数分支。

### 5.3 去掉 `-DWCN_CFG80211_HAS_MLO_LINK_ID`（`WIFI/Makefile`）

- **说明**：mainline 6.18 的 `cfg80211_ops` 本就带 MLO `link_id` 参数，
  `wcn_kcompat.h` 的 `#elif LINUX_VERSION_CODE >= 6.1` 会自动提供
  `WCN_HAVE_CFG80211_MLO_LINK_ID`，显式强制是多余的（留着也大多无害，但为一致性一并注释）。

### 5.4 抹平原厂私有符号（`BSP/platform/wcn_boot.c`、`BSP/sdio/sdiohal_main.c`）

Goke + GK6323AB 分支引用了两个原厂内核才有的符号，mainline 无定义，链接必然失败：

- `gokechip_chip_power()`：被 `gk_gpio_set_value()`（GK6323AB 版）调用。本板 WCN 上电
  由设备树 `mmc-pwrseq`（GPIO4_3）完成，故把该函数改为空操作并补 `return 0`。
- `mmc_sdio_set_detect()`：被 `sdiohal_set_card_present()` 调用。本板 SDIO 在线检测
  由 dwmmc + mmc-pwrseq 负责，故去掉该调用，仅保留日志。

### 5.5 固件路径 `unisoc` → `uwe5621ds`（`BSP/platform/wcn_boot.c`、`WIFI/rf_marlin3.c`、`WIFI/dbg_ini_util.c`）

- **现象**：固件已放进 `/lib/firmware/uwe5621ds/`，驱动仍报
  `request_firmware` 找不到、`marlin download timeout`。
- **根因**：CoreELEC 源的两条取固件路径都写死 `/lib/firmware/unisoc/` ——
  `request_firmware()` 快路径用的 `WCN_FW_REQUEST_NAME`（`unisoc/wcnmodem.bin`），
  以及 `filp_open()` 回退循环首候选 `UNISOC_FW_PATH_DEFAULT`；本项目 rootfs
  约定是 `/lib/firmware/uwe5621ds/`，两者不符。
- **修法**：只替换带目录前缀的串（`/lib/firmware/unisoc`、`unisoc/wcnmodem.bin`、
  `unisoc/wcnmodem_usb.bin`）为 `uwe5621ds` 版，**不动** dts 属性名
  `unisoc,uwe_bsp` 等。`rf_marlin3.c` 的 `WIFI_BOARD_CFG_PATH`、`dbg_ini_util.c`
  的 `wifi_dbg.ini` 默认目录一并改，与编译宏
  `UNISOC_WIFI_CUS_CONFIG=/lib/firmware/uwe5621ds` 保持一致。

### 5.6 `MODULE_IMPORT_NS()` 参数改为字符串字面量（`BSP/platform/wcn_boot.c`、`WIFI/wl_core.c`）

- **现象**：`wcn_boot.c` 报
  `error: expected ',' or ';' before 'VFS_internal_I_am_really_a_filesystem_and_am_NOT_a_driver'`，
  BSP 模块编译中断。
- **根因**：Linux 6.13（`torvalds/linux@cdd30eb`）把该宏由
  `MODULE_INFO(import_ns, __stringify(ns))` 改成 `MODULE_INFO(import_ns, ns)`，
  参数从「裸标识符」变为「字符串字面量」；旧写法在 6.18 会展开成非法表达式。
- **修法**：改为 `MODULE_IMPORT_NS("VFS_internal_...")`。这个名字空间 import
  本身仍需要（内核把 `filp_open`/`kernel_read`/`kernel_write` 挂在该名字空间下，
  不 import 会被 modpost 拒绝），只是写法变了。

### 5.7 `del_timer()`/`del_timer_sync()` → `timer_delete()`/`timer_delete_sync()`（`WIFI/*.c`）

- **现象**：`implicit declaration of function 'del_timer_sync'`，WIFI 模块编译失败。
- **根因**：mainline 6.15 移除了这两个旧名（6.2 起现行名是 `timer_delete*`）。
- **修法**：WIFI 侧 17 处（`cfg80211.c`/`qos.c`/`reorder.c`/`tcp_ack.c`）统一改名；
  这些调用都不在条件分支内，6.18 无旧名，必须替换。

### 5.8 `from_timer()` → `timer_container_of()`（`WIFI/*.c`）

- **现象**：`implicit declaration of function 'from_timer'`。
- **根因**：mainline 6.16 把 `from_timer()` 改名为 `timer_container_of()`，参数不变。
- **修法**：4 处（`cfg80211.c`/`qos.c`/`reorder.c`/`tcp_ack.c`）改名。
- **注**：`setup_timer()`/`init_timer()` 不用动——它们只出现在源码里
  `#if LINUX_VERSION_CODE >= KERNEL_VERSION(4,14,0)` 的 `#else`（<4.14）分支，
  6.18 不会编译到那段。

### 5.9 `cfg80211_ops::set_wiphy_params` 增 `int radio_idx` 形参（`WIFI/cfg80211.c`）

- **现象**：`sprdwl_cfg80211_ops` 初始化报
  `incompatible pointer types initializing ... 'set_wiphy_params'`。
- **根因**：mainline 6.17 起该回调签名变为
  `(struct wiphy *wiphy, int radio_idx, u32 changed)`，驱动仍是 2 参版。
- **修法**：给 `sprdwl_cfg80211_set_wiphy_params()` 补 `int radio_idx`（本驱动不用它）。
- **注**：`tdls_mgmt` 的 `link_id`、`change_beacon` 的 `cfg80211_ap_update`、
  `stop_ap`/`add_key`/`set_default_key` 的 `link_id` 等，CoreELEC 源已用
  `LINUX_VERSION_CODE` / `WCN_HAVE_CFG80211_MLO_LINK_ID` 条件编译覆盖，无需再改。

### 5.10 `wakeup_source` 四个旧函数被删除（`BSP/platform/wcn_txrx.c`、`BSP/sdio/sdiohal_common.c`、`BSP/sleep/sdio_int.c`）

- **现象**：`implicit declaration of function 'wakeup_source_create'`（编译器还提示
  "did you mean 'wakeup_source_register'?"），BSP 在 `platform/wcn_txrx.o` 处中断。
- **根因**：mainline 6.11 删除了 `wakeup_source_create()`/`wakeup_source_destroy()`/
  `wakeup_source_add()`/`wakeup_source_remove()`，只留
  `wakeup_source_register(struct device *dev, const char *name)` 与
  `wakeup_source_unregister()`（两者均 `EXPORT_SYMBOL_GPL`，模块可用）。
- **修法**：`create` 改成 `wakeup_source_register(NULL, …)`；紧随其后的 `add` 行删掉
  （`register()` 内部就是 `create()+add()`）；`remove`+`destroy` 两行合并成一次
  `wakeup_source_unregister(…)`。合计 5 处 register、5 处 unregister。
- **注**：`dev` 传 `NULL` 会跳过 sysfs 挂载
  （`drivers/base/power/wakeup.c`：`if (!dev || device_is_registered(dev))`），
  这几个唤醒锁本来就与具体设备无关，语义等价。

### 5.11 `mmc_power_up()`/`mmc_power_off()` 已不是公共/导出 API（`BSP/sdio/sdiohal_main.c`）

- **现象**：编译期能过（驱动自己补了 `extern` 声明），链接阶段报
  `ERROR: modpost: "mmc_power_up" [uwe5621_bsp_sdio.ko] undefined!`。
- **根因**：6.18.67 的 `include/linux/mmc/*.h` 里已无这两个声明；
  `drivers/mmc/core/core.c` 里虽有实现，但**没有** `EXPORT_SYMBOL`，树外模块无法引用。
- **修法**：只出现在 `sdiohal_resume()` 的那段主机电源循环，外面再套一层
  `#if LINUX_VERSION_CODE < KERNEL_VERSION(6, 0, 0)`——mainline（≥6.0）跳过，
  厂商内核（如 Amlogic 5.15）原样保留。该段只在系统 resume 时执行，
  GK6323V100C 的 bring-up 不经过；原有的 `mdelay(5)` 保留。

### 5.12 `sched_setscheduler()` 自 5.9 起不再对模块导出（`BSP/sdio/sdiohal_tx.c`、`sdiohal_rx.c`、`WIFI/rx_msg.c`、`tx_msg.c`）

- **现象**：编译期能过（驱动自带 `extern` 声明），链接阶段报
  `ERROR: modpost: "sched_setscheduler" [uwe5621_bsp_sdio.ko] undefined!`。
- **根因**：5.9 起内核移除 `sched_setscheduler()`/`sched_setscheduler_nocheck()`/
  `sched_setattr()` 的导出（不再允许各驱动自设实时优先级）。**6.18.67 实测**：
  `kernel/sched/syscalls.c` 里 `sched_setscheduler()` 有定义但**无** `EXPORT_SYMBOL`；
  同一文件只导出 `sched_set_fifo` / `sched_set_fifo_low` / `sched_set_normal`
  （均 `EXPORT_SYMBOL_GPL`），声明同在 `include/linux/sched.h`。
- **替代**：`sched_set_fifo(p)` 设为 SCHED_FIFO、优先级 **50**（`MAX_RT_PRIO/2`）；
  `sched_set_fifo_low(p)` 设为 SCHED_FIFO、优先级 **1**。两者都**不接**优先级参数。
- **修法**：本板走 Goke + GK6323AB 的 SDIO 分支，实际编译到的只有四处调用——
  `BSP/sdio/sdiohal_tx.c`（原 `SDIO_TX_TASK_PRIO=89`）、`BSP/sdio/sdiohal_rx.c`
  （原 `SDIO_RX_TASK_PRIO=90`）改用 `sched_set_fifo(current)`；`WIFI/rx_msg.c`、
  `WIFI/tx_msg.c`（原优先级 1）改用 `sched_set_fifo_low(current)`。只服务这一行的
  `struct sched_param` 声明与 `param.sched_priority` 赋值一并删除。
- `BSP/usb/wcn_usb_rx_tx.c` 的 `SCHED_RR` 调用与 `BSP/pcie/edma_engine.c` 的私有形态
  调用都不在 `CONFIG_WCN_SDIO` 的编译范围，未改动。
- **include 链已核实可达**：`sdiohal.h` 第 12 行直接 `#include <linux/sched.h>`；
  WIFI 两个文件经 `<linux/kthread.h>` 到达同一头文件。

### 5.13 `mtty_match_table` 缺全零终止项（`BT/tty-sdio/tty.c`）

- **现象**：装载 `sprdbt_tty.ko` 立刻段错误，`dmesg` 里
  `Unable to handle kernel paging request at virtual address ffff800079037048`
  （`pgd=0`，未映射），栈为
  `of_match_node+0x6c <- of_match_device <- platform_match <- __driver_attach
  <- bus_add_driver <- driver_register <- __platform_driver_register
  <- init_module [sprdbt_tty]`；蓝牙起不来（无 `hci0`）。这条 fault 与
  Wi-Fi 无关，Wi-Fi 侧 `wlan0` 此时已正常。
- **根因**：驱动里一共四张 `of_device_id` 表——BSP 的 `wcn_match_table`、
  `marlin_match_table`，WIFI 的 `sprdwl_of_match`，BT 的 `mtty_match_table`。
  前三张都有一行全零收尾（`{ },`），只有 BT 这张没有。而 6.18.67 的
  `of_match_node()` 遍历是
  `for (; matches->name[0] || matches->type[0] || matches->compatible[0]; matches++)`
  （`drivers/of/base.c`），**靠全零项判断表尾**；缺了它会沿 `.rodata` 一直越界读，
  一旦踩到模块末尾分配之外的未映射页就 Oops。是否踩到取决于该表的落位，
  所以同一次构建里也可能"有时能载入"——但故障是确定的。
- **修法**：给该表补一行全零终止项 `{ },`。
- **配套**：`board/add_wifi.sh` 的 `is_loaded()` 只认 `/proc/modules` 里状态为
  `Live` 的模块——初始化崩溃的模块会以 `Loading` 态残留，否则会被误判成"已加载"
  而静默跳过，蓝牙一直起不来却看不到提示；失败诊断里也新增了这条专属判断。

### 5.14 新内核删除了 `include/linux/of_gpio.h`（9 个文件自适应）

- **现象**：编译当场中断：`BSP/platform/wcn_boot.c:22:10: fatal error:
  linux/of_gpio.h: No such file or directory`（第一个撞上的是它）。
- **根因**：约 7.0-rc1 之后上游的 "Remove `<linux/of_gpio.h>`" 系列把该头连同
  其中仅剩的 `of_get_named_gpio()` 一并移除。6.18 上该头还在（只剩那一行声明），
  所以同一份驱动在 6.18 编得过，问题到 7.x 才暴露。
- **修法**：按内核是否还提供该头自适应（`__has_include`）——老内核照旧包含；
  新内核改用 `include/linux/gpio/legacy.h`，即传统 `gpio_request()`/
  `gpio_direction_input()`/`gpio_direction_output()`/`gpio_to_irq()`/
  `gpio_is_valid()`/`gpio_free()` 的新家（由 `CONFIG_GPIOLIB_LEGACY` 提供，
  `drivers/gpio/Kconfig` 里 `def_bool y`，默认开）。
- **不参与编译的部分**：`of_get_named_gpio()` 的调用点全部落在未启用的
  `CONFIG_WCN_PARSE_DTS` 分支（Goke + GK6323AB 不定义该宏）。
- 涉及文件：`BSP/boot/wcn_integrate.h`、`BSP/boot/wcn_integrate_dev.c`、
  `BSP/platform/gnss/gnss_pmnotify_ctl.c`、`BSP/platform/mem_pd_mgr.c`、
  `BSP/platform/wcn_boot.c`、`BSP/sdio/sdiohal_ctl.c`、`BSP/sdio/sdiohal_main.c`、
  `BSP/sleep/slp_mgr.c`、`BT/tty-sdio/rfkill.c`。

### 5.15 新内核移除了 `strncpy()`（全树自适应）

- **现象**：编译当场中断：`BSP/platform/wcn_dump.c:473:9: error: implicit
  declaration of function 'strncpy' [-Werror=implicit-function-declaration]`。
- **根因**：Linux 7.2（2026-06-20 合并，commit `1a3746ccbb0a`）在历时六年、
  360+ 补丁的清理之后，把 `strncpy()` 连同各架构专属实现一起从内核删除，
  `include/linux/string.h` 里已无该声明。驱动仍在调用它，就成了「隐式声明」；
  构建系统把 `-Wimplicit-function-declaration` 当错误，编译当场中断。
- **修法**：**不做逐点替换**。官方替代 `strscpy()`/`strscpy_pad()` 与 `strncpy()`
  的边界语义并不等价（源串过长时 `strscpy` 只写 `count-1` 字节并保证 NUL，
  而 `strncpy` 写满 `count` 字节且不终止），逐点替换必须逐个核对用法、风险高。
  改为按内核版本自适应：7.2 起在文件最前面补一个与旧内核 `lib/string.c` 逐字一致的
  `static inline strncpy()`（语义零变化），7.1 及更早仍用内核自带的（不定义，
  避免重复声明）。脚本自动扫描整棵源码树（`BSP/` + `WIFI/` + `BT/`），凡出现
  独立 `strncpy(` 调用的 `.c`/`.h` 都补，插入点取该文件第一条 `#include` 之前。
- **为什么可以放心**：补进去的实现与 6.18 上内核自带的那份逐字一致，两个内核树
  行为完全相同；等驱动上游跟进 `strscpy()` 后删掉本段即可。

### 5.16 新内核的 `linux/kmod.h` 不再包含 `linux/umh.h`（2 个文件自适应）

- **现象**：编译当场中断：
  `BSP/platform/rdc_debug.c:81:18: error: implicit declaration of function
  'call_usermodehelper' [-Werror=implicit-function-declaration]`，紧跟
  `BSP/platform/rdc_debug.c:82:17: error: 'UMH_WAIT_PROC' undeclared`。
- **根因**：`call_usermodehelper()` 与 `UMH_WAIT_*` 一直声明在
  `include/linux/umh.h`，而驱动**并没有直接包含**这个头，它拿到声明靠的是一条
  间接链：

  ```text
  BSP/platform/mdbg_type.h -> <linux/module.h> -> <linux/kmod.h> -> <linux/umh.h>
  ```

  6.18 的 `kmod.h` 里带着 `#include <linux/umh.h>`，所以链是通的；7.4 把末段砍掉
  后链就断了。上游改动为 commit `d6bfb4a05aff`（"module: Bring includes in
  linux/kmod.h up to date"，Petr Pavlu，2026-09-11），理由是把 `kmod.h` 单独
  预处理的输出从 1.5 MB 压到 10 kB，因此只保留 `compiler_attributes.h`、
  `errno.h`、`types.h` 三个依赖。`v7.3` 及更早仍在包含 `umh.h`，`v7.4-rc1` 起
  已无，所以只有 7.4 才暴露。
- **修法**：与 5.14 同一套自适应写法——凡出现独立 `call_usermodehelper(` 调用的
  文件，都在第一条 `#include` 之前显式补一次包含：

  ```c
  #if defined(__has_include)
  #  if __has_include(<linux/umh.h>)
  #    include <linux/umh.h>
  #  else
  #    include <linux/kmod.h>
  #  endif
  #else
  #  include <linux/kmod.h>
  #endif
  ```

  新内核（6.18、7.x，含厂商 5.15）都有 `umh.h`，走第一支；万一某个老内核没有，
  退回 `kmod.h`（老内核的 `kmod.h` 自带这条链），两个分支都不会重复声明。
- 涉及文件：`BSP/platform/rdc_debug.c`（**本板会编到**，`CONFIG_WCN_SDIO=y`）、
  `BSP/platform/gnss/gnss_dump.c`（`CONFIG_WCN_GNSS`）、
  `BSP/usb/wcn_usb.c`（`CONFIG_WCN_USB`）——后两个在 Goke 分支的 `BSP/Makefile`
  里都是注释掉的，不参与本板编译，一并补上是为了将来打开这两个宏时不再复现。

## 6. 模块加载时序

顺序不能颠倒，且**中间要等 2~3 秒**：

```sh
# 1) SDIO 桥（必须先）
insmod /lib/modules/$(uname -r)/extra/uwe5621/uwe5621_bsp_sdio.ko
sleep 3

# 2) Wi-Fi（依赖桥就绪 + cfg80211/mac80211 已载）
#    cfg80211 与 mac80211 是两个独立模块，必须分开 modprobe；
#    写成 `modprobe mac80211 cfg80211` 会把 cfg80211 当成 mac80211 的参数，
#    内核报 "mac80211: unknown parameter 'cfg80211' ignored"，且不保证 cfg80211 已载。
modprobe cfg80211
modprobe mac80211
insmod /lib/modules/$(uname -r)/extra/uwe5621/sprdwl_ng.ko

# 3) 蓝牙：sprdbt_tty 只向用户空间暴露 /dev/ttyBT0，不注册内核 hci_dev，
#    所以还需"建节点 + 解 rfkill + btattach 挂 H4"三步，hci0 才会出现。
insmod /lib/modules/$(uname -r)/extra/uwe5621/sprdbt_tty.ko
modprobe hci_uart
modprobe bluetooth
BTNODE=/dev/ttyBT0
[ -e "$BTNODE" ] || mknod "$BTNODE" c "$(awk '$2=="ttyBT"{print $1}' /proc/devices)" 0
rfkill unblock bluetooth
btattach -B "$BTNODE" -P h4 &
```

- `uwe5621_bsp_sdio.ko` 必须先行且**等够 2~3 秒**再装 Wi-Fi，否则拿不到芯片 ID、
  停在握手阶段。
- 稳定后写 `/etc/modules-load.d/uwe5621.conf` 时，`sleep` 段要用 systemd 的
  `ExecStartPre=/bin/sleep 3` 之类表达，不要只写模块名。

## 7. 目录约定

```
drivers-external/
├── README.uwe5621ds.md        本文件
└── uwe5621/                   树外驱动源码（fetch 脚本拉到此处；存在 BSP/Makefile 才编译）
    ├── BSP/                   WCN 核心（platform/ sdio/ boot/ fw/）-> uwe5621_bsp_sdio.ko
    ├── WIFI/                  Wi-Fi（cfg80211）                    -> sprdwl_ng.ko
    └── BT/tty-sdio/           蓝牙 TTY over SDIO                   -> sprdbt_tty.ko
firmware-external/
└── uwe5621/                   固件（随 rootfs 分发到 /lib/firmware/uwe5621ds/）
```

> ko 与固件都不进 `Image`，不占用 boot 分区 14 MiB 上限；它们随 rootfs 分发。

## 8. 内核配置（已在 mediabox_q7_defconfig 打开）

```
CONFIG_WIRELESS=y（由 CFG80211 选中）
CONFIG_CFG80211=m
CONFIG_MAC80211=m
CONFIG_FW_LOADER=y
CONFIG_MMC=y / CONFIG_MMC_DW=y / CONFIG_MMC_DW_HI3798MV200=y
CONFIG_BT=m / CONFIG_BT_HCIUART=m
CONFIG_BT_HCIUART_H4=y（H4 是 bool 且无 default y；漏了它 btattach -P h4 必失败，见 §11）
CONFIG_RFKILL=y
CONFIG_RTC_CLASS=y（树外 sprdbt_tty.ko 引用 rtc_time64_to_tm，见 §9）
CONFIG_SUSPEND=y（=> select CONFIG_PM_SLEEP；树外 WIFI 的 wakeup_source_register 依赖本项，见 §11）
```

> **`CONFIG_PM_SLEEP` 是本驱动的第三个隐藏前置。** 它不是随手可省的配置项：
> 未定义它时，`include/linux/pm_wakeup.h` 会把 `wakeup_source_register()` 塌缩成
> `static inline ... { return NULL; }` 空桩。`sprdwl_cmd_init()`（`WIFI/cmdevt.c`）拿到
> NULL 后 `return -EINVAL`，**跳过了后面的 `init_completion(&cmd->completed)`**；紧接着
> `sprdwl_sync_version()` 对这份「全零 completion」调 `wait_for_completion_timeout()`，
> 内核 `__wait_for_common` 对 `task_list` 做 `list_add`，向 NULL 地址写指针，直接 Oops
> （Data abort，`WnR=1`，addr=0）。`CONFIG_PM_SLEEP` 是无 prompt 的 bool，只能被
> `SUSPEND || HIBERNATE_CALLBACKS` select，故这里开 `CONFIG_SUSPEND=y` 即可。不主动写
> `/sys/power/state` 就不会 suspend，对开机与日常使用无副作用。

## 9. 编译与产物

1. 先拉取并打补丁：

   ```sh
   ./scripts/fetch-uwe5622.sh --check    # 只报告会改什么，不动文件
   ./scripts/fetch-uwe5622.sh            # 真拉取 + 真打补丁
   ```

2. 构建脚本与 CI 检测到 `drivers-external/uwe5621/BSP/Makefile` 存在时，按标准 kbuild
   外部模块方式分三段编译（顺序 BSP → WIFI → BT，方向不可写反）：

   ```sh
   GK="CFG_GK_WIFI_DEVICE_UWE5621=y CFG_GK_WIFI_GK6323AB=y"
   make -C <内核树> M=<本目录>/BSP  ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
     KERNELRELEASE=<版本串> $GK modules                      # -> uwe5621_bsp_sdio.ko
   make -C <内核树> M=<本目录>/WIFI ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
     KERNELRELEASE=<版本串> $GK UNISOC_WIFI_CUS_CONFIG=/lib/firmware/uwe5621ds modules   # -> sprdwl_ng.ko
   make -C <内核树> M=<本目录>/BT/tty-sdio ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
     KERNELRELEASE=<版本串> $GK CURFOLDER=<本目录>/BSP modules                          # -> sprdbt_tty.ko
   ```

   - WIFI 与 BT 都经各自 Makefile 的 `KBUILD_EXTRA_SYMBOLS` 解析 BSP 导出的符号
     （`sprdwcn_bus_*` / `start_marlin` / `marlin_*` 等），因此 **BSP 必须最先编**，
     先产出 `BSP/Module.symvers`。
   - `CURFOLDER` 必须显式指向 BSP 目录，BT 的 `-I$(CURFOLDER)/include` 与
     `KBUILD_EXTRA_SYMBOLS` 都依赖它。
   - 基础模块名由 `BSP/Makefile` 的 `MODULE_NAME := $(BSP_CHIP_ID)_bsp_$(WCN_HW_TYPE)`
     决定：Goke + UWE5621 分支 `BSP_CHIP_ID := uwe5621`、`WCN_HW_TYPE := sdio`，
     故是 **`uwe5621_bsp_sdio.ko`**。
   - 三个 ko 装进模块树 `lib/modules/<版本串>/extra/uwe5621/` 并重建 depmod，随
     `modules.tar.gz` 分发；源码目录不存在则跳过，不影响内核本体构建。

   > **一处构建前置**：蓝牙模块 `sprdbt_tty.ko` 引用内核导出符号 `rtc_time64_to_tm`
   > （定义在 `drivers/rtc/lib.c`，只在 `CONFIG_RTC_LIB` 下编译，而 `RTC_CLASS` 内含
   > `select RTC_LIB`）。defconfig 未开 `CONFIG_RTC_CLASS=y` 时，modpost 会报
   > `"rtc_time64_to_tm" [tty-sdio/sprdbt_tty.ko] undefined!` 并中止整个树外编译。
   > 本仓 `mediabox_q7_defconfig` 已包含该项（见 §8）。

   > 旧写法 `make -C drivers-external/uwe5621 KERNELDIR=... modules` 方向反了：
   > kbuild 不介入，`$(src)` 为空，报 `cd: can't cd to ...` 与 `No rule to make target 'modules'`。
   > 顶层自带 Makefile 则是 Amlogic 专用（写死 `CFG_AML_WIFI_DEVICE_UWE5621=y`），本板不调它。

3. 设备树：Goke 分支关闭了 `CONFIG_WCN_PARSE_DTS`，`marlin_match_table` 不编译进来，
   驱动也不从设备树读 GPIO/时钟/regulator。此时 `marlin_init()` 会自行
   `platform_device_register()` 一个 `name = "uwe_bsp"` 的平台设备，platform 总线靠
   **名字相同**（`pdev->name` == `drv->name`）完成绑定并调用 `marlin_probe()`。
   所以 `dts/gk6323v100c-mediabox-q7.dts` 里**不需要、也不能有** `uwe_bsp` 节点：
   多出的同名设备会让 `probe` 跑两遍。上电由 `wlan_pwrseq`（mmc-pwrseq，GPIO4_3）负责。

## 10. 板端加载与验证

```sh
# 1) 总线应能枚举到 SDIO func（芯片 ID 期望 0x56630001）
ls /sys/bus/sdio/devices
dmesg | grep -i mmc1

# 2) 按 §6 的时序装载三个 ko，再看固件与 wlan0
dmesg | grep -iE "uwe|sprd|wcn|firmware"   # 期望 chipid: 0x56630001、sdiohal:probe ok、注册 wlan0

# 3) 蓝牙：查 tty 节点、rfkill 与 hci0（Debian 13 / bluez 5.7x 无 hciconfig）
ls -l /dev/ttyBT0                            # 无则按 §6 用 mknod 创建
rfkill list bluetooth                        # Soft blocked 应为 no
btattach -B /dev/ttyBT0 -P h4 &              # 挂 H4；成功后出现 hci0
ls /sys/class/bluetooth/                     # 期望 hci0
bluetoothctl list                            # 查看控制器

# 4) 联网
ip link set wlan0 up
wpa_supplicant -i wlan0 -c /etc/wpa_supplicant.conf
```

成功判据：`dmesg` 出现 `chipid: 0x56630001` 与 `sdiohal:probe ok`；`ip link` 出现
`wlan0`；无 `firmware load failed` / SDIO `-110` 超时；能同时扫到 2.4G 与 5G 热点并关联。

## 11. 已知坑位

- **枚举不到卡（无 new SDIO card）**：查 GPIO4_3 复位时序、SDIO 上拉与电源；先维持 25 MHz。
- **卡枚举 OK 但无中断 / wlan0 不出现**：in-band 与 OOB 选错。本板默认 in-band
  （`cap-sdio-int` / `cap-sdio-irq`），不要在 dts 里凭空加 OOB `interrupts`。
- **只有 SDIO 卡、无 wlan0**：驱动没编/没装进去，或设备树里多加了 `uwe_bsp` 节点
  （见 §9.3，重复 probe 会把驱动状态改坏）。
- **编译期 filldir / ch_switch_notify 报错**：§5.1 / §5.2 未打（5.15 专属宏未去）。
- **链接期 `gokechip_chip_power` / `mmc_sdio_set_detect` undefined**：§5.4 未打。
- **链接期 `sched_setscheduler` undefined**：§5.12 未打（5.9 起该符号不再对模块导出，
  改用 `sched_set_fifo` / `sched_set_fifo_low`）。
- **firmware load failed**：固件路径/文件名与驱动期望不符，或没进 rootfs。
  先确认 §5.5 已打（驱动找 `/lib/firmware/uwe5621ds/`，不是 `unisoc/`）；
  `dmesg` 会打印它实际 `request_firmware` 的名字，按那个名字放。
- **一连 AP 就崩**：驱动与固件不同源，或 ini 校准不匹配本板天线（§4）。
- **蓝牙不通（无 hci0）**：`sprdbt_tty` 只暴露 `/dev/ttyBT0`，不注册内核 `hci_dev`，
  所以模块装载成功也未必有 `hci0`。依次确认：① `ls /dev/ttyBT0` —— 该 tty 是
  `TTY_DRIVER_TYPE_SYSTEM`，`tty_register_driver()` 不自动建设备节点，没有就用
  `/proc/devices` 里的 `ttyBT` 主设备号 `mknod /dev/ttyBT0 c <major> 0`；
  ② `rfkill list bluetooth` 的 `Soft blocked` 是否为 `yes`（驱动
  `rfkill_init_sw_state(..., true)` 默认软阻断），是就 `rfkill unblock bluetooth`；
  ③ 用 BlueZ5 的 `btattach -B /dev/ttyBT0 -P h4` 挂 H4（`hciattach`/`hciconfig` 已淘汰）。

## 12. 能抄与不能抄

- **能抄**：驱动本体、§5 十三组补丁、§4 固件布局与命名、§6 加载时序——都与 SoC 无关。
- **不能抄**：Amlogic 平台 `meson-gx` 的「多 slot / 时分复用 / fastpath」与 e900 的引脚、
  overlay 写法。那是为「Wi-Fi 与 SD 卡共用同一条总线」造的；**本板 SDIO 是独立控制器
  （mmc1 `0xf9c40000`），不共用，也就不需要这套时分折腾**。
- **只有本板要做**：设备树里描述这条 SDIO 总线、接上 GPIO4_3 复位，并把编译宏指到
  Goke + GK6323AB 分支。**不要**加 `unisoc,uwe_bsp` 节点（见 §9.3）。

---

## 13. 蓝牙 init 命令跳过（编进内核，替代参考库的 kretprobe）

蓝方初始化时 BlueZ 要发两条命令，Marlin3E 都不好好答应：

| Opcode | 命令 | 固件行为 |
| --- | --- | --- |
| `0x0C45` | HCI Write Inquiry Mode | 不响应 |
| `0x080F` | HCI Write Default Link Policy Settings | 回 EINVAL |

结果是控制器 init 卡到 `HCI_CMD_TIMEOUT`，`hci0` 起不来。
30395597/uwe5621ds-wifi-bt 用 `skip_inq_mode.ko`（kretprobe）把这两个
`net/bluetooth` 静态函数强返 0 来绕过。

**本仓不走 kretprobe**，原因：官方 `linux-6.18.y` 把 kprobes 的 Kconfig 裁掉了
（`kernel/Kconfig.kprobes` 不在树里，`kernel/Makefile` 里 `obj-$(CONFIG_KPROBES)`
留着但 `CONFIG_KPROBES` 无从配置），kretprobe 反而不可用。改法：

- `scripts/patch-kernel-bt-marlin3e.py` 把 `net/bluetooth/hci_sync.c` 的
  `hci_write_inquiry_mode_sync()` / `hci_setup_link_policy_sync()` 两个函数体
  用 `#ifdef CONFIG_BT_SKIP_UWE5621DS_INIT_CMDS / #else / #endif` 包起来；
- 并在 `net/bluetooth/Kconfig` 新增同名 `bool` 开关；
- `configs/mediabox_q7_defconfig` 置 `CONFIG_BT_SKIP_UWE5621DS_INIT_CMDS=y`；
- `scripts/build-kernel.sh` 与 CI 在编译前自动调用该脚本（幂等）。

行为与 kretprobe 等价（init 序列不再发这两条命令），但不引入任何外部 `.ko`。

板端用户态那一整套（加载顺序、BT 延后上电、自愈、体检/验收）见 `board/uwe5621/`。
