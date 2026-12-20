"""Package the two verified Camellia board configuration files for an opt-in build."""
import hashlib
import os
from pathlib import Path


def board_flags(output):
    directory = os.getenv("CAMELLIA_BOARD_DATA")
    if not directory:
        return []
    files = [
        ("WMT_SOC.cfg", "4ae294ef9c1af3a7ab3dfbb2a17c6ec48a14d55938232ec80d22963693b0d7cd", "common_main/core/wmt_conf", "wmt"),
        ("fs1815.fsm", "e282094a1365495ff1a0247fcce0f608c7df5c5efc7c5d4fcc1ddc1a4e578766", "fsm_i2c", "fs1815"),
    ]
    flags = []
    for name, digest, obj, label in files:
        data = (Path(directory) / name).read_bytes()
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError(f"Unexpected Camellia board data: {name}")
        header = output / f"camellia_{label}.h"
        encoded = ", ".join(f"0x{byte:02x}" for byte in data)
        text = (
            f"#define CAMELLIA_{label.upper()}_CONFIG 1\n"
            f"static const unsigned char camellia_{label}[] = {{ {encoded} }};\n"
        )
        if not header.exists() or header.read_text() != text:
            header.write_text(text)
        flags.append(f"CFLAGS_{obj}.o=-include {header}")
    return flags
