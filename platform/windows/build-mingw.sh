#!/bin/sh
# Cross-builds Tsuzuri.dll (x64) with mingw-w64 from macOS or Linux: the Rust engine for
# x86_64-pc-windows-gnu, then the DLL with CMake. Output: build/mingw/Tsuzuri.dll (and composer_test.exe).
#   brew install mingw-w64 cmake      # macOS
#   rustup target add x86_64-pc-windows-gnu
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
OUT=${OUT:-$HERE/build/mingw}
export CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER=${CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER:-x86_64-w64-mingw32-gcc}
(cd "$REPO" && cargo build --release --target x86_64-pc-windows-gnu -p tsuzuri-ffi)
GEN=
command -v ninja >/dev/null 2>&1 && GEN="-G Ninja"
# shellcheck disable=SC2086
cmake -S "$HERE" -B "$OUT" $GEN -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_TOOLCHAIN_FILE="$HERE/cmake/mingw-w64-x86_64.cmake" \
  -DTSUZURI_FFI_LIB="$REPO/target/x86_64-pc-windows-gnu/release/libtsuzuri_ffi.a"
cmake --build "$OUT" --parallel
echo "built $OUT/Tsuzuri.dll"
