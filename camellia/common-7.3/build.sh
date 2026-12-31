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
    compat_patches=("$here/firmware-load-legacy-compat.patch"
                    "$here/nl80211-legacy-station-info.patch")
    expected=()
    applied=()
    pending=()
    for compat_patch in "${compat_patches[@]}"; do
        if git -C "$common" apply --reverse --check "$compat_patch" >/dev/null 2>&1; then
            applied+=("$compat_patch")
            while IFS=$'\t' read -r added removed path; do
                expected+=(" M $path")
            done < <(git -C "$common" apply --numstat "$compat_patch")
        else
            git -C "$common" apply --check "$compat_patch"
            pending+=("$compat_patch")
        fi
    done
    actual=$(git -C "$common" status --short --untracked-files=normal)
    expected_status=$(printf '%s\n' "${expected[@]}" | LC_ALL=C sort -u)
    [[ "$actual" == "$expected_status" ]] || { echo "Unexpected changes in Common checkout" >&2; exit 1; }
    compat_index=$(mktemp)
    rm -f "$compat_index"
    if ! (
        export GIT_INDEX_FILE="$compat_index"
        git -C "$common" read-tree HEAD
        for compat_patch in "${applied[@]}"; do
            git -C "$common" apply --cached "$compat_patch"
        done
        git -C "$common" diff --quiet
    ); then
        rm -f "$compat_index"
        echo "Unexpected patch content in Common checkout" >&2
        exit 1
    fi
    rm -f "$compat_index"
    for compat_patch in "${pending[@]}"; do
        git -C "$common" apply "$compat_patch"
    done
    mkdir -p "$out"
    build=(make -C "$common" O="$out" ARCH=arm64 LLVM=1 LLVM_IAS=1 -j"$jobs")
    for tool in openssl pahole; do
        command -v "$tool" >/dev/null || { echo "Missing build tool: $tool" >&2; exit 1; }
    done
    "${build[@]}" rustavailable
    # Keep the complete boot-tested configuration; do not regenerate a reduced
    # kernel when a local toolchain cannot satisfy its Rust or module options.
    cp "$here/kernel.config" "$out/.config"
    "${build[@]}" olddefconfig
    for option in RUST RUST_INLINE_HELPERS RUST_FW_LOADER_ABSTRACTIONS \
        ANDROID_BINDER_IPC_RUST ASHMEM ASHMEM_RUST MODVERSIONS \
        MODULE_SIG MODULE_ALLOW_BTF_MISMATCH DEBUG_INFO_BTF \
        DEBUG_INFO_BTF_MODULES SCHED_CLASS_EXT; do
        grep -qx "CONFIG_$option=y" "$out/.config" || { echo "Missing $option" >&2; exit 1; }
    done
    grep -qx 'CONFIG_ANDROID_BINDER_DEVICES="binder,hwbinder,vndbinder"' "$out/.config" || {
        echo "Missing Android Binder devices" >&2; exit 1;
    }
    grep -qx 'CONFIG_LOCALVERSION="-4k"' "$out/.config" || {
        echo "Unexpected Common local version" >&2; exit 1;
    }
    "${build[@]}" Image modules
    grep -Eq '^7\.3\.1-4k-gf737500ce56a(-dirty)?$' "$out/include/config/kernel.release" || {
        echo "Unexpected Common kernel release" >&2; exit 1;
    }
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
