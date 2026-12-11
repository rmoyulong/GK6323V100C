# GK6323V100C 7.4 —— SDIO2 无线时钟（第二格：只开钟，不碰复位）

日期：2026-12-11
基线：12-11 22:29 串口已确认能正常进系统的 262 行 CRG 驱动（无 SDIO2）。

## 本次结论：A/B 第二格

- 第一格（262 行，无 SDIO2）：系统正常启动到登录提示符；但 mmc1（板载
  UWE5621DS 所在 SDIO 槽 0xf9c40000）`Version ID is 0000`，CMD0/CMD8 超时，
  无 wlan0/hci0。说明缺的是 SDIO2 控制器的功能钟。
- 第二格（本包，294 行）：在 262 行基线上**只新增一段 SDIO2 开钟**，其余
  逐字不动。

## 开钟为什么这样写（与卡机版的区别）

- 0x28c（PERI_CRG163_SDIO2）是“分频码 + 多路使能”复合寄存器，不是单 bit 门。
  严格照海思 hi3798mv310 BSP 的 PERI_CRG163_SDIO2 上电序列做读改写：
      v = readl(0x28c); v &= ~0x77703; v |= 0x32103; writel(v, 0x28c);
  0x32103 = 50MHz 分频码 + BIU/CIU/AHB 使能。
- SDIO0（本机正常工作的 eMMC / mmc0）在原厂表里是**完全相同**的
  mask=0x77703、value=0x32103，等于把已验证良性的写法用在同一个 block 上。
- **bit4（SDIO 控制器软复位）绝不主动碰**：它不在 0x77703 掩码内，且设备树
  mmc1 节点已写 `resets = <&cru 0x28c 4>`，dwmmc 在 5.2s probe 时会经复位
  框架 assert/deassert 释放它。上一版卡机，正是“提前到 arch_initcall_sync +
  主动拉 9 条复位脉冲（含 eMMC）”所致，本包没有这些动作。
- 装载时机保持 subsys_initcall（0.73s 打印 clk/rst），与能进系统的基线一致，
  早于 dwmmc 的 5.2s。

## 仿真验证（沙箱无 aarch64 工具链 / 无真板）

- 五种初值（0、全 1、bit4 置位、随机脏值、已是目标值）位级仿真：
  受控字段恒为 0x32103；bit4 严格保持初值（函数不触碰）；掩码外位原样保留。
- git apply --check 与实际应用均成功；三处 hunk（Kconfig/Makefile/新 .c）
  cleanly 落地；还原出的 crg-gk6323v100c.c 与源文件逐字节一致（294 行）。
- 相对 262 行基线只 +32 行，全部是 SDIO2 开钟；无任何主动复位、无 initcall 变更。

## 落地步骤

1. 用 histb-mainline_patches/511-01-….patch **替换**补丁库里同名文件
   （旧的 262 行版 11714 字节；本版约 13.6KB）。
2. 确认库里 900-01-clk-add-gk6323v100c-crg-driver.patch 已删除（会与 511-01
   争建同一个 .c）。
3. 重跑工作流，刷 kernel.img（钟控驱动编在内核，不需要换模块包）。

## 验收点（串口前 15 秒）

- 出现：`gk6323v100c-crg f8a22000: sdio2_clk crg+0x28c=0x...`，
  低 16 位受控字段应为 0x32103（bit4 可能为 0 或 1，取决于复位框架时序，均可）。
- 关键：`dw_mmc f9c40000.mmc: Version ID is 290a`（不再是 0000）。
- 随后 sdiohal 扫到卡、sprdwl probe 成功、出现 wlan0；关联后自动拉起 hci0。

## 若仍失败（一次只动一个变量）

- Version 仍 0000：把那行 sdio2_clk 实际值发我（确认写没写进去、有没有被别处覆盖）。
- Version 变 290a 但卡 CMD5/CMD3：转查模组电源/时序（wlan_pwrseq GPIO4_3），
  与时钟无关了。
- 又卡启动：说明这段在真机仍有副作用，回退第一格 262 行版即可进系统，再议。

## 文件说明

- histb-mainline_patches/511-01-….patch：要放进补丁库、工作流实际应用的文件。
- crg-gk6323v100c.c（294 行）：仅作 review/对照存档，**不要**放进补丁库目录，
  否则会和补丁争建同一文件。
