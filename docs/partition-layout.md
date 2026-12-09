# 分区表（大分区 / 5 分区，真机实测）

2026-12 起本机从原厂 18 分区切换到「大分区（作者/官方 5 分区）」布局，
与 6.18 库统一。数据来源：理想布局 + 真机 U-Boot 打印的 `blkdevparts=` 与 sysfs 验证。
所有分区按 LBA=512B 计算。

| 编号 | 名称 | 起始 | 长度 | 用途 | 镜像 |
| --- | --- | --- | --- | --- | --- |
| 1 | fastboot | 0 | 1 MB | fastboot 模式 | `fastboot.img`（Q7 原厂） |
| 2 | bootargs | 1 MB | 1 MB | bootargs 环境变量（bootcmd 等） | `bootargs.img`（作者原版） |
| 3 | hwconfig | 2 MB | 1 MB | 硬件配置（MAC 等） | `hwconfig.img`（idgen 生成） |
| 4 | **kernel** | **3 MB** | **16 MB** | **bundle kernel.img（骨架+dtb+Image，gzip）** | `kernel.img`（本仓库产物） |
| 5 | rootfs | 19 MB | `-`（占满余下 ≈ 7.26 GiB） | Debian Trixie 根 | `rootfs.img` |

相对作者原始分区表，**唯一改动是 rootfs 的 Length 由 `1024M` 改为 `-`**，其余四项一致。

---

## 关键刷写地址（U-Boot）

```
mmc read 0 0x04000000 0x1800 0x8000   # 读 p4（kernel，16MB）
bootm 0x04000000                        # 执行其中的 bundle uImage
```

p4 是 `-A arm -O u-boot -T standalone -C gzip` 的 legacy uImage，载入/入口
`0x12000000`；引导码把 DTB 搬到 `0x00020000`、arm64 Image 搬到 `0x02000000`，再进 BL31。

---

## 验证分区（进系统后）

```bash
for p in /sys/block/mmcblk0/mmcblk0p*; do
    echo "$(basename $p) start=$(cat $p/start) size=$(cat $p/size)"
done
```

对照输出里的 `start` 与上表，确认没有偏移再刷写。

