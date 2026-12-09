# backup/ — 救砖通道（5 分区口径）

本目录只放**大分区（作者/官方 5 分区）**口径的救砖件，与 `flash/` 同口径。
2026-12 起不再保留原厂 18 分区那一套（`boot.img`(p15)、`dtbo.img`(p10)、
`bootargs.bin`、`uimage.img`、`分区表_Debian.xml`）。

## 一、目录内容

| 文件 | 说明 |
| --- | --- |
| `整机包_大分区.zip` | 作者/官方 **5 分区整机包**：`fastboot.img`、`bootargs.img`、`hwconfig.img`、`kernel.img`（16 MiB bundle）、`cm311-5s-idgen.exe`，以及两份分区表 XML |
| `README.md` | 本文件 |

包内两份分区表 XML 的区别：

- `first-flash-with-hwconfig.xml`：`fastboot` 一项不刷（保留原机 fastboot），其余四项全刷；
- `full.xml`：五项全刷。

本仓库现用的分区表是 `flash/分区表_大分区.xml`，与上面两份等价，唯一差别是
`rootfs` 的 `Length` 由 `1024M` 改为 `-`（占满余下 ≈ 7.26 GiB）。

## 二、本机使用前必须换内核

包内 `kernel.img` 是作者按 **CM311-5S-ZG（2 GiB）** 配的。本机是
**数码视讯 MediaBox Q7（1 GiB）**，直接刷会因设备树写死 2 GiB、访问到不存在的
物理地址而硬复位。刷前把这一项换成 1 GiB 的 kernel.img：

- 用本仓库工作流产出的 `kernel.img`（16 MiB bundle），或
- 用 `scripts/make-bundle-kernel.py` 以自编 `Image` + 板级 `.dtb` 重新组装。

## 三、整机刷写与回滚

按 `flash/分区表_大分区.xml` 走 HiTool（芯片档选 **mv200 / GK6323**），
五项：`fastboot` / `bootargs` / `hwconfig` / `kernel` / `rootfs`。
详细步骤见 `flash/README.md` 与 `docs/build-and-flash.md`。

只换内核时，只刷 p4 即可，不必动分区表。

## 四、版本库说明

`.gitignore` 里 `*.zip` 被忽略，本目录的整机包**不进 git 版本库**，
只在本地目录与整仓交付包里留档。
