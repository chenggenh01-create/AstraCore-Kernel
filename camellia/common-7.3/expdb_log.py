#!/usr/bin/env python3
"""Read only Camellia test04/test05 snapshots from Recovery ADB or a saved expdb."""
import argparse
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import zlib

MIB = 1 << 20
HEADER = struct.Struct("<16sIIQII")
MAGIC = b"CAM73EXPDBv1".ljust(16, b"\0")


def unpack(raw, slot):
    magic, size, crc, boot_ns, index, check = HEADER.unpack_from(raw)
    if magic != MAGIC or index != slot or not 0 < size <= 2 * MIB - 4096:
        raise ValueError("no valid Camellia header")
    if zlib.crc32(raw[:HEADER.size - 4]) != check:
        raise ValueError("bad header CRC")
    data = raw[4096:4096 + size]
    if len(data) != size or zlib.crc32(data) != crc:
        raise ValueError("bad log CRC")
    return boot_ns, data


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    source = ap.add_mutually_exclusive_group(required=True)
    source.add_argument("--adb", action="store_true")
    source.add_argument("--image", type=Path)
    ap.add_argument("--serial")
    ap.add_argument("--out", type=Path, default=Path.cwd())
    args = ap.parse_args()
    if args.adb:
        adb = [shutil.which("adb") or "adb.exe"]
        if args.serial:
            adb += ["-s", args.serial]
        cmd = adb + ["exec-out", "dd", "if=/dev/block/by-name/expdb",
                     "bs=65536", "skip=384", "count=96"]
        data = subprocess.check_output(cmd)
    else:
        with args.image.open("rb") as f:
            if f.seek(0, 2) != 40 * MIB:
                ap.error("expected a 40 MiB expdb image")
            f.seek(24 * MIB)
            data = f.read(6 * MIB)
    if len(data) < 6 * MIB:
        ap.error("short read, check Recovery ADB and expdb access")
    out = None
    versions = set()
    for slot, name in enumerate(("early", "final")):
        start = slot * 4 * MIB
        try:
            ns, payload = unpack(data[start:start + 2 * MIB], slot)
        except ValueError as exc:
            print(f"{name}: {exc}")
            continue
        if out is None:
            out = Path(tempfile.mkdtemp(prefix="camellia-expdb-", dir=args.out))
        path = out / f"{name}.log"
        path.write_bytes(payload)
        version = next((tag for tag in ("test05", "test04")
                        if f"camellia {tag}: expdb {name} snapshot".encode() in payload), "unknown")
        versions.add(version)
        if version == "test05":
            kernel, sep, android = payload.partition(b"--- cam05 Android logd ---")
            events = [line for line in kernel.splitlines() if b"cam05 " in line]
            if events:
                (out / f"{name}-tasks.log").write_bytes(b"\n".join(events) + b"\n")
            if sep:
                (out / f"{name}-logcat.log").write_bytes(android)
            if slot:
                status = [line for line in payload.splitlines() if line.startswith(b"cam05 logdr ")]
                print(status[-1].decode(errors="replace") if status else "No logdr status in snapshot")
        print(f"{path}  {version}  boottime={ns / 1e9:.3f}s  {len(payload)} bytes  CRC OK")
    if len(versions) > 1:
        print("WARNING: snapshots have different build markers, do not merge them")
    if out is None:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
