#!/usr/bin/env python3
"""把自用魔改 v5 的参数嫁接（graft）到上游任意新版本的灯效固件上。

上游每一次出新版灯效固件（R4 → R5 → R6…），都在 v14 Settings 基线上叠加新的
菜单/设置代码。本脚本把这套"嫁接"流程固定下来：

    graft = 新基底 + (v5 相对官方 v14 Settings 的全部差异)

前提（脚本会逐一校验，失败即中止，不生成任何文件）：
  1. 三份明文长度必须一致（同一容器结构）；
  2. 差异只出现在 0x14 之后的数据区（0x10-0x13 是包标识，不能被覆盖）；
  3. v5 的每个改动段在新基底上必须是"原值"（与官方 v14 逐字节相同），
     否则说明新基底自己动过同一处 —— 需要人工判断谁优先。

用法：
    python3 scripts/make_magic.py \
        --base   r5.fw            # 上游新版本（明文 .fw）
        --v5     v5.fw            # 自用魔改 v5（明文）
        --stock  official_v14.fw  # 官方 v14 Settings（明文，做差异基线）
        --out    magic_r5.fw

加密成 .bin 用 scripts/tea_encrypt.c（先 make 出可执行文件）：
    cc -O2 -o tea_encrypt scripts/tea_encrypt.c
    ./tea_encrypt magic_r5.fw magic_r5.bin
"""
import argparse
import hashlib
import sys

HEADER_SKIP = 0x14  # 0x10-0x13 是包标识（v14=1a08129b / R4=4db80b7a / v5=18ee0a2c）


def segments(a: bytes, b: bytes, skip: int = HEADER_SKIP):
    """返回 a→b 的所有差异段 [(start, end), ...]，跳过文件头。"""
    out = []
    i = skip
    n = min(len(a), len(b))
    while i < n:
        if a[i] != b[i]:
            s = i
            while i < n and a[i] != b[i]:
                i += 1
            out.append((s, i))
        else:
            i += 1
    return out


def sha(b: bytes) -> str:
    return hashlib.sha256(b).hexdigest()


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", required=True, help="上游新版本明文 .fw")
    ap.add_argument("--v5", required=True, help="自用魔改 v5 明文 .fw")
    ap.add_argument("--stock", required=True, help="官方 v14 Settings 明文 .fw")
    ap.add_argument("--out", required=True, help="输出明文 .fw")
    ap.add_argument("--allow-conflict", action="store_true",
                    help="允许覆盖新基底已改过的同一处（默认拒绝）")
    args = ap.parse_args()

    base = bytearray(open(args.base, "rb").read())
    v5 = open(args.v5, "rb").read()
    stock = open(args.stock, "rb").read()

    if not (len(base) == len(v5) == len(stock)):
        print(f"✗ 长度不一致：base={len(base)} v5={len(v5)} stock={len(stock)}；"
              f"容器结构变了，需人工分析", file=sys.stderr)
        return 1

    # 包标识必须保留新基底自己的，不能被 v5 覆盖
    header = [i for i in range(0, HEADER_SKIP) if base[i] != v5[i]]
    if header:
        print(f"· 包标识差异在 0x10-0x13（{len(header)}B），按设计保留新基底的标识")

    own = segments(stock, v5)          # v5 相对官方的自定义
    base_changes = segments(stock, bytes(base))  # 新基底相对官方改了什么

    conflicts = []
    for s, e in own:
        if any(s < e2 and s2 < e for s2, e2 in base_changes):
            if not args.allow_conflict:
                conflicts.append((s, e))
            else:
                print(f"  ! 强制覆盖冲突段 0x{s:05X}-0x{e-1:05X}")

    if conflicts:
        print("✗ 新基底动过与 v5 相同的偏移，无法自动判断优先级：", file=sys.stderr)
        for s, e in conflicts:
            print(f"    0x{s:05X}-0x{e-1:05X} ({e-s}B) "
                  f"官方={stock[s:e].hex()} v5={v5[s:e].hex()} "
                  f"新基底={bytes(base[s:e]).hex()}", file=sys.stderr)
        print("  确认以 v5 为准可加 --allow-conflict 重跑。", file=sys.stderr)
        return 2

    for s, e in own:
        base[s:e] = v5[s:e]

    out = bytes(base)
    print(f"✓ 已嫁接 {len(own)} 段 / {sum(e - s for s, e in own)} 字节")
    print(f"  官方 v14 明文 {sha(stock)}")
    print(f"  自用 v5  明文 {sha(v5)}")
    print(f"  新基底   明文 {sha(open(args.base, 'rb').read())}")
    print(f"  嫁接结果 明文 {sha(out)}")
    print(f"  与自用 v5 差异 {sum(e - s for s, e in segments(v5, out))} 字节"
          f"（= 新基底自己的全部改动）")

    open(args.out, "wb").write(out)
    print(f"  -> {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
