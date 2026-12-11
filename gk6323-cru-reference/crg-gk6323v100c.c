// SPDX-License-Identifier: GPL-2.0-only
/*
 * 国科微 GK6323V100C —— CRG 门控 + 复位控制器
 *
 * platform_driver + subsys_initcall：在所有 device_initcall 外设
 * (femac/ehci/ohci/i2c/es8316/mmc) probe 之前执行，先开时钟门、释放复位。
 * 寄存器位号与海思 hi3798mv310 BSP 同源，已按真机偏移重新核对。
 */
#include <linux/bitops.h>
#include <linux/delay.h>
#include <linux/err.h>
#include <linux/gfp.h>
#include <linux/io.h>
#include <linux/init.h>
#include <linux/kernel.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/of_address.h>
#include <linux/platform_device.h>
#include <linux/reset-controller.h>
#include <linux/slab.h>
#include <linux/spinlock.h>
#include <linux/types.h>

struct gk_bit { u32 off; u32 bit; const char *name; };

/* 时钟门：probe 时置 1 打开 */
static const struct gk_bit gk_clocks[] = {
	{ 0x08,  0, "uart0_clk"    },    /* UART0 控制台 */
	{ 0x6c,  4, "i2c0_clk"     },    /* I2C0 总线（ES8316 在 0x10） */
	{ 0x6c,  8, "i2c1_clk"     },    /* I2C1 总线 */
	{ 0x6c, 12, "i2c2_clk"     },    /* I2C2 总线（RTC 在 0x51） */
	{ 0xa0,  0, "emmc_biu"     },    /* eMMC 总线时钟 */
	{ 0xa0,  1, "emmc_ciu"     },    /* eMMC 卡时钟 */
	{ 0xb8,  0, "usb_bus"      },    /* USB2 AHB 总线 */
	{ 0xb8,  1, "usb_ohci48m"  },    /* USB2 OHCI 48M */
	{ 0xb8,  2, "usb_ohci12m"  },    /* USB2 OHCI 12M */
	{ 0xb8,  3, "usb_utmi"     },    /* USB2 UTMI 时钟 */
	{ 0xb8,  4, "usb_hst_phy"  },    /* USB2 Host PHY 时钟 */
	{ 0xb8,  5, "usb_utmi0"    },    /* USB2 UTMI0 */
	{ 0xbc,  0, "usb_phy_ref"  },    /* USB2 PHY 参考时钟 */
	{ 0xcc,  0, "eth51_0"      },    /* PERI_CRG51 保留位 */
	{ 0xcc,  1, "eth51_1"      },    /* PERI_CRG51 保留位 */
	{ 0xcc,  2, "eth51_2"      },    /* PERI_CRG51 保留位 */
	{ 0xd0,  0, "femac_if"     },    /* ETH 总线/接口时钟：MDIO 寄存器访问靠它 */
	{ 0xd0,  1, "femac_mac"    },    /* ETH MAC 内核时钟（真机实测 0xf8a220d0 = 0x3） */
	{ 0x388, 0, "fephy_clk"    },    /* 内置 FEPHY 时钟（真机实测 0xf8a22388 = 0x1） */
	{ 0x118, 0, "aiao_mod"     },    /* AIAO 音频模块时钟 */
};

/*
 * 软复位位：probe 时显式 deassert（清 0），保证外设不是被按住的状态。
 * 写 1 = 进入复位；写 0 = 退出复位（海思惯例，与 reset-hisilicon.c assert/deassert 一致）。
 * eMMC 相关复位位不主动动：U-Boot 已在跑数据通路，再拉一次复位会把正在
 * 进行的 MMC 命令打断，历史上出现过 "Timeout resetting block" 就是这个。
 */
static const struct gk_bit gk_resets[] = {
	{ 0x6c,  5, "i2c0_rst"     },
	{ 0x6c,  9, "i2c1_rst"     },
	{ 0x6c, 13, "i2c2_rst"     },
	{ 0xb8, 12, "usb_bus_rst"  },
	{ 0xb8, 13, "usb_utmi_rst" },
	{ 0xb8, 16, "usb_hst_rst"  },
	{ 0xbc,  4, "usb_phy_rst"  },
	{ 0xbc,  8, "usb_phy0_trst"},
	{ 0xd0,  3, "femac_rst"    },    /* ETH MAC 软复位：清 0 = 释放 */
	{ 0x118, 4, "aiao_rst"     },
};

struct gk_crg_priv {
	void __iomem *base;
	spinlock_t    lock;
	struct reset_controller_dev rcdev;
};

static inline struct gk_crg_priv *to_gk_crg(struct reset_controller_dev *rc)
{
	return container_of(rc, struct gk_crg_priv, rcdev);
}

/*
 * reset 编码与海思 reset-hisilicon.c 完全一致：
 *   id = (offset << 16) | (bit << 0)  —— 由 of_xlate 从 dts 的两个 cell 编出来
 *   assert = 置位，deassert = 清位
 * dts 里写 resets = <&cru 0xd0 3> 即 femac_rst。
 */
#define HISI_RESET_OFF_SHIFT 16
#define HISI_RESET_BIT_SHIFT 0
static int gk_reset_of_xlate(struct reset_controller_dev *rcdev,
		       const struct of_phandle_args *rs)
{
	u32 off, bit;
	if (WARN_ON(rs->args_count != 2))
		return -EINVAL;
	off = rs->args[0] & 0xfff;
	bit = rs->args[1] & 0x1f;
	return (off << HISI_RESET_OFF_SHIFT) | (bit << HISI_RESET_BIT_SHIFT);
}

static int gk_reset_assert(struct reset_controller_dev *rc, unsigned long id)
{
	struct gk_crg_priv *priv = to_gk_crg(rc);
	u32 off = (id >> HISI_RESET_OFF_SHIFT) & 0xfff;
	u32 bit = (id >> HISI_RESET_BIT_SHIFT) & 0x1f;
	unsigned long flags;
	u32 val;
	spin_lock_irqsave(&priv->lock, flags);
	if (off == 0x388 && bit == 4) {
		/* mv200：PHY 复位期间 MAC 侧时钟必须关闭 */
		val = readl_relaxed(priv->base + 0xd0);
		writel_relaxed(val & ~(BIT(0) | BIT(1)), priv->base + 0xd0);
	}
	val = readl_relaxed(priv->base + off);
	writel_relaxed(val | BIT(bit), priv->base + off);
	spin_unlock_irqrestore(&priv->lock, flags);
	return 0;
}

static int gk_reset_deassert(struct reset_controller_dev *rc, unsigned long id)
{
	struct gk_crg_priv *priv = to_gk_crg(rc);
	u32 off = (id >> HISI_RESET_OFF_SHIFT) & 0xfff;
	u32 bit = (id >> HISI_RESET_BIT_SHIFT) & 0x1f;
	unsigned long flags;
	u32 val;
	spin_lock_irqsave(&priv->lock, flags);
	val = readl_relaxed(priv->base + off);
	writel_relaxed(val & ~BIT(bit), priv->base + off);
	readl_relaxed(priv->base + off); /* 屏障 */
	if (off == 0x388 && bit == 4) {
		/* PHY 复位释放后恢复 MAC 侧时钟 */
		val = readl_relaxed(priv->base + 0xd0);
		writel_relaxed(val | BIT(0) | BIT(1), priv->base + 0xd0);
	}
	spin_unlock_irqrestore(&priv->lock, flags);
	return 0;
}

static int gk_reset_status(struct reset_controller_dev *rc, unsigned long id)
{
	struct gk_crg_priv *priv = to_gk_crg(rc);
	u32 off = (id >> HISI_RESET_OFF_SHIFT) & 0xfff;
	u32 bit = (id >> HISI_RESET_BIT_SHIFT) & 0x1f;
	return !!(readl_relaxed(priv->base + off) & BIT(bit));
}

static const struct reset_control_ops gk_reset_ops = {
	.assert   = gk_reset_assert,
	.deassert = gk_reset_deassert,
	.status   = gk_reset_status,
};

static int gk_crg_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct device_node *np = dev->of_node;
	struct gk_crg_priv *priv;
	char log[384] = "";
	int pos = 0, i, ret;
	unsigned long flags;
	u32 val;

	priv = devm_kzalloc(dev, sizeof(*priv), GFP_KERNEL);
	if (!priv)
		return -ENOMEM;
	priv->base = devm_of_iomap(dev, np, 0, NULL);
	if (IS_ERR_OR_NULL(priv->base)) {
		dev_err(dev, "gk6323v100c-crg: iomap failed\n");
		return -ENXIO;
	}
	spin_lock_init(&priv->lock);
	platform_set_drvdata(pdev, priv);

	/* 1) 先开时钟门 */
	spin_lock_irqsave(&priv->lock, flags);
	for (i = 0; i < ARRAY_SIZE(gk_clocks); i++) {
		const struct gk_bit *g = &gk_clocks[i];
		val = readl_relaxed(priv->base + g->off);
		writel_relaxed(val | BIT(g->bit), priv->base + g->off);
	}
	spin_unlock_irqrestore(&priv->lock, flags);

	/* 2) 再 deassert 软复位：USB PHY 复位需时钟稳定后延时 */
	udelay(20);
	spin_lock_irqsave(&priv->lock, flags);
	for (i = 0; i < ARRAY_SIZE(gk_resets); i++) {
		const struct gk_bit *g = &gk_resets[i];
		val = readl_relaxed(priv->base + g->off);
		writel_relaxed(val & ~BIT(g->bit), priv->base + g->off);
	}
	readl_relaxed(priv->base); /* 屏障，保证写生效 */
	spin_unlock_irqrestore(&priv->lock, flags);
	udelay(100); /* USB/EHCI PHY PLL 锁定时间 */

	/*
	 * 3) FEPHY 复位不再由本驱动做：dts 已给 femac 补上
	 *      resets = <&cru 0xd0 3>, <&cru 0x388 4>;
	 *      reset-names = "mac", "phy";
	 *    hisi_femac 会按 hisilicon,phy-reset-delays-us
	 *    （10ms/10ms/500ms）对 0x388 bit4 做一次完整 PHY 复位，
	 *    并在复位前后经下面的 gk_reset_assert/deassert 关闭、
	 *    重开 MAC 侧时钟（0xd0 bit0/1）——这正是 mv200 硬件要求。
	 *    这里只保证 FEPHY 时钟门（0x388 bit0）已由上面的
	 *    gk_clocks 打开（由他自己释放或按时序复位）。
	 */

	for (i = 0; i < ARRAY_SIZE(gk_clocks); i++)
		pos += snprintf(log + pos, sizeof(log) - pos,
				"%s%s", i ? "," : "", gk_clocks[i].name);
	pr_info("gk6323v100c-crg f8a22000: clk [%s]\n", log);

	pos = 0;
	for (i = 0; i < ARRAY_SIZE(gk_resets); i++)
		pos += snprintf(log + pos, sizeof(log) - pos,
				"%s%s", i ? "," : "", gk_resets[i].name);
	pr_info("gk6323v100c-crg f8a22000: rst released [%s]\n", log);

	priv->rcdev.owner           = THIS_MODULE;
	priv->rcdev.ops             = &gk_reset_ops;
	priv->rcdev.of_node         = np;
	priv->rcdev.nr_resets       = 0x1000U << 16;
	priv->rcdev.of_reset_n_cells = 2;
	priv->rcdev.of_xlate        = gk_reset_of_xlate;
	ret = devm_reset_controller_register(dev, &priv->rcdev);
	if (ret) {
		dev_err(dev, "gk6323v100c-crg: reset_controller_register failed %d\n", ret);
		return ret;
	}
	return 0;
}

static const struct of_device_id gk_crg_of_match[] = {
	{ .compatible = "goke,gk6323v100c-crg" },
	{ .compatible = "goke,gk6323v100c-cru" },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(of, gk_crg_of_match);

static struct platform_driver gk_crg_driver = {
	.probe = gk_crg_probe,
	.driver = {
		.name           = "gk6323v100c-crg",
		.of_match_table = gk_crg_of_match,
	},
};

/* subsys_initcall：在 device_initcall 外设 probe 前执行 */
static int __init gk_crg_init(void)
{
	return platform_driver_register(&gk_crg_driver);
}
subsys_initcall(gk_crg_init);

static void __exit gk_crg_exit(void)
{
	platform_driver_unregister(&gk_crg_driver);
}
module_exit(gk_crg_exit);

MODULE_AUTHOR("GK6323V100C mainline port");
MODULE_DESCRIPTION("CRG gate + reset controller for Goke GK6323V100C");
MODULE_LICENSE("GPL");
