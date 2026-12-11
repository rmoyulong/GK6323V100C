# 7.4 板载 UWE5621DS 无线起不来：SDIO2 时钟未开（CRG 0x28c）修复

## 现象（串口 PuTTY log 2026-12-11 17:15）
- 内核 7.4.0-rc5 正常启动，rootfs（mmcblk0p5，7.2G）、有线 eth0、NFS 均正常。
- 仅板载无线失败：
  - mmc1(0xf9c40000) `Version ID is 0000`（eMMC 的 mmc0 是 290a）
  - `dwmmc_0 set clk req 400000Hz ... -> 25000000Hz ... div=63`，随后
    `Card started:0`、两次 `Timeout when sending command CMD0/CMD8`
  - `wait scan card time out` → `chip power on fail` →
    `sprdwl_probe power on chipset failed`
  - 无 wlan0/hci0。

## 根因
- mmc1 是 SDIO Wi-Fi 槽（PERI_CRG163_SDIO2），时钟/复位控制寄存器在 CRG **0x28c**。
- 与 eMMC/USB/网卡不同，**U-Boot 不初始化这个控制器**，靠不上 clk_ignore_unused；
  必须由 Linux 侧 CRG 驱动显式开 CIU 功能钟并配分频。
- 900-01 的 CRG 驱动 `init_gates[]` 只开了 eMMC(0xa0)、USB、FEMAC、I2C、AIAO、FEPHY，
  **没有开 SDIO2(0x28c)**。结果控制器分频逻辑在跑（AHB 总线通），但功能钟没开，
  Version 寄存器读 0、所有命令超时。
- 设备树本身正确：pwrseq GPIO4_3 低有效、100ms、mmc-pwrseq 都在，与 6.18 一致，
  问题不在 DTS、不在 GPIO 极性。

## 修复（本补丁）
文件：GK6323V100C-7.4/patches/900-01-clk-add-gk6323v100c-crg-driver.patch
在 CRG probe 中新增 gk_crg_init_sdio2()，对 0x28c 按海思原厂 CRG 驱动的口径配置：
- 先置位 bit4 进入复位；
- 按掩码 0x77703 写入使能值 0x32103：
  bit17 SDIO 门控、bit1 CIU 钟、bit0 BIU/AHB 钟、bits[10:8]=1 选 50MHz
  （枚举阶段 dw_mshc 自己再分到 400kHz）；
- 再清 bit4 释放复位，各延时 2ms。
probe 时刻（约 0.75s）早于 dw_mshc mmc1（约 5.2s），时序满足。

## 验证（沙箱）
- 补丁在干净 git 树 git apply 成功，输出 282 行 C，花括号 50/50 平衡。
- 寄存器序列仿真：冷启动(初值0)→0x32103；脏值/部分置位两种初值下，
  字段正确写成 0x32103、bit4 最终为 0、掩码外无关位保持不变。
- 抽出的整文件 gcc -fsyntax-only -Wall 通过（无 error）。

## 使用
1. 用本补丁覆盖 GK6323V100C-7.4/patches/ 同名文件。
2. 重跑 7.4 工作流，刷 kernel.img（钟控驱动编在内核）。
3. 串口应看到 mmc1 `Version ID is 290a`、sdiohal 扫到卡、sprdwl probe 成功、
   出现 wlan0；蓝牙在 wlan0 关联后由 uwe5621-bt.service 拉起 hci0。
4. 若仍扫不到卡（Version 已正常但 CMD5/CMD3 失败），再按电源/时序方向排查；
   本次日志的决定性特征是 Version ID 0000，属时钟未开。
