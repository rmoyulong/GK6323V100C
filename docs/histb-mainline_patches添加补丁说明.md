# GK6323V100C 7.4：CRG 驱动源码入库（单一来源）

把 `crg-gk6323v100c.c` 从工作流内嵌的 heredoc 里搬进补丁库，成为**唯一来源**；工作流不再自己写这份源码，
因此覆盖式写入把 SDIO2 时钟修复冲掉的那条路径被彻底切断。

## 改了什么

### 1. 新增补丁（放入补丁库）

`511-01-clk-hisilicon-add-GK6323V100C-CRG-clock-and-reset-dr.patch`

- 新建 `drivers/clk/hisilicon/crg-gk6323v100c.c`（282 行，**含 SDIO2/PERI_CRG163 @0x28c 时钟修复**）
- 追加 `drivers/clk/hisilicon/Kconfig` 的 `COMMON_CLK_GK6323V100C`
- 追加 `drivers/clk/hisilicon/Makefile` 的 `crg-gk6323v100c.o`
- 按库规成形：quilt 体（`--- a/` / `+++ b/`，新文件用 `--- /dev/null`，无 `diff --git` / `index` /
  `new file mode`）、format-patch 头 + diffstat、单补丁提交用裸 `[PATCH]`、带 `Signed-off-by:`

### 2. 两个工作流各删掉一整段内嵌源码

删除步骤「部署 GK6323V100C CRG 门控与复位驱动」（`cat > drivers/clk/hisilicon/crg-gk6323v100c.c << 'CEOF'`
那 319 行，含后面的 Kconfig / Makefile 追加与自检），并修正下方一处引用该步骤的注释。

| 文件 | 步骤数 |
|---|---|
| `.github/workflows/gk6323.yml` | 22 → 21 |
| `.github/workflows/gk6323-2G.yml` | 18 → 17 |

「部署内核配置并强制关键驱动内置」里的 `scripts/config --enable COMMON_CLK_GK6323V100C` 与
`--disable COMMON_CLK_HI3798MV200` **保留不动**，仍然需要。

## 为什么编号是 511，不是 4xx

- 新驱动属 `3xx-7xx`；按添加行数（290 行）本该落 `4xx`。
- 但 `505-02` 在 Kconfig / Makefile 的**文件末尾**追加，我方若排在它前面，`git apply` 会因为尾部上下文
  不再吻合而失败——已实测：编号 `410` 时 `505-02` 报 `patch does not apply`，`511` 时全链通过。
- 所以取 `510` 与 `515` 之间的空号 `511`（库规允许"在邻居之间插一个非 5 倍数"），排在
  `500-02` / `505-02` / `510-02` 之后。

## 落地步骤

1. **补丁库**（你的 fork `rmoyulong/histb-mainline_patches`）
   - **先删掉旧的 `900-01-clk-add-gk6323v100c-crg-driver.patch`**。它也会创建同一个 `.c`，两份并存会让
     后应用的那份报「文件已存在」而中止整个补丁步骤。
   - 放入新的 `511-01-clk-hisilicon-add-GK6323V100C-CRG-clock-and-reset-dr.patch`。
   - 需要重建清单时 `ls *.patch > series`（该库不跟踪 `series`，文件列表本身就是清单）。
2. **工程仓库 `GK6323V100C`**
   - 覆盖 `.github/workflows/gk6323.yml` 与 `.github/workflows/gk6323-2G.yml`。
   - 工程里原有的 `patches/900-01-…` 与 `patches/crg-gk6323v100c.c` CI 并不读取，建议一并删掉，
     免得同一个驱动在补丁库和工程里两处各存一份。

## 推上去之前请改一处署名

补丁的 `From:` / `Signed-off-by:` 目前是占位 `rmoyulong <rmoyulong@users.noreply.github.com>`。
`Signed-off-by` 是有含义的署名（DCO），推送前请替换成你的真名与可用邮箱——改法是重写 `Subject:` 下面的
那一行，`Signed-off-by` 必须与 `From:` 一致。

## 验证做到哪一步

- **顺序实测**：`base → 300-01 → 500-02 → 505-02 → 510-02 → 511-01` 逐步 `git apply` 全部通过；
  最终 `Makefile` 里 `HI3798MV100` / `HI3798MV200` / `HI3716CV200` / `GK6323V100C` 四条齐全，
  `Kconfig` 四个 config 齐全，`crg-gk6323v100c.c` 生成 282 行。
- **格式自检**：无 `diff --git` / `index` / `new file mode`；有 `--- /dev/null`；无 `-- 2.34.1` 签名；
  shortname 截断到 52 字符，与库规及库内既有补丁（如 `105-02-…-in-YA.patch`）一致。
- **工作流**：YAML 解析通过，CRG 内嵌步骤已不存在，其后「DTB 兜底补丁」等步骤完好。
- **基线**：沙箱没有网络，用本地的 7.4-rc1 `clk/hisilicon/{Kconfig,Makefile}` 做基准（补丁库基线是
  7.4-rc5）；库里 `500-02` / `505-02` / `510-02` 的上下文与之逐字吻合，说明这块区域 rc1→rc5 未变。
  真机 CI 实编仍是最终确认。

## 一处范围提醒

补丁库自述面向 HiSilicon STB 平台（Hi3798MV100 / Hi3716CV200 / Hi3798MV200 / Hi3798MV200H），
GK6323V100C 是国科微的片子。放进你自己的 fork 没问题；若日后要把提交同步回上游补丁库，这一条会
显得越界，届时可以改放到你自己的工程仓库里。
