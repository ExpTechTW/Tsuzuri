#!/bin/sh
# Builds platform/macos/build/Tsuzuri.app: the Rust engine as a static library, the Swift InputMethodKit shell
# (Sources + Shared), the settings app in Contents/Helpers (SettingsApp + Shared, SwiftUI), the interface
# strings (Resources/<zh-Hant|ja|en>.lproj) in both, the packed model with its facts (model-info.json, from
# `tsuzuri info`) and ad-hoc signatures. Universal (arm64 + x86_64) by
# default. Installing is a separate step (install.sh, or the package from package.sh).
#
#   platform/macos/build.sh                          # model: models/tsuzuri-v1.tsz
#   MODEL=path/to/model.tsz ARCHS=arm64 platform/macos/build.sh
#   PARITY=out/parity/<model>.json                   # parity fixture for the About page (default: by model name)
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
MODEL=${MODEL:-$ROOT/models/tsuzuri-v1.tsz}
PARITY=${PARITY:-$ROOT/out/parity/$(basename "$MODEL" .tsz).json}
ARCHS=${ARCHS:-arm64 x86_64}
export MACOSX_DEPLOYMENT_TARGET=13.0

[ -f "$MODEL" ] || { echo "no model at $MODEL: run tsuzuri pack first" >&2; exit 1; }

BUILD=$HERE/build
APP=$BUILD/Tsuzuri.app
HELPER="$APP/Contents/Helpers/Tsuzuri 設定.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$HELPER/Contents/MacOS" "$HELPER/Contents/Resources" "$BUILD/bin"
BINS=""
HBINS=""
for A in $ARCHS; do
  case $A in
    arm64) T=aarch64-apple-darwin ;;
    x86_64) T=x86_64-apple-darwin ;;
    *) echo "unknown arch $A" >&2; exit 1 ;;
  esac
  cargo build --release -p tsuzuri-ffi --target "$T" --manifest-path "$ROOT/Cargo.toml"
  xcrun swiftc -O -target "$A-apple-macos13.0" \
    -import-objc-header "$ROOT/crates/tsuzuri-ffi/include/tsuzuri.h" \
    "$HERE"/Sources/*.swift "$HERE"/Shared/*.swift \
    -L "$ROOT/target/$T/release" -ltsuzuri_ffi \
    -framework InputMethodKit -framework Cocoa -framework Carbon \
    -o "$BUILD/bin/Tsuzuri-$A"
  xcrun swiftc -O -target "$A-apple-macos13.0" \
    "$HERE"/SettingsApp/*.swift "$HERE"/Shared/*.swift \
    -framework Cocoa -framework SwiftUI \
    -o "$BUILD/bin/TsuzuriSettings-$A"
  BINS="$BINS $BUILD/bin/Tsuzuri-$A"
  HBINS="$HBINS $BUILD/bin/TsuzuriSettings-$A"
done
# shellcheck disable=SC2086
lipo -create $BINS -output "$APP/Contents/MacOS/Tsuzuri"
# shellcheck disable=SC2086
lipo -create $HBINS -output "$HELPER/Contents/MacOS/TsuzuriSettings"
cp "$HERE/Info.plist" "$APP/Contents/Info.plist"
cp "$HERE/SettingsApp/Info.plist" "$HELPER/Contents/Info.plist"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$HERE/Info.plist")
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$HELPER/Contents/Info.plist"
[ -f "$BUILD/icon.tiff" ] || xcrun swift "$HERE/make_icon.swift" "$BUILD/icon.tiff"
cp "$BUILD/icon.tiff" "$APP/Contents/Resources/icon.tiff"
# interface strings: the same tables in both; the helper also gets its name (InfoPlist.strings)
for L in "$HERE"/Resources/*.lproj; do
  N=$(basename "$L")
  cp -R "$L" "$APP/Contents/Resources/$N"
  cp -R "$L" "$HELPER/Contents/Resources/$N"
  [ -f "$HERE/SettingsApp/$N/InfoPlist.strings" ] && cp "$HERE/SettingsApp/$N/InfoPlist.strings" "$HELPER/Contents/Resources/$N/"
done
cp -c "$MODEL" "$APP/Contents/Resources/model.tsz" 2>/dev/null || cp "$MODEL" "$APP/Contents/Resources/model.tsz"
# model facts for the settings app (its About page and the left-context limit)
cargo build --release -p tsuzuri-cli --manifest-path "$ROOT/Cargo.toml"
if [ -f "$PARITY" ]; then
  "$ROOT/target/release/tsuzuri" info "$MODEL" "$PARITY" > "$APP/Contents/Resources/model-info.json"
else
  echo "no parity fixture at $PARITY: model-info.json without parity" >&2
  "$ROOT/target/release/tsuzuri" info "$MODEL" > "$APP/Contents/Resources/model-info.json"
fi
# inside out: the helper first, then the input method
codesign --force --sign - "$HELPER"
codesign --force --sign - "$APP"
echo "built $APP $VERSION ($(du -sh "$APP" | cut -f1); $(lipo -archs "$APP/Contents/MacOS/Tsuzuri")), model $(basename "$MODEL")"
