# backup/ — 救砖通道（大分区 / 6.18 版整机包）

本目录只放**大分区（作者/官方 5 分区）**口径的救砖件，与 `flash/` 同口径。
2026-12 起不再保留原厂 18 分区那一套（`boot.img`(p15)、`dtbo.img`(p10)、
`bootargs.bin`、`uimage.img`、`分区表_Debian.xml`）。

## 一、目录内容

| 文件 | 说明 |
| --- | --- |
| `HiTool-Debian13.8-Linux-6.18.67-mediabox-q7.zip` | **完整整机包**，结构与作者 6.18 版 `HiTool-Debian13.8-Linux-6.18.67-CM311-5S-ZG` 一致：五项分区镜像 + 四份分区表 XML |
| `README.md` | 本文件 |

## 二、整机包内各项与来源

| 包内文件 | 来源 | 说明 |
| --- | --- | --- |
| `fastboot.img` | **Q7 原厂**（361 984 字节） | 含本机 DDR 初始化参数；**不是作者 CM311 那份** |
| `bootargs.img` | 作者原版（1 MiB） | 内含 U-Boot 环境与 bootcmd（5 分区、`root=/dev/mmcblk0p5`） |
| `hwconfig.img` | `cm311-5s-idgen.exe` 生成（1 MiB） | 本机 MAC：`mac=9C:62:AB:DD:7D:5C` |
| `kernel.img` | 作者 6.18.67 内核 + **1 GiB 适配**（16 MiB bundle） | `/memory` 1024 MiB、CMA 256 MiB；内核与引导码一字未动，只改设备树两处常量 |
| `rootfs.img` | 作者 Debian 13.8 根（1 GiB） | ext4；首次开机需 `resize2fs` |
| `cm311-5s-idgen.exe` | 作者 | 生成 `hwconfig.img` 用 |
| `full.xml` | 作者 | 全刷（`hwconfig` 一项 `Sel="0"`，不刷） |
| `first-flash-with-hwconfig.xml` | 作者 | 全刷，含 `hwconfig` |
| `kernel-only.xml` | 作者 | 只刷 `kernel`（+ `hwconfig`），换内核用 |
| `rootfs-only.xml` | 作者 | 只刷 `rootfs`（+ `hwconfig`），换根用 |

## 三、与作者原包的两处差别

1. **内核换成 1 GiB 适配版**：作者 `kernel.img` 按 **CM311-5S-ZG（2 GiB）** 配，本机
   （数码视讯 MediaBox Q7，**1 GiB**）直接刷会因设备树写死 2 GiB、访问到不存在的
   物理地址而硬复位。适配版只把设备树里 `/memory` 的 `0x70000000` 改成 `0x40000000`、
   CMA 的 `0x18000000` 改成 `0x10000000`。
2. **`fastboot.img` 用 Q7 原厂那份**：作者包里是 CM311 的 fastboot，本机不用。

## 四、整机刷写与回滚

按包内 XML 走 HiTool（芯片档选 **mv200 / GK6323**）：

- 首次 / 整机刷：`first-flash-with-hwconfig.xml`（含 `fastboot` 与 `hwconfig`）；
- 只换内核：`kernel-only.xml`；只换根：`rootfs-only.xml`。

本仓库现用的分区表是 `flash/分区表_大分区.xml`，与包内 XML 等价，唯一差别是
`rootfs` 的 `Length` 由 `1024M` 改为 `-`（占满余下 ≈ 7.26 GiB）。详细步骤见
`flash/README.md` 与 `docs/build-and-flash.md`。

首次进系统执行一次 `resize2fs /dev/mmcblk0p5`。

## 五、版本库说明

`.gitignore` 里 `*.zip` 被忽略，本目录的整机包**不进 git 版本库**，
只在本地目录与整仓交付包里留档。
