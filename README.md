# GK6323V100C（MediaBox_Q7_Sumavision）开发档案

> **冻结日期**：2026-11-30　｜　**最后更新**：2026-12-12（收尾阶段，见 §11）
> **项目状态**：可用。Debian Trixie + Lyrion Music Server 已长期稳定运行；5 分区大分区、板载无线（Wi-Fi + 蓝牙）与 NFS 开机自动挂载均已收尾。
> **适用整机**：数码视讯 **MediaBox Q7**（Sumavision Q7，国科微 GK6323V100C 方案），**1 GiB（LPDDR4X，单颗）+ 8 GB eMMC**。
> **关于“朝歌 Z71A”**：那是**内核原作者使用的开发板**（朝歌 Z71A / EC-MA01，规格 **2 GiB + 32 GB**），本档设备树基线取自它，也正是“memory 节点写死 2 GiB”的来源。**它不是这台盒子本身**，两者切勿混为一谈。
> **设备树两份**：`dts/gk6323v100c-mediabox-q7.dts`（本机 1 GiB，**构建与刷机用**）与 `dts/gk6323v100c-chaoge-z71a.dts`（2 GiB 开发板参照版，**不参与构建**）；两份内容一致，只在 `memory@0` 容量与 vdp 保留区上有差别。

本文档用于交接。凡涉及路径、文件名、分区、地址、配置分层，一律以本档与仓库原文为准，不再凭记忆或旧版本改写。

---

## 0. 一句话总结

把一台原厂 Android 机顶盒（**数码视讯 MediaBox Q7**）改成跑**主线 Linux 7.4-rc3 + Debian Trixie** 的音乐服务器（Lyrion Music Server）。
五个"整机不能用"的硬故障已全部解决：**扫库即重启、systemd 服务全线起不来、eMMC 慢、USB 声卡不认、看门狗告警**。
两处已知放弃/未决：板载 ES8316 codec（i2c2 总线不通）、eMMC DDR50（需配套写 CRU 时钟驱动）。

---

## 1. 项目目标与最终形态

| 层 | 选型 | 说明 |
| --- | --- | --- |
| 内核 | mainline `7.4.0-rc3` | 仓库 `torvalds/linux.git`，补丁库 `rmoyulong/histb-mainline_patches` |
| 用户态 | Debian Trixie | 由 `create_trixie_rootfs.yaml` 用 debootstrap 生成 |
| 应用 | Lyrion Music Server（`squeezeboxserver`） | 服务单元名 `squeezeboxserver`，uid/gid 1000 |
| 音乐库 | NAS `192.168.31.60:/mnt/music/music` | **NFS v3** 挂到 `/mnt/NAS`，459 GB |
| 声音输出 | USB 声卡（`4c4a:4155` Jieli 复合设备） | 板载 ES8316 放弃，见 §5.9 |
| 存储布局 | eMMC `/dev/mmcblk0` | 根文件系统 = `p5`（大分区 / 5 分区）；见 `docs/partition-layout.md` |

---

## 2. 硬件事实清单

以下全部为本次开发中**实测/实读**所得，是后续一切工作的前提。

| 项目 | 实测值 | 依据 |
| --- | --- | --- |
| 整机型号 | 数码视讯 MediaBox Q7（Sumavision Q7） | 用户确认；公开资料同为 GK6323V100C / 1G 内存 + 8G eMMC 方案 |
| SoC | 国科微 GK6323V100C | 整机丝印、原厂 dtbo |
| CPU | 4×Cortex-A55 | 设备树、`/proc/cpuinfo` |
| 中断控制器 | GICv3（GICD `0xf1000000` / GICR `0xf1040000`） | 非 GIC-400 |
| **内存** | **1 GiB**（单颗） | 颗粒丝印 `CXDB3ABAM`（长鑫 CXMT，CXDB3ABAM-MK = LPDDR4X 8Gbit = 1GiB 单颗），无第二颗；`free -m` = 986 MB |
| eMMC | 三星 `KLM8G1GETF-B041`，8 GB | 颗粒丝印 |
| 网口 | 板载百兆（`hisilicon,hisi-femac-v2` + 内置 FE PHY） | MDIO 地址 **1**（非 2） |
| MAC | `06:3B:82:1D:A2:43` | U-Boot 从 `deviceinfo` 分区读出并打印 |
| USB | EHCI + OHCI，**无 xHCI** | 真机只有两个主机控制器 |
| USB PHY | INNO USB2 PHY 单实例双端口，基址 `0xf9865000` | 主线 mv200 dtsi 同源 |
| I2C | 3 路，`hisilicon,hix5hd2-i2c`（原厂三条均 okay） | 原厂 dtbo + `ls /dev/i2c-*` |
| RTC | PCF8563 @ i2c2 `0x51` | **不应答**，见 §5.9 |
| 板载 codec | ES8316 @ i2c2 `0x10` | **不应答**，见 §5.9 |
| 音频控制器 | AIAO @ `0xf8cd0000`（`hi3798mv200-aiao-i2s` 同源） | 板载 I2S 送 ES8316 |
| 看门狗 | SP805 @ `0xf8a2c000` | 已修好，`/dev/watchdog` 存在 |
| 控制台 | `ttyAMA0`（PL011 @ `0xf8b00000`） | `console=ttyAMA0` |
| CRU/CRG | `clock@f8a22000`（0x400） | 三重依据见 §5 与 dts 注释 |

### 2.1 分区表（`blkdevparts`，来自内核命令行）

2026-12 起本机由原厂 18 分区改为「大分区（作者/官方 5 分区）」，rootfs 占满余下空间：

```
mmcblk0: 1M(fastboot),1M(bootargs),1M(hwconfig),16M(kernel),-(rootfs)
```

| 关键分区 | 设备节点 | 起始 / 长度 | 用途 |
| --- | --- | --- | --- |
| kernel | `/dev/mmcblk0p4` | 3M / 16M | `kernel.img`（骨架+dtb+Image，gzip 自解压 uImage） |
| rootfs | `/dev/mmcblk0p5` | 19M / `-`（占满 ≈ 7.26 GiB） | `root=/dev/mmcblk0p5`，Debian Trixie 根 |

相对作者原始 5 分区表，**唯一改动是 rootfs 的 Length 由 `1024M` 改为 `-`**。
命令行由 `kernel.config` 的 `CONFIG_CMDLINE`（`CONFIG_CMDLINE_FORCE=y`）下发。

### 2.2 启动链路（真机实测，勿搞错）

- U-Boot 把 p4 整分区（16 MiB）读到 `0x04000000`：`mmc read 0 0x04000000 0x1800 0x8000`，再 `bootm 0x04000000` 执行其中的 bundle uImage。
- p4 是 `-A arm -O u-boot -T standalone -C gzip` 的 legacy uImage，载入/入口 `0x12000000`；引导码把 DTB 搬到 `0x00020000`、arm64 Image 搬到 `0x02000000`，再进 BL31。
- 设备树已内嵌进 `kernel.img`，**不再单独刷 dtbo**，也没有 16 KiB dtbo 读取窗口约束 —— 因此不再需要 `head.S` 的 dtb 兜底补丁，工作流里那一步已显式跳过。

---

### 2.3 板载无线（UWE5621DS）

- 模组：紫光展锐 **UNISOC UWE5621DS**（Marlin3E 固件）；Wi-Fi 802.11 a/b/g/n/ac 2T2R 双频走 **SDIO（mmc1，`0xf9c40000`）**，蓝牙走 **TTY over SDIO**；复位脚 **GPIO4_3**。
- 驱动不在主线：`scripts/fetch-uwe5622.sh` 拉 CoreELEC/uwe5631-aml 源（`linux-5.15` 分支的 Goke + GK6323AB 子分支），编出 `uwe5621_bsp_sdio.ko` / `sprdwl_ng.ko` / `sprdbt_tty.ko`，随 `modules.tar.gz` 装到 `/lib/modules/<release>/extra/uwe5621/`。
- 固件放板上 `/lib/firmware/uwe5621ds/`（`wcnmodem.bin` + wifi ini），**既不进 `kernel.img`，也不进 `modules.tar.gz`**；落位说明见 `firmware-external/uwe5621/README.txt`。
- 板端套件在 `board/uwe5621/`：`install.sh` 装 systemd 单元与每 60 秒重试的蓝牙配对定时器，`add_wifi.sh` 做加载自检。

## 3. 软件栈与仓库结构

### 3.1 仓库

- 名称：**GK6323V100C**（本地目录曾用名 `hataketsu_GK6323V100C`，用户本地路径 `D:\tools\redmi ax6 openwrt\hataketsu_GK6323V100C`）
- 地址：`https://github.com/rmoyulong/GK6323V100C`
- 触发：push 到 `master`/`main`（限 `gk6323.yml`、`kernel.config`、`slim.config`、`apply_histb_patches.sh`、`dts/*.dts`、`dts/check-dts.py`），另有 `workflow_dispatch`

### 3.2 目录结构（勿臆造路径）

```
GK6323V100C
├── apply_histb_patches.sh              # 根目录，打补丁入口（CI 调用）
├── backup/                             # 救砖通道（大分区 / 5 分区口径）
│   ├── README.md                       # 救砖件清单、包内各项来源与口径说明
│   └── HiTool-Debian13.8-Linux-6.18.67-mediabox-q7.zip   # 完整整机包（五项镜像 + 四份分区表 XML）
├── board/                              # 板端脚本
│   ├── add_wifi.sh                     # 无线加载自检
│   └── uwe5621/                        # 板载无线套件：加载 / 联网 / 自愈 / systemd 单元
├── docs/
│   ├── build-and-flash.md
│   ├── partition-layout.md
│   └── troubleshooting.md
├── drivers-external/                   # 树外驱动（源码由 CI 运行时拉取，不入库）
│   ├── README.uwe5621ds.md             # UWE5621DS 端口说明与排障
│   └── uwe5621/                        # 占位目录，由 scripts/fetch-uwe5622.sh 填充
├── dts/
│   ├── check-dts.py                    # 设备树静态校验
│   ├── gk6323v100c-mediabox-q7.dts     # ★ 本机构建用（1 GiB），产物 gk6323v100c-mediabox-q7.dtb
│   ├── gk6323v100c-chaoge-z71a.dts      # 2 GiB 朝歌 Z71A（2G 工作流构建）
│   └── gk6323v100c-chaoge-z71a-auto-mac.dts   # 同上，MAC 构建时注入
├── firmware-external/                  # 无线固件落位说明（固件文件本身放板上）
│   └── uwe5621/
├── flash/                              # 大分区落地件
│   ├── 分区表_大分区.xml                # fastboot/bootargs/hwconfig/kernel/rootfs 五项，rootfs 占满余下
│   └── README.md                       # 分区表 / p4 kernel.img 内部布局 / 刷写顺序
├── gk6323-cru-reference/               # 原厂反编译设备树与 CRG 参考（核对寄存器口径）
├── patches/                            # 内核补丁
│   └── 900-01-clk-add-gk6323v100c-crg-driver.patch   # CRG 门控与复位驱动
├── .github/workflows/gk6323.yml        # 主构建工作流（1 GiB 本机）
├── .github/workflows/gk6323-2G.yml     # 2 GiB 版工作流（朝歌 Z71A）
├── .github/workflows/create_trixie_rootfs.yaml   # rootfs 生成
├── kernel.config                       # 功能配置层（只写启用项）
├── slim.config                         # 裁剪配置层（只写关闭项）
├── README.md
└── scripts/                            # 构建与板端脚本（bundle 组装、驱动拉取、补丁、打包、刷写）
```

### 3.3 工作流关键变量（基线值）

| 项 | 值 |
| --- | --- |
| ARCH / CROSS_COMPILE | `arm64` / `aarch64-linux-gnu-` |
| 内核仓库 | `https://github.com/torvalds/linux.git` |
| 兜底 KERNEL_VERSION / BASE_SHA | `7.4-rc3` / `19d1b4de6d37bccecc3ad9144d279f1baa405eb1` |
| uImage 加载/入口地址 | `0x12000000`（p4 bundle） |
| BOARD_DTS / TARGET_DTB | `dts/gk6323v100c-mediabox-q7.dts` / `gk6323v100c-mediabox-q7.dtb` |
| kernel 分区 | `/dev/mmcblk0p4`（3M，长 16M） |
| **镜像体积** | p4 整分区固定 16 MiB，`KERNEL_PART_LIMIT_MB: "16"` |

### 3.4 产物

`kernel.img`、`Image`、`gk6323v100c-mediabox-q7.dtb`、`modules.tar.gz`、`config-<KREL>`、`System.map`、`sha256sums.txt`

- `kernel.img` = 16 MiB bundle（**引导码 + 设备树 + arm64 Image**），由 `scripts/make-bundle-kernel.py` + `scripts/bundle-skeleton.bin` 组装，`-A arm -O u-boot -T standalone -C gzip`，载入 `0x12000000`，正好写满 p4（16 MiB）
- 不再有 `boot.img` / `dtbo.img`；设备树已内嵌，单独发的那份 `.dtb` 仅供核对

---

## 4. 配置分层纪律（硬约束）

| 层 | 文件 | 只允许写 | 合并顺序 |
| --- | --- | --- | --- |
| 功能层 | `kernel.config` | 启用项 `=y` / `=m` | ① defconfig |
| 裁剪层 | `slim.config` | 关闭项 `# CONFIG_x is not set` | ② merge kernel.config |

- 两层**不得写同一个符号**，否则谁生效只看文件顺序 → 会触发「配置分层纪律自检」并**直接中止构建**。
- 合并顺序固定：`defconfig` → `scripts/config`（工作流内联） → `merge_config kernel.config` → `merge_config slim.config` → `make olddefconfig`。
- 长命令行（earlycon/console/root/blkdevparts）**一律写在叠加层文件里**，不在步骤里用 `scripts/config --set-str CMDLINE` 拼。

---

## 5. 问题档案（现象 → 根因 → 改动 → 验证）

### 5.1 扫曲库几分钟后整机自动重启 —— 根因：CIFS 的 use-after-free

- **现象**：LMS 建库扫描到一半，整机复位；崩溃寄存器 `x24=0xd0d0d0d0…`（SLUB poison），崩溃进程是 perl。
- **根因**：7.4-rc3 主线 `cifs.ko` 的 use-after-free。与 CRG 时钟、看门狗无关。
- **改动**：**彻底放弃 CIFS/Samba，整条改走 NFS v3**。关 `CIFS_MD4`/`CIFS_UPCALL` 只是收窄命中路径，治不了根，故连 `CIFS` 本体、`SMB_SERVER` 一起关。
- **验证**：5160 首歌全量扫库 6 分 58 秒完成，全程无重启。
- **状态**：✅ 解决。

### 5.2 挂载协议改 NFS v3（CIFS → NFS）

- **改动（三处）**：
  - `kernel.config`：加 `NFS_FS=m`、`NFS_V3=y`、`NFS_V3_ACL=y`；删 CIFS 一族。
  - `slim.config`：删「NFS_FS 关闭」项；保留 CIFS 一族关闭（`CIFS`/`CIFS_MD4`/`CIFS_UPCALL`/`CIFS_DFS_UPCALL`/`SMB_SERVER`/`NFSD`）。
  - `create_trixie_rootfs.yaml`：debootstrap 加 `nfs-common`、`rpcbind`，删 `samba`/`smbclient`/`wsdd2`；写 NFS fstab；chroot 内 `systemctl enable remote-fs.target`。
- **实测踩坑**：`mount.nfs` 报 `No such device` → 根因是内核 `# CONFIG_NFS_FS is not set`；随后 `access denied` → 跨网段 NAT，exports 加 `192.168.31.0/24` 与 `insecure` 后成功。
- **NAS exports 关键行**：`/mnt/music/music 192.168.1.0/24(ro,sync,no_subtree_check,all_squash,anonuid=1000,anongid=1000)`
- **状态**：✅ 解决。

### 5.3 所有 systemd 服务起不来（`status=219/CGROUP`）

- **现象**：LMS `status=219/CGROUP` / `No medium found`。
- **排查链（两次误判）**：先误判"控制器被裁"→ 再误判 `CONFIG_CGROUP_V2` → 最终确认根因在 **rootfs 侧**：
  - `fstab` 里 `/sys` 的类型被误写成 **`psysfs`**（应为 `sysfs`），`/sys` 根本没挂上 → `/sys/fs/cgroup` 当然没有。
  - 内核本身没问题：`cat /proc/filesystems` 有 `cgroup`/`cgroup2`，`mount -t cgroup2 none /tmp/cg` 返回 0。
- **改动**：修 fstab 拼写 `psysfs` → `sysfs`；`chroot` 内 `enable remote-fs.target`；`resize-once.service` 加 `After=local-fs.target network-online.target remote-fs.target`。
- **验证**：`findmnt /sys/fs/cgroup` → `cgroup2 cgroup2`，`stat -fc %T` → `cgroup2fs`；`systemctl --failed` 仅剩包删残留的 `ksmbd.service`（新 rootfs 已不带）。
- **状态**：✅ 解决。

### 5.4 工作流里的假符号 `CONFIG_CGROUPS_V2`

- **根因**：7.4-rc3 内核**没有** `CONFIG_CGROUPS_V2` 这个符号。工作流「必须项」写了它 → `olddefconfig` 丢弃 → 必须项校验必然失败 → **构建必挂**。
- **证据**：同工作区可正常工作的 `hi3798mv100-kernel/kernel.config`，以及 7.4 树自带的 `Documentation/admin-guide/cgroup-v2.rst`。
- **改动**：「必须项」由 `CGROUPS_V2` 改为 `CGROUPS MEMCG CPUSETS`。
- **概念澄清**：cgroup2 只需 `CGROUPS=y` 常开，无需额外开关；v1 兼容拆成每控制器可选的 `MEMCG_V1`/`CPUSETS_V1`（默认关），那是 v1 开关、不是 v2 开关。
- **状态**：✅ 解决。

### 5.5 整机随机自动重启 —— 根因：设备树写死 2GiB vs 物理 1GiB ★核心

- **现象**：`memtester 1536`、`dd` 写 2GiB 文件、扫曲库——全都是"一秒即挂"；而 `memtester 384`（不越线）一直通过。
- **判定过程（纠正过两次）**：先误判为 SP805 看门狗 deferred probe → 再误判为 companion MPU 经 `/system/reset3716` 驱动 GPIO110 硬复位（此依据来自 `990-09-…bench-notes.patch`，原厂把 WDTCONTROL 留 0）→ **最终确认是真因**：设备树 `memory@0` 写死 **2 GiB**，而板上物理只有 **1 GiB**（这个 2 GiB 是照抄原作者的**朝歌 Z71A 开发板**，那台是 2 GiB + 32 GB；本机 MediaBox Q7 只有 1 GiB）；内核按 2GiB 建线性映射，用量一越过 1GiB 就访问不存在的物理地址 → 整机瞬间复位。
- **为什么 `mem=1G` 不管用**：arm64 上**设备树 memory 节点的范围优先于命令行 `mem=`**。只要节点还写着 2GiB，`mem=1G` 被忽略（实测 `free -h` 仍是 1.9Gi）。
- **改动（dts）**：
  - `memory@0` 的 `reg` 由 `0x80000000` 改为 `0x40000000`（2GiB → 1GiB）。
  - 删除 `vdp@7f000000` 保留区（0x7f000000=2032MB，落在 1GiB 之外，本机无此内存）。
  - `bl31@8020000`、`optee@d200000` 两块保留区都在 1GiB 内，照旧保留。
- **验证**：刷入后 `free -m` total = 986 MB；5160 首扫库 6 分 58 秒无重启。
- **状态**：✅ 解决。

### 5.6 eMMC 写速偏慢（10.6 → 25.7 MB/s）

- **现象**：`dd ... bs=1M count=512 conv=fsync` 只有 **10.6 MB/s**。
- **根因**：内核自己说了 —— `mmc_host mmc0: Bus speed = 50000000Hz (req 25000000Hz, actual 25000000HZ div = 1)`：控制器上限 50MHz，内核却**只请求了 25MHz**。25MHz×8bit 单沿 = 12.5MB/s 总线，与实测相符。
- **为什么只请求 25MHz**：dts 里 `mmc-ddr-1_8v` 对本机是**错的** —— U-Boot 自报这颗 eMMC 的 I/O 电压是 **3.3V**（`Mode: DDR50 / Voltage: 3.3V / Speed: 52000000Hz`），1.8V DDR 切不过去；同时又没声明高速模式 → 只剩默认 25MHz 一档。
- **改动（dts）**：删 `mmc-ddr-1_8v`，加 `cap-mmc-highspeed` → 卡时钟提到 **52MHz**。
- **验证**：
  - `cat /sys/kernel/debug/mmc0/ios` → `clock: 52000000 Hz`、`timing spec: 1 (mmc high-speed)`、`bus width 8 bits`、`signal voltage 3.30 V` 四项全中。
  - 写入速度 **25.7 MB/s**（约 2.4 倍），约 49% 总线效率（eMMC 写放大的正常损耗）。
- **上一档 DDR50**：见 §9「下一步」，需配套 CRU 时钟驱动，本轮**未做**。
- **状态**：✅ 已达当前驱动线上限。

### 5.7 USB 声卡枚举 `error -62`（ETIME）

- **现象**：`usb 2-2: device descriptor read/64, error -62`；更早（还没加 CRG 驱动时）是 `ehci … -110` + `ohci … -75` —— 这正是"主机控制器没接 PHY"的典型报法。
- **根因**：**设备树里根本没有 PHY 节点**。OHCI/EHCI 无 `phys` 可引用，控制器能注册，但端口背后的 UTMI PHY 无人认领，一插设备就超时。
- **改动（dts，两条）**：
  - 新增 `usb2_phy1: usb-phy@f9865000`（`reg = <0xf9865000 0x800>`，`clocks = <&clk_24m>`，`resets = <&cru 0xbc 4>`），两个端口子节点各带自己的复位（port0 `0xbc 8`、port1 `0xbc 9`，**不给 reg 窗口**——该 PHY 变体起端口不需内核再编程）。
  - 给 **ohci 与 ehci 都补上** `phys = <&usb2_phy1_port0>, <&usb2_phy1_port1>`。
  - 写法逐条对齐主线 mv200（补丁库 915-02）。CRG 侧不用动：日志已显示 `usb_ohci48m`/`usb_utmi`/`usb_phy_ref` 门控全开、`usb_bus_rst`/`usb_phy_rst`/`usb_phy0_trst` 全释放。
- **验证**：`dmesg | grep -i inno` → `hisi-inno-phy f9865000.usb-phy: Support 2 ports in maximum`；`lsusb` 列出 `4c4a:4155 Jieli Technology USB Composite Device`；`error -62` 消失；`aplay -l` 出现 card 1 `USB Audio`。
- **状态**：✅ 解决。

### 5.8 看门狗 `deferred probe pending`

- **现象**：`amba f8a2c000.watchdog: deferred probe pending: (reason unknown)`；`/dev/watchdog` 不存在。
- **根因**：**缺一行 `arm,primecell-periphid`**。这颗 SoC **没有实现 ARM primecell 的 ID 寄存器**（主线 `hi3798mv200.dtsi` 对该节点的原话就是 "arm primecell periphid registers are not implemented for this SoC"），AMBA 总线读不到 ID 就认不了设备，`sp805-wdt` 驱动 probe 永久返回 `-EPROBE_DEFER`。
- **改动（dts）**：看门狗节点补上 `arm,primecell-periphid = <0x00141805>`（与原厂 dtbo、主线 mv200 dtsi 一致）。其它属性（时钟 `clk_24m`、`timeout-sec = <60>`）本来就已对齐原厂。
- **验证**：`dmesg | grep -i "deferred probe"` 为空；`ls /dev/watchdog` 出现。
- **状态**：✅ 解决。

### 5.9 板载 ES8316 `ASoC error (-6)` —— 根因在 i2c2，放弃

- **现象**：`es8316 0-0010: ASoC error (-6): at snd_soc_component_update_bits() …`（ENXIO，连续多个寄存器）。
- **根因**：**i2c2 这条总线整体不通**，不是 codec 问题：
  - 同一台机器**第一次启动**就报 `rtc-pcf8563 0-0051: write error` —— 这条线从来没通过。
  - `i2cdetect -y -r 2`：`0x10` 显示 **UU**（client 被驱动占住，但 `i2cget -f` 一读就 `Read failed`），`0x51` 连 UU 都没有。
  - i2c0/i2c1 整片空（已放出这两条供定位，见 dts，但两器件都不在它们上面）。
  - 旁证：`supply avdd / cpvdd / dvdd / pvdd not found, using dummy regulator`（四路供电在 dts 里全是空的）。
- **结论**：两个不同厂家的器件同时不应答，只剩板级解释 —— **I2C2 引脚没被复用成 I2C（或上拉缺失），或这版 1GB 板没贴这两颗料**。设备树这层无解。
- **处置**：放弃板载 codec；声音改走 USB 声卡（`/etc/asound.conf` 把 default 指向 card 1）。
- **状态**：⚠️ 放弃（硬件侧问题）。

### 5.10 boot.img 体积与门限

> 本节记录的是 18 分区时代（`boot` 分区 p15、U-Boot 直读 uImage）的问题；2026-12 改大分区后这套门限已作废，现行口径见 §9.3。

- **现象**：Image 超限时 U-Boot 打印 `Image too large: increase CONFIG_SYS_BOOTM_LEN` 并红灯循环重启。
- **边界（实测）**：
  - 下界：作者原厂 `boot.img` 14,028,808 字节（`ih_size` 14,028,744）能正常启动 → **上限 ≥ 13.38 MiB**。
  - 上界：本仓库上一版约 15MB 的镜像被同一台机器拒绝 → **上限 < 15MB**。
  - 故真实上限落在 **(13.38 MiB, 15MB)** 之间，最可能是 **14 MiB（0xE00000）**；U-Boot 的 `bootcmd` 一次只读 30720 块 = 15MiB，读窗口也在这条线上。
- **体积压缩路径**：先关 `KALLSYMS`/`STACKTRACE`（省 ~1.8MB，14,847,115 → 13,995,147 字节）→ 再关 `BPF_SYSCALL`/`CGROUP_BPF`/`PSI` → `FAT`（`MSDOS_FS`/`VFAT_FS`/`NLS`）改模块。
- **当前门限变量**：`BOOT_IMAGE_MAX_MB: "14"`（注意：同一文件的注释仍写"取 13MiB 作为目标"，属遗留文案，以变量为准）。
- **状态**：⚠️ 未彻底收口（见 §9）。

---

## 6. 当前设备状态基线（可复现）

刷入 2026-12 版 `kernel.img`（写 p4）后，设备应达到以下状态：

| 检查项 | 期望值 |
| --- | --- |
| `free -m` total | 986（1 GiB） |
| `/sys/kernel/debug/mmc0/ios` | `clock: 52000000 Hz`、`timing spec: 1 (mmc high-speed)`、8 bits、3.30 V |
| eMMC 写速（`dd … count=512 conv=fsync`） | ≈ 25.7 MB/s |
| `findmnt /sys/fs/cgroup` | `cgroup2 cgroup2`；`stat -fc %T` = `cgroup2fs` |
| `lsusb` | 含 `4c4a:4155 Jieli … USB Composite Device` |
| `dmesg \| grep -i inno` | `Support 2 ports in maximum` |
| `dmesg \| grep -i "deferred probe"` | **空** |
| `/dev/watchdog` | 存在 |
| `ls /dev/i2c-*` | 三个（0/1/2） |
| `aplay -l` | card 0 哑的 ES8316；card 1 `USB Audio`（default 指向 card 1） |
| `mount \| grep NAS` | `192.168.31.60:/mnt/music/music on /mnt/NAS … nfs …` |
| `systemctl status squeezeboxserver` | `active (running)` |

---

## 7. 刷机与救砖

1. **只换内核**：把 Release 里的 `kernel.img` 与 `modules.tar.gz` 传到机器，按 `docs/build-and-flash.md` 情形 A 操作 —— **先模块后内核**，写 p4。
2. **不改 `bootcmd`、不 `saveenv`**：刷完直接 `reset` 即自动进系统。
3. **`backup/` 是 5 分区口径的救砖通道**：`backup/HiTool-Debian13.8-Linux-6.18.67-mediabox-q7.zip` 是完整整机包 —— 五项镜像 + `full` / `first-flash-with-hwconfig` / `kernel-only` / `rootfs-only` 四份分区表 XML，包内 `kernel.img`（1 GiB 适配）与 `fastboot.img`（Q7 原厂）已按本机换过；出问题按 `docs/build-and-flash.md` 走 HiTool 整机刷回（不再有 18 分区的 `boot.img`(p15)、`dtbo.img`(p10)）。
4. **U 盘救援**：见同目录 `GK6323V100C_U盘救援系统引导与刷机.md`。
5. **一次只改一个变量**：内存 fix 与看门狗 fix 分两次做，便于定位。

---

## 8. 验证命令速查

```bash
# 内存
free -m
# eMMC 速率
cat /sys/kernel/debug/mmc0/ios
dd if=/dev/zero of=/root/t bs=1M count=512 conv=fsync   # 写速
# cgroup2
findmnt /sys/fs/cgroup ; stat -fc %T /sys/fs/cgroup
# USB
lsusb ; dmesg | grep -i -E "inno|error -6"
# 看门狗
ls -l /dev/watchdog ; dmesg | grep -i "deferred probe"
# I2C 探测（-f 绕过被驱动占用的地址）
for b in 0 1 2; do i2cdetect -y -r $b; done
i2cget -y -f 2 0x10 0x00 ; i2cget -y -f 2 0x51 0x02
ls /sys/bus/i2c/devices/
# 声音
aplay -l ; speaker-test -D default -c2 -t wav
# NFS
mount | grep NAS ; showmount -e 192.168.31.60
# 应用
systemctl status squeezeboxserver
```

---

## 9. 遗留问题与下一步

### 9.1 eMMC DDR50（未做，需先写 CRU 时钟 provider）

- 现状：HS 8bit 52MHz 已是 `snps,dw-mshc` 通用驱动上限，25.7 MB/s 够用（eMMC 只放系统，曲库在 NFS）。
- 要触发 DDR50（=U-Boot 已跑到的档，总线约 104MB/s）必须三件事同时做，缺一不可：
  1. `kernel.config` 加 `CONFIG_MMC_DW_HI3798MV200=y`（符号存在，当前 not set）。
  2. dts 给 emmc 四路时钟 `ciu/biu/ciu-sample/ciu-drive` + `clk-phase-mmc-ddr52` + `hisilicon,sap-dll-reg`。
  3. 这四路时钟必须由 CRG 以**时钟 provider** 形式导出——现 CRG 按设计只做门控与复位。
- 风险：动的是根文件系统所在那颗盘，probe 失败即 panic；主线 CRG 驱动自述"仍不完整"。
- 仓库里已躺着一份草稿（`GK6323V100C-kernel/dts/` 那份用 `hisilicon,hi3798mv200-crg` 的 dts，eMMC 写 mv200 驱动、DLL 偏移 `0x39c`），但 memory 仍是 2GiB（会重启），说明从未跑起来。
- **触发条件**：拿到能在 gk6323 上跑起来的主线 CRG 时钟 provider，或官方 CRU 时钟表。

### 9.2 板载 ES8316（放弃）

- 需要 I2C2 的**引脚复用/IOCON 配置**，或确认这版 1GB 板究竟有没有贴 ES8316 与 PCF8563。
- 板载 codec 不是必需品：USB 声卡这条线已通，音乐服务不受影响。

### 9.3 内核镜像体积门限（已由大分区方案收口）

- 大分区下 p4 整分区固定 16 MiB，`kernel.img` 走 `-C gzip` 自解压，**不再受 U-Boot `CONFIG_SYS_BOOTM_LEN` 直读门限约束**，旧的 `BOOT_IMAGE_MAX_MB` 口径作废。
- 16 MiB 是分区表的硬上限，由 `make-bundle-kernel.py` 的长度/容量自检保证；仍需真机刷一次 p4 确认。

### 9.4 ★ 待核对：必须项清单与裁剪层互相冲突

- `gk6323.yml` 第 837 行的「必须项」仍包含 **`KALLSYMS`**，而 `slim.config` 第 73 行把 `KALLSYMS` **关闭**（`# CONFIG_KALLSYMS is not set`）。
- 按当前两份配置合并后的 `.config` 不含 `CONFIG_KALLSYMS=y` → 下次构建会在必须项校验处 **`exit 1`**。
- 处理：二选一 —— 从必须项清单删掉 `KALLSYMS`（推荐，与体积优先一致），或不再关它（但会重新超体积）。

### 9.5 其它

- 看门狗想让狗真正值班：装一个 `watchdog` 服务即可，不装不影响系统。
- 网络模式（副路由改 AP）等方便再动，属"先跑通最重要"的下游优化。

---

## 10. 纪律与踩坑清单

### 10.1 配置与构建纪律

1. `kernel.config` 只写启用、`slim.config` 只写关闭，两层**零重叠**，否则「配置分层纪律自检」直接中止构建。
2. 符号名一律以内核 Kconfig 为准，不写树里不存在的国科私有符号（`CLK_GK6323V100C`、`RESET_GK6323`、`ARCH_GK6323`、`CGROUPS_V2` 等），写了会被 `olddefconfig` 丢弃并触发误报。
3. 补丁库 `new_patches` 只覆盖 mv100/cv200/mv200/mv200h，**不含 gk6323**；gk6323 寄存器基址 = mv200 + `0xf0000000`。
4. **`Image` 只装 `=y` 的代码**，`=m` 模块对体积零贡献 —— 别拿 `*.ko` 当裁剪依据。
5. 基于"最后一次成功编译通过"的原版工作流做**最小增量修改**，禁止重写。

### 10.2 脚本坑（改工作流时勿犯）

1. `set -euo pipefail` 下的管道赋值 `VAR="$(… | grep …)"`、`VAR="$(… | head -1)"` 在零匹配/SIGPIPE 时返回非零会当场杀步骤 → 赋值末尾补 `|| true`。
2. `yes "" | make olddefconfig` 不可用（olddefconfig 非交互、不读 stdin，`yes` 收 SIGPIPE）→ 直接 `make olddefconfig`。
3. 无值标志（`clk_ignore_unused`、`rootwait`）不能用 `k=` 去匹配。
4. dtb 头字段一律**大端**：`od` 默认按主机字节序会读错，须 `--endian=big`。
5. 16 KiB 窗口：dtb 超窗口会被截断、开机红灯循环；`dtc` 不要加 `-@`。

### 10.3 已作废的旧结论（勿再引用）

| 旧结论 | 现状 |
| --- | --- |
| "真机 2 GiB"（`GK6323V100C基线/库结构与约定.md` 第七节第 6 点） | **作废**：那是朝歌 Z71A 开发板（2 GiB）的规格；本机 MediaBox Q7 实为 1 GiB，见 §5.5 |
| 自动重启 = SP805 看门狗 / companion MPU GPIO110 复位 | 作废：真因是 memory 节点 2GiB/1GiB 错配 |
| cgroup 问题 = 内核控制器被裁 / `CONFIG_CGROUP_V2` | 作废：内核侧正常，根因是 rootfs fstab 的 `psysfs` 拼写错误 |
| 崩溃重启 = CIFS 认证路径命中 | 收窄命中路径无效，已整条改 NFS v3 |
| 工作流把“真机 2 GiB”写进内存校验（`MEMSZ -ne 2147483648`） | **作废**：本机物理 1 GiB，期望值已改 `1073741824`，见 §5.5 |

---

## 11. 开发收尾简报（2026-12-12）

> 本节汇总收尾阶段（2026-12-10 ~ 12-12）新完成的工作；§5 的五项硬故障与 §6 的验收基线不在此重复。以下结论均来自真机串口日志或构建期实测。

### 11.1 收尾阶段解决的问题

| # | 事项 | 根因 / 起因 | 处置 | 验证 |
| --- | --- | --- | --- | --- |
| 1 | 大分区（18 → 5 分区） | 原 rootfs 只有 1 GiB，装不下 LMS 与应用 | rootfs `Length` 由 `1024M` 改为 `-`；p4 固定 16 MiB `kernel.img`（内嵌 dtb） | rootfs ≈ 7.28 GiB，`root=/dev/mmcblk0p5` 正常挂载 |
| 2 | 设备树 dtc 报错 | 7.4 工作流直接 `dtc` 编 dts（不过 cpp），`#include` 被当成属性名 | 删除 `#include`、`GPIO_ACTIVE_LOW` 改字面量 `1`；`check-dts.py` 拒一切 `#` 指令 | dtc 编译通过（6867 字节） |
| 3 | 开机 wlan0 不自动起 | `systemd-networkd` 未随开机启动，netplan 只翻配置不落地 | 套件新增 `netup.sh` 与 `uwe5621-netup.service`，`install.sh` 设 networkd 自启 | 三种场景实测通过 |
| 4 | 树外驱动在 7.4 编不过 | 7.1~7.4 分批删除 / 改签名了 `of_gpio.h`、`strncpy`、`kmod.h`→`umh.h`、`cfg80211_ops` 等 | 补丁脚本改为按内核版本自适应，共 **18 组**规则 | 干净上游源 18 组全部命中，退出码 0 |
| 5 | 适配补丁“未生效”却不报错 | 打补丁失败被两层容错吞掉，错误推迟到编译期 | `fetch-uwe5622.sh` 失败即退 1；新增 `verify-uwe5621-adaptation.sh`；CI 加硬校验步 | 未适配源码被判退 1 并列出残留点 |
| 6 | mmc1 `Version ID 0000`、无线起不来 ★ | CRG 时钟驱动漏开 SDIO2 功能钟（`0x28c`）；SDIO2 复位位无人释放 | CRG 驱动开钟（写 `0x32103`）+ 自行释放复位位 bit4 | 串口 `crg+0x28c=0x32103`、`Version ID is 290a`、出现 wlan0 / hci0 |
| 7 | 同一 CRG 驱动两处来源互覆盖 | 补丁库 `900-01` 与工作流内嵌 heredoc 写同一个 `.c`，后写覆盖前者 | 改由补丁库 `511-01` 单一承载（`.c` + Kconfig + Makefile）；删工作流内嵌 319 行 | 补丁链逐步应用通过 |
| 8 | 开机刷 5 条无线噪声 | 驱动把编译期常量 / 正常路径误用 err 级打印 | 只调打印级别，不改逻辑与返回值 | 幂等，残留 0 |
| 9 | 纯 Wi-Fi 下 NFS 挂不上 | `_netdev` 只等 network-online，而 wlan0 关联在启动后期才完成 | fstab 加 `x-systemd.requires=` / `after=uwe5621-netup.service`；netup 关联后兜底 `mount -a -t nfs,nfs4` | — |

第 6 项是收尾阶段的核心：前两版（只开钟 / 只开钟不碰复位）均失败，第三版由驱动自身释放复位位后打通。

### 11.2 无线打通后的最终形态（真机串口）

- 启动 0.73s：`sdio2_clk crg+0x28c=0x32103`。
- 5.27s：`dw_mmc f9c40000.mmc: Version ID is 290a` → `new SDIO card at address 8800` → `sdiohal:probe ok` → `scan end!`。
- wlan0（MAC `9c:62:ab:dd:7d:5b`）、蓝牙 hci0（`10:76:36:12:41:05`，MGMT ver 1.23）均起；rootfs 落 `mmcblk0p5`。

### 11.3 收尾阶段的提交物与刷写口径

- 补丁库 `rmoyulong/histb-mainline_patches`：新增 `511-01-clk-hisilicon-add-GK6323V100C-CRG-clock-and-reset-dr.patch`，替换旧的 `900-01-clk-add-gk6323v100c-crg-driver.patch`。
- 工程仓库：`scripts/patch-uwe5621-mainline.py`（18 组）、`scripts/fetch-uwe5622.sh`、`scripts/verify-uwe5621-adaptation.sh`、`board/uwe5621/`、两个工作流（各减 1 步）、`create_trixie_rootfs.yaml`（fstab 加 netup 依赖）。
- 刷写：驱动改动全在模块里，日常只换 `modules.tar.gz`；仅内核侧改动（CRG / 设备树 / cmdline）才需重刷 `kernel.img`（p4）。

### 11.4 收尾后仍未闭环

- `cfg80211: regulatory.db malformed`：两份文件都在，alternatives 默认指向 Debian 签名版；`update-alternatives --set regulatory.db /lib/firmware/regulatory.db-upstream` 切到上游版即可，功能本不受影响。
- 板载 ES8316 / eMMC DDR50 / i2c2：见 §9.1、§9.2。
- `KALLSYMS` 与必须项清单冲突：见 §9.4。

---

## 附录 A：变更时间线（摘要）

| 时间 | 事件 |
| --- | --- |
| 2026-11-16 ~ 11-19 | 前期平台摸索（mv300/mv100 参考、补丁库、dtb 窗口、体积实验） |
| 2026-11-20 | 假符号 `CLK_GK6323V100C` 导致构建中止 → 修正必须项 |
| 2026-11-21 ~ 11-22 | CRG 门控/复位驱动成型；dts 加入 `goke,gk6323v100c-crg` |
| 2026-11-23 | 网络/PHY 路（femac MDIO 地址、PHY 复位） |
| 2026-11-24 | 放弃 CIFS 改 NFS v3；修 fstab `psysfs`；体积压缩（清 KALLSYMS/BPF/PSI） |
| 2026-11-25 | 修 `CONFIG_CGROUPS_V2` 假符号；rootfs 切 Trixie |
| 2026-11-29 | 内存 2GiB→1GiB dts 定案并实测通过（扫库 6m58s 无重启） |
| 2026-11-30 | eMMC 提速（加 `cap-mmc-highspeed`）、USB PHY 节点、看门狗 periphid 三项定案并实测通过 |
| 2026-11-30 | 设备身份校正：本机为数码视讯 MediaBox Q7（1 GiB）；朝歌 Z71A 系原作者的 2 GiB 开发板 |
| 2026-11-30 | 设备树拆两份：`mediabox-q7.dts`（1 GiB，构建用）/ `chaoge-z71a.dts`（2 GiB，参照）；工作流 `BOARD_DTS`/`TARGET_DTB` 随之内聚，内存校验由 2 GiB 改为 1 GiB |
| 2026-12-10 | 大分区落地：原厂 18 → 5 分区，rootfs 占满 ≈ 7.26 GiB、`root=/dev/mmcblk0p5`；p4 `kernel.img`（16 MiB legacy uImage，内嵌 dtb）；设备树改自包含（修 dtc 报错）；开机无线自动生效（`netup`） |
| 2026-12-11 | 树外 UWE5621DS 驱动 7.4 适配 18 组成型 + 适配生效硬校验（`fetch` 失败即退、新增 `verify` 脚本、CI 加校验步）；SDIO2 时钟与复位由 CRG 驱动补齐（第三格）实测成功，wlan0 / hci0 起；CRG 驱动改由补丁库 `511-01` 单一来源 |
| 2026-12-12 | 无线日志降噪（5 条降到调试级）；纯 Wi-Fi 下 NFS 开机自动挂载修复（fstab 加 netup 依赖 + 关联后兜底 `mount -a`） |

## 附录 B：设备树副本指纹（区分基线）

| 文件 | 行数 | md5(前 12) | 说明 |
| --- | --- | --- | --- |
| `dts/gk6323v100c-mediabox-q7.dts` | **499** | `922b6afbe5a3` | **★ 本机构建/刷机用**（1 GiB + eMMC 高速档 + USB2 PHY + 看门狗 periphid + i2c0/1） |
| `dts/gk6323v100c-chaoge-z71a.dts` | 500 | `f3dfa74544c6` | 2 GiB 开发板参照版，仅留档；与上一行只差 `memory@0` 与 vdp 保留区 |
| `gk6323v100c-chaoge-z71a-1G.dts` | 383 | `f40e9bcd386a` | 历史：仅内存修正 |
| `gk6323v100c-chaoge-z71a.dts.{bak,macbak}` | 376 | `b2a38f02f9f4` / `81e465bf08e6` | 历史备份（2 GiB + vdp，未含本轮 eMMC/USB/看门狗/i2c 修复） |
| `gk6323v100c-cru-fixed.dts` | 433 | `25a376e8e929` | CRU fixed-clock 线（历史） |
| `repo_cur/… && GK6323V100C-kernel/dts/…` | 294 | `851e3ebfcd6d` | 仓库旧线（CRG 版），内存仍 2 GiB |

> 构建与刷机**只认 `922b6afbe5a3`（499 行，`gk6323v100c-mediabox-q7.dts`）这一份**；其余为参照/历史分叉，勿混用。
>
> 两份现役 dts 的差别只有 `memory@0`（`0x40000000` / `0x80000000`）与 vdp 保留区；文件名里的 `chaoge-z71a` 沿用内核原作者的开发板命名。
