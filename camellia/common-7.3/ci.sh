#!/usr/bin/env bash
set -euo pipefail
export PATH="/usr/lib/llvm23/bin:$PATH"
for tool in clang ld.lld llvm-ar llvm-nm llvm-objcopy llvm-strip llvm-readelf; do
    command -v "$tool"
done
export WORK=/work JOBS=$(nproc)
export LIBCLANG_PATH=/usr/lib RUST_LIB_SRC=/usr/src/rust/library
git config --global --add safe.directory /src
git config --global http.version HTTP/1.1
here=camellia/common-7.3
for phase in prepare kernel extras mtk components; do
    echo "::group::Build $phase"
    bash "$here/build.sh" "$phase" 2>&1 | tee "$WORK/$phase.log"
    echo "::endgroup::"
done
dist=$WORK/dist
stage=$dist/modules
python3 camellia/stage_modules.py --kernel-out "$WORK/kernel" --gki-dist "$dist" --split \
    --manifest camellia/ramdisk-modules.txt --stage "$stage" --strip "$(command -v llvm-strip)"
python3 "$here/audit.py" "$stage" "$dist/Module.symvers"
test -s "$stage/camellia_aw87559.ko"
test -s "$stage/camellia_fs1815.ko"
test -s "$stage/mtk-vow.ko"
cd "$dist"
sha256sum Image kernel.config Module.symvers modules/*.ko > SHA256SUMS
