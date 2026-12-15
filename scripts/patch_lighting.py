#!/usr/bin/env python3
"""灯效固件自动魔改：把上游 DIS v601 灯效明文改成"解锁 25 + 固定 5700W 基准 + 紫/黄默认色 + 默认 90%/开启"。

用法：
  python3 scripts/patch_lighting.py --in upstream.fw --out out.fw \
      [--bin-out out.bin --tea /tmp/tea_encrypt] \
      [--update-catalog Sources/Model/FirmwareCatalog.swift]

设计原则：所有补丁都按「锚点唯一匹配」落地，不靠绝对偏移。
上游结构一变（锚点找不到 / 不唯一），脚本立刻报错退出，绝不出半成品包。
"""
import argparse, hashlib, struct, subprocess, sys, zlib

BASE = 0x10000
HDR = 0x400

# (名称, VMA, 原始字节, 目标字节)
PATCHES = [
    ("P档默认色→黄 #FEFA41 (1/4)", 0x6E0B4, "ff69b4", "fefa41"),
    ("P档默认色→黄 #FEFA41 (2/4)", 0x6E340, "ff69b4", "fefa41"),
    ("P档默认色→黄 #FEFA41 (3/4)", 0x6E4B0, "ff69b4", "fefa41"),
    ("P档默认色→黄 #FEFA41 (4/4)", 0x6E738, "ff69b4", "fefa41"),
    ("落盘记录 [5] 强写 1（重启自动解锁）", 0x6E7BE, "7868", "0120"),
    ("默认主色→紫 #992ABD (1/5)", 0x6E884, "ff69b4", "992abd"),
    ("默认主色→紫 #992ABD (2/5)", 0x6E970, "ff69b4", "992abd"),
    ("F7 写入：bhi.w → 窄跳 + adds", 0x6EB2E, "00f21d80", "1dd89b1c"),
    ("F7 回读判据 cmp #1 → #2", 0x6EB44, "01", "02"),
    ("F7 回读取反 #1 → #0", 0x6EB48, "01", "00"),
    ("F7 回读取反 #0 → #1", 0x6EB4A, "00", "01"),
    ("钳位判据 cmp #1 → #2", 0x6F306, "01", "02"),
    ("钳位分支 beq → bne", 0x6F308, "00", "40"),
    ("F5 默认：紫 + 启用 + 阈值90", 0x6F5DC, "ff69b43232", "992abd335a"),
    ("功率爆闪固定 5700W 基准", 0x6F668, "07fb05f5ac4240f20280", "41f244677d43ac4201d9"),
    ("F5 模板2：紫 + 启用", 0x6F698, "ff69b432", "992abd33"),
    ("F5 模板3：紫 + 启用 + 阈值90", 0x6F784, "ff69b43232", "992abd335a"),
]


def die(msg):
    print(f"[失败] {msg}", file=sys.stderr)
    sys.exit(2)


def read_fw(path):
    d = open(path, "rb").read()
    if d[:4] != b"RAW ":
        die(f"{path} 不是明文容器（应以 'RAW ' 开头）")
    imlen = struct.unpack("<I", d[0xC:0x10])[0]
    start = struct.unpack("<I", d[0x18:0x1C])[0] or HDR
    if start + imlen > len(d):
        die("头部长度字段与文件大小不符")
    return bytearray(d), start, imlen


def anchor_ok(buf, off, size, span):
    """以 off 为中心取 span 字节，确认该片段在镜像内唯一"""
    lo = max(0, off - span)
    hi = min(len(buf), off + size + span)
    frag = bytes(buf[lo:hi])
    return buf.count(frag) == 1, frag, lo


def apply(img):
    for name, vma, old_hex, new_hex in PATCHES:
        off = vma - BASE
        old, new = bytes.fromhex(old_hex), bytes.fromhex(new_hex)
        if len(old) != len(new):
            die(f"{name}：补丁长度不等")
        if off < 0 or off + len(old) > len(img):
            die(f"{name}：地址 0x{vma:X} 超出镜像范围")
        if bytes(img[off:off + len(old)]) != old:
            die(f"{name}：0x{vma:X} 处字节与预期不符（实际 {bytes(img[off:off+len(old)]).hex()}），"
                f"上游结构可能已变，需要人工适配")
        ok = False
        for span in (16, 24, 32, 48, 64, 96):
            ok, frag, lo = anchor_ok(img, off, len(old), span)
            if ok:
                break
        if not ok:
            die(f"{name}：0x{vma:X} 附近找不到唯一锚点，拒绝盲改")
        img[off:off + len(new)] = new
    return len(PATCHES)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--in", dest="inp", required=True)
    ap.add_argument("--out", dest="outp", required=True)
    ap.add_argument("--bin-out")
    ap.add_argument("--tea")
    ap.add_argument("--update-catalog")
    a = ap.parse_args()

    d, start, imlen = read_fw(a.inp)
    img = bytearray(d[start:start + imlen])
    n = apply(img)
    crc = zlib.crc32(bytes(img)) & 0xFFFFFFFF
    struct.pack_into("<I", d, 0x10, crc)
    d[start:start + imlen] = img
    open(a.outp, "wb").write(bytes(d))
    plain_sha = hashlib.sha256(bytes(d)).hexdigest()
    print(f"已应用 {n} 处补丁 → {a.outp}")
    print(f"镜像 {imlen} 字节，头部 CRC 重算为 0x{crc:08X}")
    print(f"明文 SHA-256 {plain_sha}")

    if a.bin_out:
        tea = a.tea or "/tmp/tea_encrypt"
        subprocess.run(["gcc", "-O2", "-o", tea, "scripts/tea_encrypt.c"], check=True)
        subprocess.run([tea, a.outp, a.bin_out], check=True)
        b = open(a.bin_out, "rb").read()
        if len(b) % 8:
            die("输出 .bin 长度不是 8 的倍数")
        bin_sha = hashlib.sha256(b).hexdigest()
        print(f"加密包 {len(b)} 字节，SHA-256 {bin_sha}")
        info = dict(size=len(b), sha256=bin_sha, plainSha256=plain_sha)
    else:
        info = dict(plainSha256=plain_sha)

    if a.update_catalog:
        p = a.update_catalog
        s = open(p).read()
        import re
        m = re.search(r"static let lightingV5 = FirmwareAsset\((.*?)\n    \)", s, re.S)
        if not m:
            die("在 FirmwareCatalog.swift 里找不到 lightingV5 条目")
        block = m.group(0)
        nb = block
        if "size" in info:
            nb = re.sub(r'size: [0-9_]+', f"size: {info['size']:,}".replace(",", "_"), nb)
            nb = re.sub(r'sha256: "[0-9a-f]{64}"', f'sha256: "{info["sha256"]}"', nb, count=1)
        nb = re.sub(r'plainSha256: "[0-9a-f]{64}"', f'plainSha256: "{info["plainSha256"]}"', nb)
        if nb != block:
            open(p, "w").write(s.replace(block, nb))
            print(f"已更新 {p} 里的 lightingV5 条目")
    return 0


if __name__ == "__main__":
    sys.exit(main())
