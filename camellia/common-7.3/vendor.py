#!/usr/bin/env python3
"""Build selected external modules against an unmodified common output tree."""

import json
import os
import shutil
import subprocess as sp
import sys
from pathlib import Path

from board_data import board_flags

phase, common, work, jobs = sys.argv[1:]
here = Path(__file__).resolve().parent
repo = here.parents[1]
src = Path(common).resolve()
out = Path(work) / "kernel"
v = Path(work) / "vendor"
v.mkdir(exist_ok=True)
area = v
dm = "kernel_device_modules-6.6"
vendor = repo / dm
manifest = json.loads((here / "modules.json").read_text())
cfg = here / "mtk.h"
if not (out / "Module.symvers").is_file():
    sys.exit("Run build.sh kernel first")
if (
    "trace_android_vh_gzvm_vcpu_exit_reason("
    in (repo / "drivers/virt/geniezone/gzvm_vcpu.c").read_text()
):
    sys.exit("Run build.sh prepare in the port checkout first")

if phase == "extras":
    stage = v / "external"
    stage.mkdir(exist_ok=True)
    extra = {
        "drivers/iio/buffer": ["IIO_KFIFO_BUF", "IIO_TRIGGERED_BUFFER"],
        "drivers/media/v4l2-core": ["V4L2_FLASH_LED_CLASS"],
        "drivers/gpu/drm": ["DRM_GEM_DMA_HELPER"],
        "drivers/gpu/drm/display": ["DRM_DISPLAY_HELPER"],
        "drivers/usb/phy": ["NOP_USB_XCEIV"],
        "drivers/power/reset": ["SYSCON_REBOOT_MODE", "REBOOT_MODE"],
        "drivers/perf": ["ARM_DSU_PMU"],
    }
    custom = [k for ls in extra.values() for k in ls] + ["MTK_GZVM"]
    for name in ["arch/arm64/geniezone", "drivers/virt/geniezone"]:
        if not (stage / name).exists():
            shutil.copytree(repo / name, stage / name)
    for name in [
        "linux/soc/mediatek/gzvm_drv.h",
        "trace/events/geniezone.h",
        "uapi/linux/gzvm.h",
    ]:
        p = stage / "include" / name
        if not p.exists():
            p.parent.mkdir(exist_ok=True, parents=True)
            shutil.copy(repo / "include" / name, p)
    mk = stage / "arch/arm64/geniezone/Makefile"
    txt = mk.read_text()
    if "$(srctree)" in txt:
        mk.write_text(txt.replace("$(srctree)", str(stage)))
    for sub in extra:
        base = stage / sub
        base.mkdir(parents=True, exist_ok=True)
        for f in (src / sub).iterdir():
            if f.is_file() and not (base / f.name).exists():
                (base / f.name).symlink_to(f)

    def update(p, data):
        if not p.exists() or p.read_text() != data:
            p.write_text(data)

    update(
        stage / "Kbuild",
        "subdir-ccflags-y += -I$(src)/include -I$(src)/include/uapi\n"
        + "".join(
            "obj-m += " + x + "/\n"
            for x in [
                "arch/arm64/geniezone",
                *[k for k in extra if k != "drivers/gpu/drm/display"],
            ]
        ),
    )
    targets = [
        p
        for n, (r, p) in manifest.items()
        if not r and n not in ["zram.ko", "zsmalloc.ko", "cfg80211.ko", "rfkill.ko"]
    ]
    args = [
        "make",
        "-C",
        src,
        "O=" + str(out),
        "ARCH=arm64",
        "LLVM=1",
        "M=" + str(stage),
        "MO=" + str(v / "extras-out"),
        "-j" + jobs,
        "-k",
        *["CONFIG_" + k + "=m" for k in custom],
        "KCFLAGS=" + " ".join("-DCONFIG_" + k + "_MODULE=1" for k in custom),
    ]
    sp.run(args + targets, check=True)
    sys.exit(0)
os.environ["MAKEFILES"] = str(here / "mtk.mk")
if phase == "mtk":
    dest = v / "mtk-out"
    dest.mkdir(exist_ok=True)
    args = [
        "make",
        "-C",
        src,
        "O=" + str(out),
        "ARCH=arm64",
        "LLVM=1",
        "M=" + str(vendor),
        "MO=" + str(dest),
        "DEVICE_MODULES_REL_DIR=" + dm,
        "DEVICE_MODULES_PATH=" + str(vendor),
        "DEVCIE_MODULES_INCLUDE=-I" + str(vendor / "include"),
        "KCFLAGS=-include " + str(cfg),
        "-j" + jobs,
        "-k",
        "KBUILD_EXTRA_SYMBOLS=" + str(v / "extras-out/Module.symvers"),
    ]
    targets = [
        p for n, (r, p) in manifest.items() if r == dm and n != "timer-mediatek.ko"
    ]
    sp.run(args + board_flags(v) + targets, check=True)
    sys.exit(0)


def build_one(n, rel, p):
    dest = v / "components" / rel
    dest.mkdir(exist_ok=True, parents=True)
    args = [
        "make",
        "-C",
        src,
        "O=" + str(out),
        "ARCH=arm64",
        "LLVM=1",
        "M=" + str(repo / rel),
        "MO=" + str(dest),
        "DEVICE_MODULES_REL_DIR=" + dm,
        "DEVICE_MODULES_PATH=" + str(vendor),
        "DEVCIE_MODULES_INCLUDE=-I" + str(vendor / "include"),
        "-j" + jobs,
        "-k",
    ]
    if rel.endswith("/connectivity/common"):
        args += board_flags(v)
    opt = "-include " + str(cfg)
    if rel.endswith("/gpu"):
        opt += " -Wno-error=missing-prototypes -Wno-error=missing-declarations"
        args += [
            "BUILD_RULE=OOT",
            "CONFIG_MALI_MEMORY_GROUP_MANAGER=y",
            "CONFIG_MALI_PROTECTED_MEMORY_ALLOCATOR=y",
            "CONFIG_DMA_SHARED_BUFFER_TEST_EXPORTER=y",
        ]
    else:
        args += ["TOP=" + str(repo)]
        opt += " -Wno-missing-prototypes -Wno-missing-declarations"
    if "/wlan/core/" in rel:
        args += ["MODULE_NAME=wlan_drv_gen4m_6833", "SEGMENT=SP"]
    if rel.endswith("/gps/gps_stp"):
        args += ["MODULE_NAME=gps_drv", "CONFIG_MTK_GPS_SUPPORT=y"]
    if "/bt/" in rel:
        args += ["BT_Drv=connac1x", "BT_PLATFORM=connac1x", "LOG_TAG=[BT_Drv][wmt]"]
    if "/fmradio/" in rel:
        opt += " -DMT6631_FM"
    args += ["KCFLAGS=" + opt]
    syms = [v / "mtk-out/Module.symvers", v / "extras-out/Module.symvers"]
    if "/connectivity/" in rel and not rel.endswith("/common"):
        syms.append(v / "components" / manifest["wmt_drv.ko"][0] / "Module.symvers")
    if "/wlan/core/" in rel:
        syms.append(
            v / "components" / manifest["wmt_chrdev_wifi.ko"][0] / "Module.symvers"
        )
    args += ["KBUILD_EXTRA_SYMBOLS=" + " ".join(map(str, syms))]
    log = area / (n + ".log")
    with log.open("w") as f:
        result = sp.run(
            ["nice", "-n", "6"] + args + [p], stdout=f, stderr=sp.STDOUT, check=False
        )
    print(n, result.returncode, flush=True)
    result.check_returncode()


for n, (rel, p) in manifest.items():
    if rel and rel != dm:
        build_one(n, rel, p)
