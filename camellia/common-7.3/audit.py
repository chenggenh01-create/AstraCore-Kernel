#!/usr/bin/env python3
"""Check extended module versions using the actual staged arm64 ELF files."""
import struct
import sys
from pathlib import Path

from elftools.elf.elffile import ELFFile


def read_module(path):
    with path.open("rb") as stream:
        elf = ELFFile(stream)
        if elf["e_machine"] != "EM_AARCH64" or not elf.little_endian:
            raise ValueError(f"{path}: expected little-endian arm64")

        def section(name):
            sec = elf.get_section_by_name(name)
            if sec is None:
                raise ValueError(f"{path}: missing {name}")
            return sec.data()

        names = section("__version_ext_names").rstrip(b"\0").decode().split("\0")
        crcs = [n for n, in struct.iter_unpack("<I", section("__version_ext_crcs"))]
        imports = dict(zip(names, crcs, strict=True))
        if "module_layout" not in imports or len(imports) != len(names):
            raise ValueError(f"{path}: invalid extended version table")
        exports = {}
        required = set()
        for sym in elf.get_section_by_name(".symtab").iter_symbols():
            if sym["st_shndx"] == "SHN_UNDEF" and sym["st_info"]["bind"] == "STB_GLOBAL":
                required.add(sym.name)
            if sym.name.startswith("__crc_") and isinstance(sym["st_shndx"], int):
                sec = elf.get_section(sym["st_shndx"])
                if sec.name == "__kcrctab":
                    exports[sym.name[6:]] = struct.unpack_from("<I", sec.data(), sym["st_value"])[0]
        if required - imports.keys():
            raise ValueError(f"{path}: unversioned imports {sorted(required - imports.keys())}")
        return imports, exports


def audit(stage, symvers):
    providers = {}
    common = {}
    for line in symvers.read_text().splitlines():
        crc, name, owner, *_ = line.split()
        common[name] = int(crc, 16)
        if owner == "vmlinux":
            providers[name] = (common[name], owner)
    modules = {}
    for path in sorted(stage.glob("*.ko")):
        modules[path.name], exports = read_module(path)
        for name, crc in exports.items():
            if name in providers:
                raise ValueError(f"{path.name}: duplicate provider for {name}")
            if name in common and common[name] != crc:
                raise ValueError(f"{path.name}: {name} differs from common Module.symvers")
            providers[name] = (crc, path.name)
    if not modules:
        raise ValueError("no staged modules")
    errors = []
    for module, imports in modules.items():
        for name, expected in imports.items():
            if name not in providers:
                errors.append(f"{module}: missing provider for {name}")
            elif providers[name][0] != expected:
                actual, owner = providers[name]
                errors.append(f"{module}: {name} wants {expected:#x}, {owner} exports {actual:#x}")
    if errors:
        raise ValueError("\n".join(errors))
    print(f"Verified {sum(map(len, modules.values()))} imports in {len(modules)} modules")


if __name__ == "__main__":
    audit(Path(sys.argv[1]), Path(sys.argv[2]))
