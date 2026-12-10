# 板载无线启用套件（UWE5621DS / GK6323V100C MediaBox Q7）

把 Wi-Fi 与蓝牙**同时**跑起来、并在开机后自动恢复的一整套板端脚本 + systemd 单元。

结构与思路参考成熟库
[30395597/uwe5621ds-wifi-bt](https://github.com/30395597/uwe5621ds-wifi-bt)
（Amlogic S905L3A 实测跑通），按本板（Goke GK6323V100C）本地化。

---

## 1. 与参考库的三处实质差异（务必先读）

| 项目 | 参考库（Amlogic） | 本板（Goke Q7） | 原因 |
| --- | --- | --- | --- |
| 驱动来源 | 用内核树内自带的 `uwe5622` 模块，**不重编** | 必须用自编的 Goke 分支模块 | 上游 `armbian/uwe5622` 只有 Allwinner/Rockchip 平台分支，**没有 Goke**；GK6323 上 `marlin_chip_en()` 会走 dummy 分支、芯片不上电。本仓用 CoreELEC/uwe5631-aml 的 `CFG_GK_WIFI_DEVICE_UWE5621` + `CFG_GK_WIFI_GK6323AB` 分支编出三模块 |
| 蓝牙 init 命令跳过 | `skip_inq_mode.ko`（kretprobe） | **内核源码补丁**，编译期跳过 | 参考库只能用 ophub 预编译内核包，改不了源码；官方 `linux-6.18.y` 又把 kprobes 的 Kconfig 裁了（`CONFIG_KPROBES` 不可配），kretprobe 反而不可用。我们自编内核，改 `net/bluetooth/hci_sync.c` 更干净，见 `../../scripts/patch-kernel-bt-marlin3e.py` |
| SDIO 控制器 | Amlogic `meson-gx-mmc` / `ffe05000.mmc` | Goke `dwmmc_hi3798mv200` / `f9c40000.mmc` | 自愈脚本 rebind 的节点名不同 |

**完全照搬（与 SoC 无关）的部分**：加载顺序、BT 延后纪律、固件检查、
保守自愈、NM dispatcher、验收/体检脚本。

---

## 2. 三条硬纪律

1. **驱动一律 `modprobe`，绝不 `insmod` 别处的 `.ko`。**
   三个模块来自 `/lib/modules/$(uname -r)/extra/uwe5621/`，vermagic 与本内核一致；
   混用不同内核编的 `.ko` 会 Oops。
2. **蓝牙只能在 wlan0 已关联之后上电。**
   BT 一上电就占用共享的 Marlin RF，固件会拒掉 Wi-Fi 的 connect，且不会自己恢复。
   `bt-load.sh` 在 wlan0 关联前直接退出（不加载 BT），由 NetworkManager dispatcher
   在连上后拉起。
3. **绝不在 BT 活着时 `kill` 它的挂载进程（btattach / hciattach）。**
   强杀会走 `sprdbt_tty` 的 release 路径，触发段错误并留下残模块。

---

## 3. 与 netplan 的关系（本板特有）

本板的 wlan0 地址与 AP 由 **netplan** 指定（`/etc/netplan/*.yaml` 的 `wifis:`
段，renderer 为 **systemd-networkd** —— 本板没有 NetworkManager），所以：

- `load.sh` 只负责**加载驱动 + 关省电**，不碰 IP、不改路由、不动 netplan。
- `apply-nm-profiles.sh` 是**可选**工具，只在你打算弃用 netplan、改用 nmcli
  直管 profile 时才用；两套同时管 wlan0 会互相打架。
- `UWE_NETPLAN_MANAGED=1` 时，`verify.sh` 只做只读检查，不改任何连接配置。

### 3.1 开机为什么不生效（netup 补的就是这一下）

netplan **没有守护进程**。开机时它只做到"把后端配置生成到 `/run`"这一步，
真正把 `.network` 落到接口上、把 WiFi 关联起来的是 **systemd-networkd**。
而 Debian 默认**不启用** `systemd-networkd.service`，于是实测会看到：
驱动、固件、蓝牙全正常，wlan0 也建好了、MAC 也已经是 netplan 里指定的值，
但两个网卡都没有地址、wlan0 也没关联；手工 `netplan apply` 一下就全好。

`uwe5621-netup.service`（oneshot，`After=uwe5621-wifi.service network.target`）
把这一下自动化：等 wlan0 出现并稳定 → 后端没启用就补一次 `enable` →
`netplan apply` → 等关联，没关联再有限次重试。**已经关联时秒退**，不改任何东西。

只报告、不改动：

```bash
sudo bash /opt/uwe5621/netup.sh --check
```

---

## 4. 本套件包含什么

```
README.md                 本文件
install.sh                板上安装器（备份 → 装脚本/服务 → 建站点配置，不重启、不改路由）
uwe5621.conf.example      站点参数模板（复制成 /etc/uwe5621.conf 后填）
load.sh                   WiFi：modprobe 顺序加载 + 关省电
bt-load.sh                BT：等 wlan0 关联后才上电、mknod tty、rfkill unblock、挂 H4
keepalive.sh              保守自愈（默认启用，不卸载模块、不重启、不 kill）
recover-wifi.sh           SDIO 软复位（只 rebind f9c40000.mmc，绝不碰 eMMC f9830000.mmc）
wifi-guard.sh             RX-stall 守卫（可选，默认禁用）
diagnose.sh               只读体检（模块/固件/计数器/BT），报告写 /root/
verify.sh                 冷启动验收（关联、丢包、路由、BT、计数器）
apply-nm-profiles.sh      NetworkManager profile 治理（可选，交互式）
netup.sh                  开机把 netplan 落到实处（等 wlan0 → 补 enable 后端 → apply → 验关联；--check 只报告）
systemd/                  uwe5621-wifi / -bt / -bt-retry(.timer) / -keepalive(.timer) / -wifi-guard / -netup 单元
networkmanager/           99-uwe5621-bt.sh（NM dispatcher：wlan0 关联后拉起 BT）
```

蓝牙那两条 init 命令的跳过**已经编进内核**（`CONFIG_BT_SKIP_UWE5621DS_INIT_CMDS=y`），
所以本目录**没有** `skip_inq_mode.c` / `.ko`。

---

## 5. 部署步骤

```bash
# 1) 先把自编内核与模块刷上板（见仓库根 README）：
#    kernel.img -> mmcblk0p4；modules.tar.gz -> 解进 rootfs 的 /lib/modules/<release>/
# 2) 放固件（两个文件，见 firmware-external/uwe5621/README.txt）：
#    /lib/firmware/uwe5621ds/wcnmodem.bin
#    /lib/firmware/uwe5621ds/wifi_56630001_3ant.ini
# 3) 装本套件（会自动把 systemd-networkd 设为开机自启，并装 uwe5621-netup.service）
sudo bash board/uwe5621/install.sh
sudo nano /etc/uwe5621.conf          # 填 SSID / 网关等
sudo reboot
# 4) 冷启动验收
sudo bash /opt/uwe5621/verify.sh
```

排障时先跑只读体检：

```bash
sudo bash /opt/uwe5621/diagnose.sh    # 报告在 /root/uwe-diag-<时间戳>.txt
```

---

## 6. 手动一次性装载（不想装服务时）

仓库里另有 `board/add_wifi.sh`，是早期的手动一键装载 + 自检脚本，
装载逻辑与本套件一致，可单独使用。两者不要同时跑。

手动路径下，驱动装完后同样要 `sudo netplan apply`（或 `sudo bash /opt/uwe5621/netup.sh`）
把配置落到接口上，否则 wlan0 只会停在未关联状态。
