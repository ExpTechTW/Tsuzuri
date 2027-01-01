#!/bin/sh
# Builds and runs the UI harness (platform/macos/build/harness/): the input method's sources as a plain
# executable that starts no IMKServer, so it can run next to an installed Tsuzuri. Host architecture only.
#
#   platform/macos/harness.sh render [dir]     candidate window PNGs (default out/ui), plus the settings app's pages
#   platform/macos/harness.sh flow             candidate key flows against the real model
#   platform/macos/harness.sh list KEYS...     the sentence candidates for each key string, and where the raw entry is
#   ROWS=rows.jsonl platform/macos/harness.sh memtest [n]
#                                              phys_footprint: AppKit only (as the input method) and with the
#                                              SwiftUI settings pages in the same process, and the settings app alone.
#                                              ROWS is a JSON-lines file of {"ctx", "keys"} rows to type (required)
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
MODEL=${MODEL:-$ROOT/models/tsuzuri-v1.tsz}
OUT=$HERE/build/harness
ARCH=$(uname -m)
case $ARCH in
  arm64) T=aarch64-apple-darwin ;;
  x86_64) T=x86_64-apple-darwin ;;
  *) echo "unknown arch $ARCH" >&2; exit 1 ;;
esac
export MACOSX_DEPLOYMENT_TARGET=13.0
# the interface strings (the harness has no bundle of its own)
export TSUZURI_RESOURCES=$HERE/Resources
mkdir -p "$OUT"
cargo build --release -p tsuzuri-ffi --target "$T" --manifest-path "$ROOT/Cargo.toml"
IME="$HERE/Sources/Engine.swift $HERE/Sources/KeyMap.swift $HERE/Sources/Composer.swift $HERE/Sources/CandidatePanel.swift $HERE/Sources/InputController.swift"
SETTINGS="$HERE/SettingsApp/SettingsView.swift $HERE/SettingsApp/SettingsWindow.swift $HERE/SettingsApp/ModelInfo.swift"
# shellcheck disable=SC2086
xcrun swiftc -O -target "$ARCH-apple-macos13.0" -import-objc-header "$ROOT/crates/tsuzuri-ffi/include/tsuzuri.h" \
  $IME "$HERE"/Shared/*.swift "$HERE/Harness/main.swift" -L "$ROOT/target/$T/release" -ltsuzuri_ffi \
  -framework InputMethodKit -framework Cocoa -framework Carbon -o "$OUT/harness"
# shellcheck disable=SC2086
xcrun swiftc -O -D WITH_SWIFTUI -target "$ARCH-apple-macos13.0" -import-objc-header "$ROOT/crates/tsuzuri-ffi/include/tsuzuri.h" \
  $IME $SETTINGS "$HERE"/Shared/*.swift "$HERE/Harness/main.swift" -L "$ROOT/target/$T/release" -ltsuzuri_ffi \
  -framework InputMethodKit -framework Cocoa -framework Carbon -framework SwiftUI -o "$OUT/harness-swiftui"

SETTINGS_APP="$HERE/build/Tsuzuri.app/Contents/Helpers/Tsuzuri 設定.app/Contents/MacOS/TsuzuriSettings"
case ${1:-flow} in
  render)
    DIR=${2:-$ROOT/out/ui}
    "$OUT/harness" render "$DIR" "$MODEL"
    if [ -x "$SETTINGS_APP" ]; then "$SETTINGS_APP" --render-ui "$DIR"; else echo "build.sh first for the settings pages" >&2; fi ;;
  flow)
    "$OUT/harness" flow "$MODEL" ;;
  list)
    shift
    "$OUT/harness" list "$MODEL" "$@" ;;
  memtest)
    ROWS=${ROWS:?"memtest needs ROWS=<rows.jsonl> (JSON lines with ctx and keys)"}
    N=${2:-200}
    "$OUT/harness" memtest "$MODEL" "$ROWS" "$N"
    "$OUT/harness-swiftui" memtest "$MODEL" "$ROWS" "$N"
    if [ -x "$SETTINGS_APP" ]; then "$SETTINGS_APP" --memtest; fi ;;
  *) echo "usage: harness.sh render [dir] | flow | list KEYS... | ROWS=rows.jsonl harness.sh memtest [n]" >&2; exit 2 ;;
esac
