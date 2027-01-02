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
bash "$here/build.sh" prepare
bash "$here/ack-17358179.sh" 2>&1 | tee "$WORK/ack.log"
