#!/usr/bin/env python3
"""把安卓/上游的 TEA 加密固件包（.bin）解密成 App 内置的明文 .fw。

与 Sources/Protocol/NinebotTEA.swift 的 decrypt 逐行对应：
- 8 字节块，32 轮，delta = 0x9E3779B9，每处理 1024 字节轮换一次子密钥
- 末尾 4 字节是校验和，校验通过后从输出中剔除

用法:
  tea_decrypt.py <in.bin> <out.fw>
验证闭环（加密方向用仓库自带的 C 实现，避免两处实现同时出错）:
  tea_decrypt.py a.bin a.fw && ./tea_encrypt a.fw back.bin && sha256sum back.bin
  back.bin 的 SHA-256 必须等于 a.bin 的 SHA-256。
"""
import hashlib
import struct
import sys

DEFAULT_KEY = bytes([
    0xFE, 0x80, 0x1C, 0xB2,
    0xD1, 0xEF, 0x41, 0xA6,
    0xA4, 0x17, 0x31, 0xF5,
    0xA0, 0x68, 0x24, 0xF0,
])
DELTA = 0x9E3779B9
ROUNDS = 32
MASK = 0xFFFFFFFF


def read_u32(data, offset):
    if offset < 0 or offset + 4 > len(data):
        return 0
    return struct.unpack_from("<I", data, offset)[0]


def write_u32(buf, offset, value):
    struct.pack_into("<I", buf, offset, value & MASK)


def initial_key():
    return [read_u32(DEFAULT_KEY, i * 4) for i in range(4)]


def update_key(key):
    out = []
    for index in range(4):
        value = key[index]
        updated = 0
        for byte_index in range(4):
            source = (value >> (byte_index * 8)) & 0xFF
            transformed = (source + (index * 4 + byte_index)) & 0xFF
            updated |= transformed << (byte_index * 8)
        out.append(updated & MASK)
    return out


def checksum(data, length):
    total = 0
    offset = 0
    while offset + 4 <= length:
        total = (total + read_u32(data, offset)) & MASK
        offset += 4
    folded = ((total >> 16) & 0xFFFF) | ((total & 0xFFFF) << 16)
    return (~folded) & MASK


def decrypt(data):
    if not data or len(data) % 8 != 0:
        raise SystemExit(f"加密固件大小必须是 8 的倍数（当前 {len(data)}）")
    plain = bytearray(len(data))
    key = initial_key()
    prev_y = prev_z = 0
    processed = 0
    offset = 0
    while offset < len(data):
        if processed == 1024:
            key = update_key(key)
            processed = 0
        y = read_u32(data, offset)
        z = read_u32(data, offset + 4)
        src_y, src_z = y, z
        total = (DELTA * ROUNDS) & MASK
        for _ in range(ROUNDS):
            z = (z - (((y << 4) + key[2]) ^ (y + total) ^ ((y >> 5) + key[3]))) & MASK
            y = (y - (((z << 4) + key[0]) ^ (z + total) ^ ((z >> 5) + key[1]))) & MASK
            total = (total - DELTA) & MASK
        write_u32(plain, offset, y ^ prev_y)
        write_u32(plain, offset + 4, z ^ prev_z)
        prev_y, prev_z = src_y, src_z
        processed += 8
        offset += 8

    expected = read_u32(plain, len(plain) - 4)
    actual = checksum(plain, len(plain) - 4)
    if expected != actual:
        raise SystemExit(
            f"TEA 校验和不匹配（0x{expected:08X} != 0x{actual:08X}）："
            "这个包可能不是本机 key 加密的"
        )
    return bytes(plain[:-4])


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    src, dst = sys.argv[1], sys.argv[2]
    with open(src, "rb") as f:
        raw = f.read()
    plain = decrypt(raw)
    with open(dst, "wb") as f:
        f.write(plain)
    print(f"{src} ({len(raw)} B)")
    print(f"  -> {dst} ({len(plain)} B, size-4={len(raw) - 4 == len(plain)})")
    print(f"  加密包 SHA-256 {hashlib.sha256(raw).hexdigest()}")
    print(f"  明文 SHA-256   {hashlib.sha256(plain).hexdigest()}")


if __name__ == "__main__":
    main()
