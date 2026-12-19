#!/usr/bin/env python3
"""出包前自检：固件哈希链路、清单一致性、版本号一致性。"""
import hashlib, json, os, re, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CATALOG = os.path.join(ROOT, "Sources/Model/FirmwareCatalog.swift")
FW_DIR = os.path.join(ROOT, "Resources/Firmware")
ENCRYPT = sys.argv[1] if len(sys.argv) > 1 else "/tmp/tea_encrypt"

fail = []
warn = []

def sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

src = open(CATALOG).read()
# 普通资产：fileName + sha256 + plainSha256 + size
entries = re.findall(
    r'fileName:\s*"([^"]+\.bin)",\s*sha256:\s*"([0-9a-f]{64})",\s*plainSha256:\s*"([0-9a-f]{64})",\s*size:\s*([\d_]+)',
    src, re.S)
# 透传资产：passthrough: true，直接存 .bin，只校验 SHA-256
passthrough = re.findall(
    r'fileName:\s*"([^"]+\.bin)",\s*sha256:\s*"([0-9a-f]{64})",\s*plainSha256:\s*"[0-9a-f]*",\s*size:\s*([\d_]+),\s*label:\s*"[^"]*",\s*thirdParty:\s*\w+,\s*\n?\s*passthrough:\s*true',
    src, re.S)
# 增量补丁：派生固件不再单独打包，从 base + patch 重建后参与同样校验
deltas_path = os.path.join(FW_DIR, "deltas.json")
DELTAS = json.load(open(deltas_path)) if os.path.exists(deltas_path) else {}

def apply_patch(base: bytes, patch: str) -> bytes:
    out = bytearray()
    for seg in patch.split(";"):
        if not seg: continue
        if seg[0] == "c":
            off, n = map(int, seg[1:].split(","))
            out += base[off:off+n]
        elif seg[0] == "l":
            out += bytes.fromhex(seg[1:])
        else:
            raise ValueError("bad patch seg")
    return bytes(out)

def reconstruct(fw_name, _seen=None):
    """返回明文数据（.fw 文件或 base+patch）。"""
    path = os.path.join(FW_DIR, fw_name)
    if os.path.exists(path):
        return open(path, "rb").read()
    if fw_name in DELTAS:
        d = DELTAS[fw_name]
        base = reconstruct(d["base"], _seen)
        return apply_patch(base, d["patch"])
    return None

print(f"清单条目: {len(entries)}")

seen = set()
for name, bin_sha, plain_sha, size in entries:
    size = int(size.replace("_", ""))
    fw_name = name[:-4] + ".fw"
    fw = os.path.join(FW_DIR, fw_name)
    seen.add(fw_name)
    if not os.path.exists(fw) and fw_name not in DELTAS:
        fail.append(f"缺少明文固件 {fw_name}")
        continue
    data = reconstruct(fw_name)
    if data is None:
        fail.append(f"{fw_name} 补丁无法重建（base 缺失）")
        continue
    plain = hashlib.sha256(data).hexdigest()
    if plain != plain_sha:
        fail.append(f"{fw_name} 明文 SHA 不符")
        continue
    with tempfile.NamedTemporaryFile(suffix=".fw", delete=False) as tmp:
        tmp.write(data); src_fw = tmp.name
    with tempfile.NamedTemporaryFile(suffix=".bin", delete=False) as tmp:
        out = tmp.name
    r = subprocess.run([ENCRYPT, src_fw, out], capture_output=True)
    if r.returncode != 0:
        fail.append(f"{os.path.basename(fw)} 重新加密失败")
        continue
    enc_size = os.path.getsize(out)
    enc_sha = sha(out)
    if enc_size != size:
        fail.append(f"{os.path.basename(fw)} 密文长度 {enc_size} ≠ {size}")
    elif enc_sha != bin_sha:
        fail.append(f"{os.path.basename(fw)} 密文 SHA 与上游不一致")
    else:
        tag = " (delta)" if not os.path.exists(fw) else ""
        print(f"  OK {name}{tag}")
    os.unlink(out); os.unlink(src_fw)

for name, bin_sha, size in passthrough:
    size = int(size.replace("_", ""))
    path = os.path.join(FW_DIR, name)
    seen.add(name)
    if not os.path.exists(path):
        fail.append(f"缺少透传固件 {name}")
        continue
    if os.path.getsize(path) != size:
        fail.append(f"{name} 长度不符")
    elif sha(path) != bin_sha:
        fail.append(f"{name} SHA-256 与上游不一致")
    else:
        print(f"  OK {name} (passthrough)")

for f in sorted(os.listdir(FW_DIR)):
    if f.endswith(".fw") and f not in seen:
        fail.append(f"多余固件文件 {f}")
    if f in DELTAS and os.path.exists(os.path.join(FW_DIR, f)):
        fail.append(f"派生固件 {f} 仍然整包存在（应只保留补丁）")
    if f.endswith(".bin") and f not in seen:
        fail.append(f"Resources/Firmware 里出现未登记的 .bin：{f}")

# 版本号一致性
proj = open(os.path.join(ROOT, "project.yml")).read()
wf = open(os.path.join(ROOT, ".github/workflows/ios.yml")).read()
mv = re.search(r'MARKETING_VERSION:\s*"([^"]+)"', proj)
wv = re.search(r'export MARKETING_VERSION="([^"\.]+(?:\.[^"\.]+)?)\.\$\{GITHUB_RUN_NUMBER\}"', wf)
if mv and wv and mv.group(1) != wv.group(1):
    warn.append(f"project.yml 版本 {mv.group(1)} 与工作流 {wv.group(1)} 不一致")

if warn:
    print("警告：")
    for w in warn:
        print("  ⚠ " + w)
if fail:
    print("失败：")
    for f in fail:
        print("  ✗ " + f)
    sys.exit(1)
print(f"预检通过：{len(entries)} 个固件全部与上游逐字节一致")
