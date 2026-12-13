#!/usr/bin/env python3
"""Select Camellia modules from the current Kbuild module orders."""
import argparse
import mmap
import json
import filecmp
from pathlib import Path
import subprocess

EXTERNAL_BUILDS = (
    "kernel_device_modules-6.6",
    "vendor/mediatek/kernel_modules/gpu",
    "vendor/mediatek/kernel_modules/connectivity/common",
    "vendor/mediatek/kernel_modules/connectivity/wlan/adaptor/build/connac1x",
    "vendor/mediatek/kernel_modules/connectivity/wlan/core/gen4m",
    "vendor/mediatek/kernel_modules/connectivity/bt/mt66xx/wmt",
    "vendor/mediatek/kernel_modules/connectivity/gps/gps_stp",
    "vendor/mediatek/kernel_modules/connectivity/fmradio/Build/mt6631_6635",
)


def target_config(kernel_out, dist, release):
    if not dist:
        return (kernel_out / ".config").read_text().splitlines()
    config = (dist / "kernel.config").read_text().splitlines()
    if not release.startswith("7.3.") or "CONFIG_ARM64=y" not in config:
        raise ValueError("expected arm64 common 7.3")
    for name in ("Module.symvers", "System.map"):
        if not (dist / name).stat().st_size:
            raise ValueError(f"empty {name}")
    with (dist / "Image").open("rb") as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as image:
        if image[56:60] != b"ARM\x64" or image.find(f"Linux version {release} ".encode()) < 0:
            raise ValueError(f"arm64 Image does not match module build release {release}")
    return config


def select_modules(kernel_out, manifest, config, split=False):
    kernel_out = kernel_out.resolve()
    by_name = {}
    if split:
        layout = json.loads((Path(__file__).parent / "common-7.3/modules.json").read_text())
        vendor = kernel_out.parent / "vendor"
        for name, (rel, target) in layout.items():
            if not rel:
                base = kernel_out if name in {"zram.ko", "zsmalloc.ko", "cfg80211.ko", "rfkill.ko"} else vendor / "extras-out"
            elif rel == EXTERNAL_BUILDS[0]:
                base = vendor / "mtk-out"
            else:
                base = vendor / "components" / rel
            module = (base / target).resolve()
            if not module.is_relative_to(base) or module.name != name:
                raise ValueError(f"invalid module path for {name}: {module}")
            by_name[name] = {module}
    else:
        for build in (kernel_out, *(kernel_out / name for name in EXTERNAL_BUILDS)):
            order = build / "modules.order"
            if not order.is_file():
                raise ValueError(f"missing current module order: {order}")
            for line in order.read_text().splitlines():
                if not line.strip():
                    continue
                # 7.3 lists composite .o files; older Kbuild listed .ko files.
                entry = Path(line.strip()).with_suffix(".ko")
                module = (build / entry).resolve()
                if not module.is_relative_to(kernel_out):
                    raise ValueError(f"module escapes the build output: {module}")
                by_name.setdefault(module.name, set()).add(module)
    selected = []
    names = [line.strip() for line in manifest.read_text().splitlines()
             if line.strip() and not line.lstrip().startswith("#")]
    if len(names) != len(set(names)):
        raise ValueError("duplicate module name in the Camellia manifest")
    # Common registers the same MT6765 systimer at early boot via TIMER_OF_DECLARE.
    if "CONFIG_MTK_TIMER=y" in config and "timer-mediatek.ko" in names:
        names.remove("timer-mediatek.ko")
    if split and "CONFIG_GPIO_SHARED_PROXY=m" in config:
        proxy = "gpio-shared-proxy.ko"
        by_name[proxy] = {kernel_out / "drivers/gpio" / proxy}
        names.append(proxy)
    for name in names:
        if Path(name).name != name or not name.endswith(".ko"):
            raise ValueError(f"invalid module name: {name}")
        candidates = by_name.get(name, set())
        if len(candidates) != 1:
            raise ValueError(f"{name}: expected one current provider, found "
                             f"{len(candidates)}: {sorted(map(str, candidates))}")
        module = candidates.pop()
        if not module.is_file():
            raise ValueError(f"module was selected but not built: {module}")
        selected.append(module)
    return selected


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kernel-out", type=Path, required=True)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--stage", type=Path)
    parser.add_argument("--strip", type=Path)
    parser.add_argument("--gki-dist", type=Path,
                        help="matching Google arm64 Image, kernel.config, System.map and Module.symvers")
    parser.add_argument("--split", action="store_true", help="use common-7.3 vendor output layout")
    args = parser.parse_args()
    if bool(args.stage) != bool(args.strip):
        parser.error("--stage and --strip must be supplied together")
    try:
        release = (args.kernel_out / "include/config/kernel.release").read_text().strip()
        config = target_config(args.kernel_out, args.gki_dist, release)
        if args.split:
            if not args.gki_dist:
                raise ValueError("--split requires --gki-dist")
            for name, source in (("Image", "arch/arm64/boot/Image"), ("kernel.config", ".config"),
                                 ("Module.symvers", "Module.symvers"), ("System.map", "System.map")):
                if not filecmp.cmp(args.gki_dist / name, args.kernel_out / source, shallow=False):
                    raise ValueError(f"{name} differs from kernel output")
            for opt in ("RUST", "ANDROID_BINDER_IPC_RUST", "DEBUG_INFO_BTF"):
                if f"CONFIG_{opt}=y" not in config:
                    raise ValueError(f"missing CONFIG_{opt}")
        modules = select_modules(args.kernel_out, args.manifest, config, args.split)
        reference_vermagic = None
        for module in modules:
            vermagic = subprocess.check_output(
                ["modinfo", "-F", "vermagic", str(module)], text=True).rstrip("\n")
            if not vermagic.startswith(release + " "):
                raise ValueError(f"{module}: vermagic does not match {release}")
            if reference_vermagic is None:
                reference_vermagic = vermagic
            elif vermagic != reference_vermagic:
                raise ValueError(f"{module}: vermagic differs from other Camellia modules")
        if args.stage:
            args.stage.mkdir(parents=True, exist_ok=True)
            for module in modules:
                subprocess.run([str(args.strip), "--strip-debug", "-o",
                                str(args.stage / module.name), str(module)], check=True)
        print(f"Verified {len(modules)} current Camellia modules")
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        parser.exit(1, f"{exc}\n")


if __name__ == "__main__":
    main()
