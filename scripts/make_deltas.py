#!/usr/bin/env python3
"""生成固件增量补丁（体积优化）。

很多「解速 / 救砖 / 彩蛋」固件与同一车型的「原厂」只差几个字节（有时在别处插了一小段）。
包里只留一份整包（base），其余用补丁重建：
  Resources/Firmware/deltas.json  { "xxx.fw": {"base": "yyy.fw", "patch": "c0,64;l00ff;c128,..."} }
补丁格式：分号分隔的段，`c<偏移>,<长度>` 从 base 拷贝，`l<hex>` 字面量。
重建结果在 App 端（FirmwareCatalog.load）与预检脚本（preflight.py）都会做 SHA-256 校验。
"""
import hashlib, json, os, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FW_DIR = os.path.join(ROOT, "Resources/Firmware")
BS = 64  # 块大小

# (派生文件, 基础文件)。派生文件从包里删除，改由补丁生成。
PAIRS = [
    ("CZ90_DIS_v1323_speed.fw", "CZ90_DIS_v1323_stock.fw"),
    ("DIS_WMDLB25FKA0960_v601_speed.fw", "DIS_WMDLB25FKA0960_v601_blueEncrypt.fw"),
    ("F2Z_110MAX_DIS_2401_speed.fw", "F2Z_110MAX_DIS_2401_stock.fw"),
    ("F2Z_DIS_v865_25.fw", "F2Z_DIS_v865_stock.fw"),
    ("F2Z_DIS_v865_rescue.fw", "F2Z_DIS_v865_stock.fw"),
    ("F90M_DIS_v2_5_11_speed.fw", "F90M_DIS_v2_5_11_stock.fw"),
    ("FZ330_DIS_61358_speed_v4.fw", "FZ330_DIS_61358_stock.fw"),
    ("FZ3_110_DIS_v14_1_11_speed.fw", "FZ3_110_DIS_v14_1_11_stock.fw"),
    ("MMAX2_110P_speed.fw", "MMAX2_110P_stock.fw"),
    ("MZ3_30_speed.fw", "MZ3_30_original.fw"),
    ("MZ3_30_speed_toggle.fw", "MZ3_30_original.fw"),
    ("MZMIX25_speed.fw", "MZMIX25_stock.fw"),
    ("MZMAX2025_DIS_candidate.fw", "MZMIX25_stock.fw"),
    ("NZMIX_DIS_v314_displayv4.fw", "NZMIX_DIS_v314_stock.fw"),
    ("NZMIX_DIS_ThirdParty_PurpleStrobe.fw", "NZMIX_DIS_v314_stock.fw"),
    ("TFT_Z019CYX25E8C8297_v341_practical_v19_4_blueEncrypt.fw",
     "TFT_Z019CYX25E8C8297_v341_blueEncrypt.fw"),
    ("VZMIX_DIS_v3_2_7_speed.fw", "VZMIX_DIS_v3_2_7_stock.fw"),
    ("MZ1_30_DIS_v2_0_4_speed_kw.fw", "MZ1_30_DIS_v2_0_4_stock.fw"),
]


def build_patch(base: bytes, target: bytes) -> str:
    """把 target 表示为「从 base 拷贝若干段 + 少量字面量」。"""
    idx = {}
    for i in range(0, len(base) - BS + 1, BS):
        idx.setdefault(base[i:i + BS], []).append(i)

    segs = []          # ("c", off, len) 或 ("l", bytes)
    lit = bytearray()
    i = 0
    last_base_end = -1
    while i + BS <= len(target):
        blk = target[i:i + BS]
        cands = idx.get(blk)
        if cands:
            # 优先接着上一段继续拷贝
            off = None
            if last_base_end >= 0 and last_base_end + BS <= len(base) \
                    and base[last_base_end:last_base_end + BS] == blk:
                off = last_base_end
            else:
                off = cands[0]
            if lit:
                segs.append(("l", bytes(lit))); lit.clear()
            if segs and segs[-1][0] == "c" and segs[-1][1] + segs[-1][2] == off:
                segs[-1] = ("c", segs[-1][1], segs[-1][2] + BS)
            else:
                segs.append(("c", off, BS))
            last_base_end = off + BS
            i += BS
        else:
            lit.append(target[i]); i += 1
    lit.extend(target[i:])
    if lit:
        segs.append(("l", bytes(lit)))
    parts = []
    for seg in segs:
        if seg[0] == "c":
            parts.append(f"c{seg[1]},{seg[2]}")
        else:
            parts.append("l" + seg[1].hex())
    return ";".join(parts)


def apply_patch(base: bytes, patch: str) -> bytes:
    out = bytearray()
    for seg in patch.split(";"):
        if not seg:
            continue
        if seg[0] == "c":
            off, n = map(int, seg[1:].split(","))
            out += base[off:off + n]
        elif seg[0] == "l":
            out += bytes.fromhex(seg[1:])
        else:
            raise ValueError("bad patch seg " + seg[:20])
    return bytes(out)


def main():
    deltas = {}
    for target, base in PAIRS:
        tp = os.path.join(FW_DIR, target)
        bp = os.path.join(FW_DIR, base)
        if not os.path.exists(bp):
            print("缺少 base:", base); sys.exit(1)
        if not os.path.exists(tp):
            print("跳过（已无整包）:", target)
            continue
        t = open(tp, "rb").read(); b = open(bp, "rb").read()
        patch = build_patch(b, t)
        assert apply_patch(b, patch) == t, target
        deltas[target] = {"base": base, "patch": patch}
        print(f"{target[:52]:52s} {len(t):9d} -> patch {len(patch):7d}  ({100*len(patch)/len(t):.1f}%)")
    with open(os.path.join(FW_DIR, "deltas.json"), "w") as f:
        json.dump(deltas, f, ensure_ascii=False, indent=1)
    print("wrote deltas.json:", len(deltas), "entries")


if __name__ == "__main__":
    main()
