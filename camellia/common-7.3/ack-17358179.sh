#!/usr/bin/env bash
# Build external drivers only for the 4K arm64 Google CI image.
set -euo pipefail
here=camellia/common-7.3
src=$WORK/common
out=$WORK/kernel
dist=$WORK/dist
release=7.3.2-android18-0-gaf63e347589d-ab17358179-4k
commit=af63e347589d2845d9db5a2775388cdc966b2a12
mkdir -p "$out" "$dist/modules"
fetch() {
    python3 - "$1" "$2" <<'PY'
import shutil, sys, urllib.request
url = "https://ci.android.com/builds/submitted/17358179/kernel_aarch64/latest/raw/"
with urllib.request.urlopen(url + sys.argv[1], timeout=120) as r, open(sys.argv[2], "wb") as f:
    shutil.copyfileobj(r, f)
PY
    echo "$3  $2" | sha256sum -c -
}
fetch kernel_aarch64_dot_config "$dist/kernel.config" 9eff897503bb037b7cb79de2e3966fc6e582a92dddaca9f4bf3eb54d2108c331
fetch kernel_aarch64_Module.symvers "$dist/Module.symvers" c399dab910824399b13628f2b961ba1c04586909ae50e645b9910ecd5c494922
fetch system_dlkm_staging_archive.tar.gz "$WORK/sys.tgz" 6fce211e757f0d73d0c99089265a8ef8c34b52e94344d30b6f5e5ca3bdf55bf5
git init -q "$src"
git -C "$src" fetch --depth=1 https://android.googlesource.com/kernel/common "$commit"
git -C "$src" checkout --detach "$commit"
[[ $(git -C "$src" rev-parse HEAD^{tree}) == fafe137a6a86fe3424f78dab21561d7c06527205 ]]
cp "$dist/kernel.config" "$out/.config"
export MAKEFLAGS="KERNELRELEASE=$release"
build=(make -C "$src" O="$out" ARCH=arm64 LLVM=1 LLVM_IAS=1 -j"$JOBS")
"${build[@]}" olddefconfig
"$src/scripts/diffconfig" "$dist/kernel.config" "$out/.config"
if [[ ${ACK_TARGET:-drivers} == ksu ]]; then
    # Only the dedicated LKM job uses upstream KernelSU's module preparation.
    ksu=$WORK/KernelSU
    rev=fdd2012b811825045f757d6dc502707558f140f7
    git init -q "$ksu"
    git -C "$ksu" fetch --depth=1 https://github.com/tiann/KernelSU.git "$rev"
    git -C "$ksu" checkout --detach "$rev"
    [[ $(git -C "$ksu" rev-parse HEAD) == "$rev" ]]
    (
        cd "$src"
        sed -n '114,118p' "$ksu/.github/workflows/ddk-lkm.yml" > "$WORK/prepare-lkm.sh"
        [[ $(grep -c 'sed -i' "$WORK/prepare-lkm.sh") == 4 ]]
        bash -eu "$WORK/prepare-lkm.sh"
    )
    "${build[@]}" modules_prepare
    "${build[@]}" security/selinux/built-in.a
    cp "$dist/Module.symvers" "$out/"
    "${build[@]}" M="$ksu/kernel" MO="$WORK/lkm" CONFIG_KSU=m \
        KSU_GIT_VERSION_VALID=1 KSU_GIT_VERSION=2767 modules
    llvm-strip --strip-debug -o "$dist/kernelsu.ko" "$WORK/lkm/kernelsu.ko"
    [[ $(modinfo -F vermagic "$dist/kernelsu.ko") == "$release "* ]]
    llvm-nm -u "$dist/kernelsu.ko" > "$dist/imports.txt"
    cd "$dist"
    sha256sum kernelsu.ko kernel.config Module.symvers imports.txt > SHA256SUMS
    exit 0
fi
"${build[@]}" modules_prepare
grep -Fx "#define UTS_RELEASE \"$release\"" "$out/include/generated/utsrelease.h"
cp "$dist/Module.symvers" "$out/"
for path in net/wireless/cfg80211 net/rfkill/rfkill drivers/block/zram/zram mm/zsmalloc drivers/gpio/gpio-shared-proxy; do
    mkdir -p "$out/$(dirname "$path")"
    tar -xOzf "$WORK/sys.tgz" "./lib/modules/$release/kernel/$path.ko" > "$out/$path.ko"
done
for phase in extras mtk components; do
    bash "$here/build.sh" "$phase" 2>&1 | tee "$WORK/$phase.log"
done
python3 - "$out" "$dist" "$release" <<'PY'
from pathlib import Path
import shutil, subprocess, sys
from camellia.stage_modules import select_modules
out, dist = map(Path, sys.argv[1:3])
config = (out / ".config").read_text().splitlines()
modules = select_modules(out, Path("camellia/ramdisk-modules.txt"), config, split=True)
magic = set()
for module in modules:
    target = dist / "modules" / module.name
    if module.is_relative_to(out):
        if not module.read_bytes().endswith(b"~Module signature appended~\n"):
            sys.exit(f"Unsigned system module: {module}")
        shutil.copyfile(module, target)
    else:
        subprocess.run(["llvm-strip", "--strip-debug", "-o", target, module], check=True)
    magic.add(subprocess.check_output(["modinfo", "-F", "vermagic", target], text=True).strip())
if len(modules) != 276 or len(magic) != 1 or not next(iter(magic)).startswith(sys.argv[3] + " "):
    sys.exit(f"Unexpected module set: {len(modules)}, {magic}")
PY
python3 "$here/audit.py" "$dist/modules" "$dist/Module.symvers"
cp "$out/.config" "$dist/driver.config"
cd "$dist"
echo "$release" > kernel.release
sha256sum kernel.release kernel.config driver.config Module.symvers modules/*.ko > SHA256SUMS
