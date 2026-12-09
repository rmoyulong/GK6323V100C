# 构建与刷写（大分区 / 5 分区方案）

本文是 `README.md` 第四节到第七节的展开版，含逐步命令与流水线各步的把关点。
2026-12 起本仓库产出的是「大分区（作者/官方 5 分区）」布局的 p4 `kernel.img`，
与 6.18 库统一。

---

## 一、构建（GitHub Actions）

### 前置

- 仓库推到自己的 GitHub，Settings → Actions → General →
  Workflow permissions 选 **Read and write permissions**（发布 Release 需要）。
- 触发途径：Actions 页手动 Run workflow；或改动以下任一文件自动触发：
  - `.github/workflows/gk6323.yml`
  - `kernel.config`
  - `apply_histb_patches.sh`
  - `dts/gk6323v100c-mediabox-q7.dts`、`dts/check-dts.py`

### 流水线各步与把关点

| 步骤 | 做什么 | 把关 |
| --- | --- | --- |
| 校验必要文件 | 确认 `apply_histb_patches.sh`、`kernel.config`、`dts/…dts` 都在 | 缺一个即中止 |
| 设备树静态校验 | `python3 dts/check-dts.py` | 漏分号、label 未定义、节点地址与 reg 不符 即中止 |
| 拉源码 | 按 `PATCHES_BASE_SHA` 提取工作树 | 版本号与补丁基线不一致即中止 |
| 应用补丁 | 严格应用（等价 `--fuzz=0`） | 冲突即回滚并中止 |
| 部署配置 | defconfig → 叠加 `kernel.config` → `scripts/config` 补项 → `olddefconfig` | 必须项缺一即中止 |
| 编译 | `make Image` + `make modules` | — |
| 编译自带设备树 | 用内核树自带 dtc 编译 `dts/…dts`；反编译回读 | 编译后的 dtb 缺 `cortex-a55`/`gic-v3`/`pl011`/`snps,dw-mshc`/`gk6323v100c` 即中止 |
| **组装 bundle kernel.img** | `scripts/make-bundle-kernel.py`：骨架 + DTB + Image → 16 MiB bundle uImage | 长度自检、容量自检、输出必须正好 16 MiB 即中止 |
| 整理产物 | 收 `kernel.img` / `modules.tar.gz` / `Image` / dtb / `config-*` / `System.map` / `sha256sums.txt` | — |
| 发布 | 建 Release 并附产物 | — |

### 必须项（少一项直接失败）

`ARCH_HISI`、`ARM_GIC_V3`、`ARM_ARCH_TIMER`、`SERIAL_AMBA_PL011_CONSOLE`、
`MMC_BLOCK`、`MMC_DW_PLTFM`、`EXT4_FS`、`PARTITION_ADVANCED`、
`CMDLINE_PARTITION`、`NET_VENDOR_HISILICON`、`PHYLIB`、`HISI_FEMAC`、
`USB_EHCI_HCD`、`PHY_HISI_INNO_USB2`、`MODULES`，以及本仓库存在的理由
`SND_USB_AUDIO`。

其中 `CMDLINE_PARTITION` 必须排在父菜单 `PARTITION_ADVANCED` 之后——
本机 `root=` 与全部 5 个分区都由内核命令行 `blkdevparts=` 下发
（`kernel.config` 里 `CONFIG_CMDLINE` + `CONFIG_CMDLINE_FORCE=y`），
少了它内核看不到 `mmcblk0p5`，直接起不来。

---

## 二、刷写（目标机）

### 情形 A：分区表已是大分区，只换内核

把 Release 里的 `kernel.img` 与 `modules.tar.gz` 传到机器 `/tmp`：

```bash
# 1. 备份原 p4
sudo dd if=/dev/mmcblk0p4 of=/root/kernel.bak bs=1M conv=fsync

# 2. 先装模块（内核与模块必须同版本）
cd / && sudo tar -xzf /tmp/modules.tar.gz && sync
sudo depmod -a "$(ls /lib/modules | sort -V | tail -1)"

# 3. 刷内核到 p4（设备树已内嵌，不再单独刷 dtbo）
sudo dd if=/tmp/kernel.img of=/dev/mmcblk0p4 bs=1M conv=fsync && sync

# 4. 重启
sudo reboot
```

### 情形 B：整机刷（首次从 18 分区切到大分区）

用 HiTool 按 `flash/分区表_大分区.xml` 刷五项：
`fastboot.img`（Q7 原厂）、`bootargs.img`（作者原版）、`hwconfig.img`
（`cm311-5s-idgen.exe` 生成）、`kernel.img`（本仓库产物）、`rootfs.img`。

首次进系统后执行一次：

```bash
resize2fs /dev/mmcblk0p5
df -h /
```

### 三个容易搞错的地方

- **顺序不能颠倒**：先模块后内核。反了会出现「内核已换、模块还是旧的」，
  USB 音频模块不在 `/lib/modules/7.4.x` 下。
- **设备树已内嵌进 p4，不要再刷 dtbo**：大分区下没有 dtbo 分区；
  dtb 由 `make-bundle-kernel.py` 打进 `kernel.img`，由引导码搬到 `0x00020000`。
- **分区节点不要写错**：`kernel = /dev/mmcblk0p4`（起始 3M、长 16M）、
  `rootfs = /dev/mmcblk0p5`（起始 19M、占满余下）。刷前可先
  `for p in /sys/block/mmcblk0/mmcblk0p*; do echo $(basename $p) start=$(cat $p/start) size=$(cat $p/size); done`
  对照一遍。

---

## 三、验证

TTL 串口 **115200**，看日志停在哪一步：

| 现象 | 说明 |
| --- | --- |
| 一个字都没有 | DTB 或 GIC 初始化卡住 —— 先确认 p4 写的是新 `kernel.img` |
| 出 `Booting Linux` + earlycon 后停住 | 时钟或 eMMC 未就绪 |
| 打印出 mmcblk0 分区表 | eMMC 通了，看根文件系统能否挂载 |
| 进到 shell | 第一阶段完成 |

起来后：

```bash
sudo bash scripts/verify-device.sh
```

重点看三项：设备树 model 是否为 `GK6323V100C / Z71A`、`lsmod | grep snd_usb_audio`
是否加载、`cat /proc/asound/cards` 是否多出 USB 卡。

---

## 四、回滚

```bash
sudo dd if=/root/kernel.bak of=/dev/mmcblk0p4 bs=1M conv=fsync && sync && sudo reboot
```

整机改回作者原始 5 分区表（把 rootfs 的 `Length="-"` 还原为 `1024M`）时，
按 `flash/分区表_大分区.xml` 重刷分区表即可；手上有救砖包时，走 HiTool
只勾对应分区刷回。
