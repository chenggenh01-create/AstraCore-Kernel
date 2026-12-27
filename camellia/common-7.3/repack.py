#!/usr/bin/env python3
"""Replace the module set in the known Camellia #10 newc ramdisk in place in its order."""
import gzip
import sys
from pathlib import Path

from module_order import validate_stage


def entries(data):
    pos = 0
    while True:
        if data[pos:pos + 6] != b"070701":
            raise ValueError(f"expected newc at {pos}")
        size = int(data[pos + 54:pos + 62], 16)
        name_len = int(data[pos + 94:pos + 102], 16)
        name = data[pos + 110:pos + 109 + name_len].decode()
        start = (pos + 110 + name_len + 3) & ~3
        end = (start + size + 3) & ~3
        if end > len(data) or not name_len:
            raise ValueError("truncated cpio")
        yield name, data[pos:start], data[start:start + size], data[pos:end]
        pos = end
        if name == "TRAILER!!!":
            if data[pos:].strip(b"\0"):
                raise ValueError("unexpected second archive")
            return


def replace(source, stage, destination):
    validate_stage(stage)
    old = set((Path(__file__).parents[1] / "ramdisk-modules.txt").read_text().split())
    expected = old - {"timer-mediatek.ko"}
    proxy = "gpio-shared-proxy.ko"
    if (stage / proxy).is_file():
        expected.add(proxy)
    if {p.name for p in stage.glob("*.ko")} != expected:
        raise ValueError("unexpected staged module set")
    metadata = {"modules.load", "modules.load.recovery", "modules.dep", "modules.alias",
                "modules.softdep", "modules.options"}
    pending = old | metadata
    firmware = False
    with gzip.GzipFile(str(destination), "wb", compresslevel=9, mtime=0) as out:
        for name, head, content, raw in entries(gzip.decompress(source.read_bytes())):
            if name == "lib/firmware/focaltech_ts_fw_tianma.bin":
                firmware = bool(content)
            if not name.startswith("lib/modules/"):
                if name.endswith(".ko"):
                    raise ValueError(f"unexpected module {name}")
                out.write(raw)
                continue
            key = name.removeprefix("lib/modules/")
            if key not in pending:
                raise ValueError(f"unexpected or duplicate {name}")
            pending.remove(key)
            if key == "timer-mediatek.ko":
                if proxy not in expected:
                    continue
                # Reuse the removed timer record's inode and permissions.
                key = proxy
                path = f"lib/modules/{key}".encode() + b"\0"
                head = head[:94] + f"{len(path):08x}".encode() + head[102:110] + path
                head += b"\0" * (-len(head) % 4)
            if key == "modules.load.recovery":
                key = "modules.load"
            if key != "modules.options":
                content = (stage / key).read_bytes()
            out.write(head[:54] + f"{len(content):08x}".encode() + head[62:])
            out.write(content)
            out.write(b"\0" * (-len(content) % 4))
    if pending or not firmware:
        raise ValueError(f"incomplete #10 base, missing {pending}, firmware={firmware}")


if __name__ == "__main__":
    replace(*map(Path, sys.argv[1:]))
