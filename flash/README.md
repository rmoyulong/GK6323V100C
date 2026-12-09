# flash/ — 大分区（5 分区）分区表与刷写

本机：数码科视讯 **MediaBox Q7**（国科微 GK6323V100C），1 GiB DDR / 8 GiB eMMC。
本目录把这台机器从「原厂 18 分区」切成「作者/官方 5 分区」，rootfs 占满余下空间
（eMMC 标称 8 GB，实测可用约 7.26 GiB）。

---

## 一、大分区（5 分区）布局

| 分区 | Start | Length | 镜像 | 来源 |
| --- | --- | --- | --- | --- |
| fastboot | 0 | 1M | fastboot.img | Q7 原厂那份 |
| bootargs | 1M | 1M | bootargs.img | 作者原版（内含 U-Boot 环境与 bootcmd） |
| hwconfig | 2M | 1M | hwconfig.img | `cm311-5s-idgen.exe` 生成，写 MAC |
| kernel | 3M | 16M | **kernel.img** | 本仓库工作流产出（见第三节） |
| rootfs | 19M | `-`（占满余下 ≈ 7.26 GiB） | rootfs.img | Debian Trixie 根 |

对应文件：`分区表_大分区.xml`。相对作者原始分区表，**唯一改动是 rootfs 的 Length
由 `1024M` 改为 `-`**，其余四项与作者一致。

---

## 二、rootfs 扩容（首次开机必做一次）

`Length="-"` 只把分区划大，`rootfs.img` 里的 ext4 仍是原尺寸。首次进系统后：

```bash
resize2fs /dev/mmcblk0p5      # 5 分区方案下 rootfs 是第 5 个
df -h /
```

---

## 三、p4 `kernel.img` 的真实内部布局

p4 整分区（16 MiB）是一枚自解压 legacy uImage：

```
偏移 0        一枚 legacy uImage
              -A arm -O u-boot -T standalone -C gzip
              load = entry = 0x12000000
  └ 解压后三段：
       偏移 0x00000   引导码（含字面量池，脚本就地改其中 5 个常量）
       偏移 0x06380   真设备树 DTB
       偏移 0x09340   arm64 Linux Image
```

由 `scripts/make-bundle-kernel.py` + `scripts/bundle-skeleton.bin` 组装，工作流
「组装 p4 bundle kernel.img」一步产出。设备树直接内嵌，**不再单独刷 dtbo**。

### 3.1 手工重打（已有 Image + dtb，不重编内核）

```bash
python3 scripts/make-bundle-kernel.py \
    --skeleton scripts/bundle-skeleton.bin \
    --image out/Image --dtb out/gk6323v100c-mediabox-q7.dtb \
    --out out/kernel.img --name "GK6323V100C Linux 7.4-rc5"
```

---

## 四、刷写顺序

1. 进 U-Boot，确认选了 **mv200（GK6323）** 芯片档；DDR 相关设置不要动。
2. `fastboot.img` 用 **Q7 原厂**那份；`hwconfig.img` 用 `cm311-5s-idgen.exe` 生成
   （MAC 已在设备树内建，hwconfig 里的 MAC 不再生效来源，留原值即可）。
3. 按 `分区表_大分区.xml` 整机刷写（fastboot/bootargs/hwconfig/kernel/rootfs 五项）。
4. 首次开机 `resize2fs /dev/mmcblk0p5`。

**只换内核**（分区表已是大分区、系统能启动）时，可只把新的 `kernel.img` 刷到 p4：

```bash
sudo dd if=kernel.img of=/dev/mmcblk0p4 bs=1M conv=fsync && sync && sudo reboot
```

p1/p2/p3 保持原样，U-Boot 侧 bootcmd 无需改动。

---

## 五、回退（同为大分区）

只换过内核（p4）时，回退只需把上一版 `kernel.img` 刷回 p4：

```bash
sudo dd if=kernel.bak of=/dev/mmcblk0p4 bs=1M conv=fsync && sync && sudo reboot
```

整机切换前请先把当前分区表与 rootfs 备份好；5 分区口径的救砖件见 `../backup/README.md`。
