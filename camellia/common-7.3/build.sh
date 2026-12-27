#!/usr/bin/env bash
# Build the official common tree separately from Camellia vendor sources.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
work=${WORK:-"$repo/../camellia-common-out"}
mkdir -p "$work"
work=$(cd "$work" && pwd)
common=${COMMON:-"$work/common"}
out="$work/kernel"
jobs=${JOBS:-$(nproc)}
commit=f737500ce56abe03552e81a470e40e78f905e98f
export LOCALVERSION=
case ${1:-kernel} in
kernel)
    if [[ ! -e "$common" ]]; then
        git init -q "$common"
    fi
    if ! git -C "$common" rev-parse --verify HEAD >/dev/null 2>&1; then
        git -C "$common" fetch --depth=1 https://android.googlesource.com/kernel/common "$commit"
        git -C "$common" checkout --detach "$commit"
    fi
    [[ $(git -C "$common" rev-parse HEAD) == "$commit" ]] || { echo "Wrong common commit" >&2; exit 1; }
    [[ $(git -C "$common" rev-parse HEAD^{tree}) == 31823f80c92122a54373b2c0bb6eef1cbe56fa90 ]] || exit 1
    compat_patch="$here/firmware-load-legacy-compat.patch"
    if git -C "$common" apply --reverse --check "$compat_patch" >/dev/null 2>&1; then
        expected=$' M security/selinux/hooks.c\n M security/selinux/include/security.h\n M security/selinux/ss/services.c'
        actual=$(git -C "$common" status --short --untracked-files=normal)
        [[ "$actual" == "$expected" ]] || { echo "Unexpected changes in Common checkout" >&2; exit 1; }
    else
        [[ -z $(git -C "$common" status --porcelain) ]] || { echo "Use a clean common checkout" >&2; exit 1; }
        git -C "$common" apply --check "$compat_patch"
        git -C "$common" apply "$compat_patch"
    fi
    mkdir -p "$out"
    build=(make -C "$common" O="$out" ARCH=arm64 LLVM=1 LLVM_IAS=1 -j"$jobs")
    "${build[@]}" rustavailable
    "${build[@]}" gki_defconfig
    for option in RUST ANDROID_BINDER_IPC_RUST DEBUG_INFO_BTF; do
        grep -qx "CONFIG_$option=y" "$out/.config" || { echo "Missing $option" >&2; exit 1; }
    done
    "${build[@]}" Image modules
    mkdir -p "$work/dist"
    cp "$out"/{arch/arm64/boot/Image,System.map,Module.symvers,include/config/kernel.release,modules.builtin,modules.order} "$work/dist/"
    cp "$out/.config" "$work/dist/kernel.config"
    ;;
prepare)
    cd "$repo"
    patches=("$here/../common-7.3-modules.diff" "$here/gpu-common.diff" "$here/boot-dependencies.diff")
    if ! git apply --reverse --check "${patches[@]}" 2>/dev/null; then
        git apply --check "${patches[@]}"
        git apply "${patches[@]}"
    fi
    ;;
extras|mtk|components)
    python3 "$here/vendor.py" "$1" "$common" "$work" "$jobs"
    ;;
boot)
    OUT="$work" GKI_DIST="$work/dist" COMMON_SPLIT=1 CLANG_BIN="${CLANG_BIN:-$(dirname "$(command -v llvm-strip)")}" bash "$here/../mkboot.sh"
    ;;
*)
    echo "Usage: $0 {kernel|prepare|extras|mtk|components|boot}" >&2
    exit 2
esac
