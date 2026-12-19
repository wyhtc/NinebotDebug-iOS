#!/usr/bin/env python3
"""出包前自检：固件哈希链路、清单一致性、版本号一致性。"""
import hashlib, os, re, subprocess, sys, tempfile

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
# 透传条目同时满足上面的普通资产正则，这里剔除，避免要求不存在的 .fw
_pt = {n for n, _, _ in passthrough}
entries = [e for e in entries if e[0] not in _pt]
print(f"清单条目: {len(entries)}")

seen = set()
for name, bin_sha, plain_sha, size in entries:
    size = int(size.replace("_", ""))
    fw = os.path.join(FW_DIR, name[:-4] + ".fw")
    seen.add(os.path.basename(fw))
    if not os.path.exists(fw):
        fail.append(f"缺少明文固件 {os.path.basename(fw)}")
        continue
    plain = sha(fw)
    if plain != plain_sha:
        fail.append(f"{os.path.basename(fw)} 明文 SHA 不符")
        continue
    with tempfile.NamedTemporaryFile(suffix=".bin", delete=False) as tmp:
        out = tmp.name
    r = subprocess.run([ENCRYPT, fw, out], capture_output=True)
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
        print(f"  OK {name}")
    os.unlink(out)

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
    if f.endswith(".bin") and f not in seen:
        fail.append(f"Resources/Firmware 里出现未登记的 .bin：{f}")

# 板型一致性：isTFT 标记必须与固件容器 magic 对齐（防止 TFT 固件被按 DIS 通道写入）
APP = os.path.join(ROOT, "Sources/AppModel.swift")
# test 分支把 WriteKind / isTFT 拆到了 AppModel+Tools.swift，两处都并入再解析
APP_PARTS = [APP, os.path.join(ROOT, "Sources/AppModel+Tools.swift")]
app = "\n".join(open(p).read() for p in APP_PARTS if os.path.exists(p))
m = re.search(r'var isTFT: Bool \{(.*?)\n    \}', app, re.S)
if not m:
    fail.append("AppModel(+Tools).swift 缺少 isTFT 板型声明")
else:
    block = m.group(1)
    true_part = block.split('return true')[0]
    tft_kinds = set(re.findall(r'\.([A-Za-z0-9_]+)', true_part))
    # loadData 里 case -> 资产变量（只认带 FirmwareCatalog.xxx 的静态资产）
    load_map = dict(re.findall(r'case \.([A-Za-z0-9_]+):\s*\n\s*return try FirmwareCatalog\.load\(FirmwareCatalog\.([A-Za-z0-9_]+)', app))
    # 资产变量 -> 明文 .bin 文件名
    var_to_file = dict(re.findall(r'static let ([A-Za-z0-9_]+) = FirmwareAsset\(\s*\n?\s*[^\n]*?fileName:\s*"([^"]+\.bin)"', src, re.S))
    for kind, var in load_map.items():
        bn = var_to_file.get(var)
        if not bn:
            continue
        fw = os.path.join(FW_DIR, bn)
        if not os.path.exists(fw):
            continue
        magic = open(fw, "rb").read(7)
        is_tft_fw = magic == b"RAW4TFT"
        if is_tft_fw and kind not in tft_kinds:
            fail.append(f"{kind} 的固件是 TFT 容器，但 isTFT 未标为 true（会被当 DIS 写入）")
        if (not is_tft_fw) and kind in tft_kinds:
            fail.append(f"{kind} 被标为 TFT，但固件 magic={magic!r} 不是 RAW4TFT")
    print(f"  板型校验：TFT {sorted(tft_kinds)}")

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
