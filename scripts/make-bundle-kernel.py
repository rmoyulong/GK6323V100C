#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""把自编内核的 Image 与设备树组装成 p4「kernel.img」（大分区 / 作者 5 分区布局）。

背景
====
作者 / 官方的 5 分区整机包中，mmcblk0p4（16 MiB）是一枚 legacy uImage：
    -A arm -O u-boot -T standalone -C gzip，载入地址 0x12000000。
U-Boot 用 `bootm` 执行其中的 AArch32 自解压引导码，引导码把三样东西搬到
固定物理地址后热复位进 BL31：
    DTB        -> 0x00020000（内核从这个 DTB 读 /chosen/bootargs）
    arm64 Image-> 0x02000000
    （BL31 已在 p4 前段或由 fastboot 提供，本骨架沿用原包）

解压后的原始布局（逐字节实测，三份整机包完全一致）
================================================
    [0x00000, 0x06380)  引导码（含字面量池，本脚本仅就地改其中 5 个常量）
    [0x06380, 0x09340)  设备树 DTB（槽 12224 字节）
    [0x09340, EOF)      arm64 Linux Image
引导码把 DTB 与 Image 的**文件内偏移**写死在字面量池里：
    0x290 = 0x12006380   DTB  地址 = 基址 + 0x6380
    0x294 = DTB 长度（真 DTB totalsize）
    0x298 = 0x12009340   Image 地址 = 基址 + 0x9340
    0x29c = Image 长度（内嵌字节数）
    0x2a8 = Image 长度
    0x2b0 = DTB 长度
    0x2b4 = Image 长度
因此替换 DTB / Image 后，必须同步改写这 5 个长度常量；若 DTB 变大导致
Image 落点后移，还要同步改写 0x298 的 Image 地址常量。

用法
====
    make-bundle-kernel.py --skeleton scripts/bundle-skeleton.bin \\
        --image out/Image --dtb out/gk6323v100c-mediabox-q7.dtb \\
        --out out/kernel.img [--name "Linux-6.18.y-mediabox-q7"]

产物：16 MiB 的 kernel.img，可直接整刷 /dev/mmcblk0p4。
"""
import argparse
import gzip
import os
import struct
import sys
import zlib

MIB = 1 << 20
IMG_SIZE = 16 * MIB
UIMAGE_MAGIC = 0x27051956
FDT_MAGIC = 0xD00DFEED

CODE_END = 0x06380          # 引导码长度（骨架即为这一段）
DTB_OFF = 0x06380          # DTB 固定落在 0x6380
IMG_BASE = 0x12000000      # uImage load / entry，也是引导码内的链接基址

LEN_DTB_OFFS = (0x0294, 0x02B0)   # DTB 长度字面量
LEN_IMG_OFFS = (0x029C, 0x02A8, 0x02B4)   # Image 长度字面量
ADDR_IMG_OFF = 0x0298      # Image 地址字面量（0x12000000 + img_off）


def die(msg):
    print("::error::%s" % msg, file=sys.stderr)
    raise SystemExit(1)


def build_uimage(payload, name, load, entry):
    """手工构造 legacy uImage 头（64 字节）+ gzip payload。"""
    hdr = bytearray(64)
    struct.pack_into(">I", hdr, 0, UIMAGE_MAGIC)   # ih_magic
    struct.pack_into(">I", hdr, 4, 0)              # ih_hcrc（先清零后补）
    struct.pack_into(">I", hdr, 8, 0)              # ih_time
    struct.pack_into(">I", hdr, 12, len(payload))  # ih_size
    struct.pack_into(">I", hdr, 16, load)          # ih_load
    struct.pack_into(">I", hdr, 20, entry)         # ih_ep
    struct.pack_into(">I", hdr, 24, zlib.crc32(payload) & 0xFFFFFFFF)  # ih_dcrc
    hdr[28] = 17     # ih_os   = IH_OS_U_BOOT
    hdr[29] = 2      # ih_arch = IH_ARCH_ARM
    hdr[30] = 1      # ih_type = IH_TYPE_STANDALONE
    hdr[31] = 1      # ih_comp = IH_COMP_GZIP
    hdr[32:64] = name.encode("utf-8")[:32].ljust(32, b"\0")
    struct.pack_into(">I", hdr, 4, zlib.crc32(bytes(hdr)) & 0xFFFFFFFF)
    return bytes(hdr) + payload


def dtb_totalsize(path):
    head = open(path, "rb").read(8)
    if len(head) < 8:
        die("DTB 文件过短: %s" % path)
    magic, tot = struct.unpack(">II", head)
    if magic != FDT_MAGIC:
        die("DTB 魔数不是 d00dfeed: %s" % path)
    real = os.path.getsize(path)
    if tot > real:
        die("DTB totalsize(%d) 大于文件大小(%d)" % (tot, real))
    return tot


def main():
    ap = argparse.ArgumentParser(description="组装 p4 kernel.img（大分区 bundle）")
    ap.add_argument("--skeleton", default=os.path.join(os.path.dirname(__file__), "bundle-skeleton.bin"))
    ap.add_argument("--image", required=True, help="自编 arch/arm64/boot/Image")
    ap.add_argument("--dtb", required=True, help="自编板级 .dtb")
    ap.add_argument("--out", required=True, help="输出 16 MiB kernel.img")
    ap.add_argument("--name", default="Linux-6.18.y-mediabox-q7", help="uImage ih_name")
    args = ap.parse_args()

    if not os.path.isfile(args.skeleton):
        die("找不到骨架 %s" % args.skeleton)
    skel = open(args.skeleton, "rb").read()
    if len(skel) != CODE_END:
        die("骨架应为 %d 字节（0x%x），实为 %d" % (CODE_END, CODE_END, len(skel)))

    dtb = open(args.dtb, "rb").read()
    dtb_len = dtb_totalsize(args.dtb)
    if dtb_len > len(dtb):
        die("DTB 截断")
    image = open(args.image, "rb").read()
    img_len = len(image)

    # 新布局：DTB 固定 0x6380，Image 紧随其后（64 字节对齐），落点按 DTB 体积算。
    img_off = DTB_OFF + ((dtb_len + 63) // 64) * 64
    if img_off + img_len > IMG_SIZE - 64:
        die("组装后超过 16 MiB 分区：img_off=0x%x img_len=%d" % (img_off, img_len))

    code = bytearray(skel)
    for off in LEN_DTB_OFFS:
        struct.pack_into("<I", code, off, dtb_len)
    for off in LEN_IMG_OFFS:
        struct.pack_into("<I", code, off, img_len)
    struct.pack_into("<I", code, ADDR_IMG_OFF, IMG_BASE + img_off)

    raw = bytes(code) + dtb + b"\0" * (img_off - DTB_OFF - dtb_len) + image
    if len(raw) != img_off + img_len:
        die("组装长度自检失败")

    payload = gzip.compress(raw, compresslevel=9, mtime=0)
    if len(payload) + 64 > IMG_SIZE:
        die("gzip 后 %d 字节，超出 16 MiB 分区" % (len(payload) + 64))

    uimg = build_uimage(payload, args.name, IMG_BASE, IMG_BASE)

    img = bytearray(IMG_SIZE)
    img[0:len(uimg)] = uimg
    open(args.out, "wb").write(bytes(img))

    print("骨架      : %s（%d 字节，原样保留，仅改 5 个常量）" % (args.skeleton, len(skel)))
    print("DTB       : %s  totalsize=%d  落点 0x%x" % (os.path.basename(args.dtb), dtb_len, DTB_OFF))
    print("Image     : %s  %d 字节  落点 0x%x" % (os.path.basename(args.image), img_len, img_off))
    print("解压后总长: %d 字节" % len(raw))
    print("gzip 载荷 : %d 字节（分区余量 %d）" % (len(payload), IMG_SIZE - 64 - len(payload)))
    print("uImage    : name=%r load=0x%x ep=0x%x" % (args.name, IMG_BASE, IMG_BASE))
    print("已写出    : %s（%d 字节）" % (args.out, IMG_SIZE))
    print("写入目标  : /dev/mmcblk0p4（16 MiB 整分区）")


if __name__ == "__main__":
    main()
