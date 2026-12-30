#!/usr/bin/env python3
"""Check the firmware index with Python 3.9+.

    python3 scripts/verify-firmware-index.py
    python3 scripts/verify-firmware-index.py --fixtures /path/to/files-by-sha256
    python3 scripts/verify-firmware-index.py --online

Always validate the metadata, local source files and reconstructed DIS plaintext.
Use --online to also check every pinned GitHub source, including old releases.
Use --fixtures to do the same offline using files named by their source SHA-256.
The app separately verifies the final encrypted DIS container.
"""

import argparse
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from http.client import HTTPException
import json
from pathlib import Path
import re
import sys
from typing import NamedTuple
from urllib.request import HTTPRedirectHandler, build_opener

RESOURCES = Path(__file__).resolve().parents[1] / "Resources"
RAW = "https://raw.githubusercontent.com/wyhtc/NinebotDebug-iOS"
MAX_SIZE = 16 * 1024 * 1024

# Keep board and profile checks independent of the index being reviewed.
MIX = {"MZMIX2024", "未测试固件"}
MMAX = "Mmax2 110P"
STOCK_TFT = MIX | {MMAX, "MZMAX2025", "MZ3 30", "Fz3 110", "FZ330", "F2z 110"}
PROFILES = STOCK_TFT | {"Cz90", "MMAX110 Mk2", "MZ MIX 25", "F2z 110 Max", "NZMIX",
                        "F90M / Fz110 / 老款 FZMix", "VZ MIX", "MZ1 30"}
MARKET = {"mmax2TftMarket8_257": "2.5.17", "mmax2TftMarket8_262": "2.6.2"}
TFT = {
    "tftStock": STOCK_TFT, "mz3TftEgg": {"MZ3 30"},
    **dict.fromkeys(("mzMixPowerPanel", "mzMixPowerPanelV17", "tftEva01", "tftEva02", "tftChiren",
                     "mzMixTftRglyphV5", "mzMixTftPowerMenu18", "mzMixTftAsuka",
                     "mzMixTftSilver", "mzMixTftHalfMenu"),
                    {"MZMIX2024"}),
    **dict.fromkeys(("mmax2TftReference", "mmax2TftCardToggle", "mmax2TftCardToggle262", *MARKET), {MMAX}),
}
DIS = {
    "disStock": PROFILES, "disSpeed": PROFILES - {"MMAX110 Mk2"},
    "disVoltageStock": MIX, "disVoltageUnlock": MIX, "disRescue": {"F2z 110"},
    "nzmixPurpleStrobe": {"NZMIX"}, "mz3SpeedToggleFirmware": {"MZ3 30"},
    **dict.fromkeys(("lightingFirmware", "lightingFirmwareV12", "lightingFirmwareV13",
                     "lightingFirmwareV14", "lightingMagicV5"), {"MZMIX2024"}),
}
ALLOWED = {**DIS, **TFT, "lightingBase": {"F2z 110 Max"}}
# FirmwareEntry.family groups older kinds with their current replacement.
FAMILY = {
    "mmax2TftReference": "tftStock", "mmax2TftCardToggle": "mmax2TftCardToggle262",
    "mmax2TftMarket8_257": "mmax2TftMarket8_262",
    **dict.fromkeys(("lightingFirmware", "lightingFirmwareV12", "lightingFirmwareV13"),
                    "lightingFirmwareV14"),
}


class Source(NamedTuple):
    revision: str
    path: str
    size: int
    digest: str


def require(condition, message):
    if not condition:
        raise ValueError(message)


def file_info(obj, suffix):
    name, size, digest = obj["file"], obj["size"], obj["sha256"]
    require(re.fullmatch(r"[a-zA-Z0-9_-][a-zA-Z0-9_.-]{0,254}", name) and
            ".." not in name and name.endswith(suffix), f"unsafe or invalid filename {name!r}")
    require(type(size) is int and 0 < size <= MAX_SIZE, f"invalid size for {name}")
    require(re.fullmatch("[0-9a-f]{64}", digest), f"invalid SHA-256 for {name}")
    return name, size, digest


def source_for(entry, deltas):
    profile, kind, revision = entry["profile"], entry["kind"], entry["revision"]
    require(profile in ALLOWED.get(kind, ()), f"invalid kind/profile {kind}/{profile}")
    require(re.fullmatch("[0-9a-f]{40}", revision), "expected a full Git commit ID")
    require(type(entry["history"]) is bool and type(entry["thirdParty"]) is bool, "invalid flags")
    require((0 < len(entry["version"]) <= 32 and re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", entry["version"]) or
             (entry["version"] == "" and profile == "MMAX110 Mk2" and kind == "disStock")) and
            entry["label"].strip() and
            re.fullmatch(r"[^\x00-\x1f\x7f-\x9f]{1,180}", entry["label"]), "invalid version or label")
    name, size, digest = file_info(entry, ".bin")
    require(size > 4 and (kind not in DIS or size % 8 == 0), f"invalid container size for {name}")
    require(("plainSHA256" in entry) == (kind in DIS), f"wrong board for {kind}")
    if kind == "lightingBase":
        require(name == "F2Z_110MAX_DIS_2401_lighting_base.bin" and size == 430_156 and
                not entry["history"], "invalid lighting generator base")
    if kind in MARKET or "build" in entry:
        require(type(entry["build"]) is int and entry["build"] > 0, "invalid build number")
    folder = "Market8" if kind in MARKET else "Firmware"
    if kind in MARKET:
        require(entry["thirdParty"] and entry["version"] == MARKET[kind] and
                f"_TFT_v{MARKET[kind]}_" in name, f"invalid Market8 board for {name}")
    elif profile == MMAX and kind in TFT:
        reference = kind in {"mmax2TftReference", "mmax2TftCardToggle"}
        require(reference == (entry["version"] == "2.5.17"), f"incorrect MMAX2 version for {name}")
    if kind in DIS:
        name, size, digest = name[:-4] + ".fw", size - 4, entry["plainSHA256"]
        require(size > 0 and re.fullmatch("[0-9a-f]{64}", digest), f"invalid plaintext for {name}")
    require(("deltaBase" in entry) == (name in deltas), f"delta metadata disagrees for {name}")
    if name in deltas:
        base = deltas[name]["base"]
        name, size, digest = file_info(entry["deltaBase"], ".fw")
        require(name == base and name not in deltas, f"invalid or chained delta base {name}")
    return Source(revision, folder + "/" + name, size, digest)


def rebuild(base, patch, size):
    """Mirror FirmwareDeltas.apply's single-level copy/literal format."""
    out = bytearray()
    for part in patch.split(";"):
        copy = re.fullmatch(r"c([0-9]+),([0-9]+)", part)
        if copy:
            offset, count = map(int, copy.groups())
            require(0 < count <= size - len(out) and offset + count <= len(base), "invalid delta copy")
            out.extend(base[offset:offset + count])
        else:
            require(re.fullmatch(r"l(?:[0-9a-fA-F]{2})+", part) and
                    len(part) // 2 <= size - len(out), "invalid delta literal")
            out.extend(bytes.fromhex(part[1:]))
    require(len(out) == size, "wrong delta output length")
    return out


def read_index():
    index = json.loads((RESOURCES / "FirmwareIndex/catalog.json").read_bytes())
    deltas = json.loads((RESOURCES / "Firmware/deltas.json").read_bytes())
    entries = index["entries"]
    require(type(index["schema"]) is int and index["schema"] == 1 and
            type(index["generation"]) is int and index["generation"] > 0 and
            isinstance(entries, list) and 1 <= len(entries) <= 1024, "invalid index header")
    sources = defaultdict(list)
    pins, roles, identities, targets = {}, {}, set(), set()
    required = {(profile, "disStock") for profile in PROFILES} | {("F2z 110 Max", "lightingBase")}
    latest, versions = set(), set()
    for i, entry in enumerate(entries):
        try:
            source = source_for(entry, deltas)
            pin = source.revision, source.path
            require(pins.setdefault(pin, source) == source, f"conflicting metadata for {source.path}")
            profile, kind, digest = entry["profile"], entry["kind"], entry["sha256"]
            require(roles.setdefault(digest, kind) == kind, "same firmware assigned to different roles")
            identity = profile, kind, digest
            require(identity not in identities, f"duplicate firmware for {profile}/{kind}")
            identities.add(identity)
            version = profile, kind, entry["version"]
            require(version not in versions, f"duplicate build for firmware version {version}")
            versions.add(version)
            key = profile, FAMILY.get(kind, kind)
            required.add(key)
            if not entry["history"]:
                require(key not in latest, f"duplicate current entry for {key}")
                latest.add(key)
            if "deltaBase" in entry:
                targets.add(entry["file"][:-4] + ".fw")
            sources[source].append(entry)
        except (KeyError, TypeError, ValueError, AttributeError) as error:
            raise ValueError(f"entries[{i}] {error}") from error
    require(required == latest, f"missing current firmware for {required - latest}")
    require(targets == set(deltas), f"unreferenced delta targets {set(deltas) - targets}")
    return sources, deltas


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def read_source(source, mode, fixtures):
    if mode == "online":
        url = f"{RAW}/{source.revision}/Resources/{source.path}"
        with build_opener(NoRedirect()).open(url, timeout=30) as response:
            require(response.status == 200, f"HTTP {response.status}")
            return response.read(source.size + 1)
    path = fixtures / source.digest if mode == "fixtures" else RESOURCES / source.path
    require(path.is_file() and not path.is_symlink(), f"missing or unsafe source {path}")
    with path.open("rb") as handle:
        return handle.read(source.size + 1)


def verify(sources, deltas, mode, fixtures=None):
    def check(source):
        try:
            data = read_source(source, mode, fixtures)
            require(len(data) == source.size, f"expected {source.size} bytes, got {len(data)}")
            require(sha256(data).hexdigest() == source.digest, "source SHA-256 mismatch")
            for entry in sources[source]:
                if "deltaBase" in entry:
                    name = entry["file"][:-4] + ".fw"
                    plain = rebuild(data, deltas[name]["patch"], entry["size"] - 4)
                    require(sha256(plain).hexdigest() == entry["plainSHA256"], f"bad delta for {name}")
        except (KeyError, TypeError, ValueError, OSError, HTTPException) as error:
            raise ValueError(f"{source.path} @ {source.revision} {error}") from error

    with ThreadPoolExecutor(max_workers=4 if mode == "online" else 1) as pool:
        list(pool.map(check, sources))
    print(f"Verified {len(sources)} sources for {sum(map(len, sources.values()))} entries ({mode}).")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--online", action="store_true", help="verify all sources against pinned GitHub revisions")
    group.add_argument("--fixtures", type=Path, help="verify all sources against files named by SHA-256")
    args = parser.parse_args()
    sources, deltas = read_index()
    # Current revisions include older lighting versions and the 2.5.17 reference line.
    # A historical revision can reuse a filename with different contents.
    current = {s.revision for s, rows in sources.items() if any(not row["history"] for row in rows)}
    local = {s: rows for s, rows in sources.items() if s.revision in current}
    paths = {s.path for s in local}
    local.update((s, rows) for s, rows in sources.items()
                 if s.path not in paths and (RESOURCES / s.path).exists())
    verify(local, deltas, "local")
    if args.online or args.fixtures:
        verify(sources, deltas, "online" if args.online else "fixtures", args.fixtures)
    else:
        print(f"Metadata only for {len(sources) - len(local)} historical sources. "
              "Use --online or --fixtures to check their bytes.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError) as error:
        sys.exit(f"Firmware index verification failed: {error}")
