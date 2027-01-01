#!/bin/sh
# Builds the installer package platform/macos/build/Tsuzuri-<version>.pkg from build/Tsuzuri.app (run build.sh
# first). The package installs for the current user only (~/Library/Input Methods, no administrator password),
# replaces an older Tsuzuri, and registers the input source (pkg/scripts/postinstall). It is not signed with a
# Developer ID: on another Mac, open it with right-click > Open (or System Settings > Privacy & Security).
# The installer's welcome and conclusion pages are in pkg/resources/<lang>.lproj (zh-Hant, ja, en); the copies at
# the top level (English) are for other system languages.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
BUILD=$HERE/build
APP=$BUILD/Tsuzuri.app
ID=tw.exptech.inputmethod.Tsuzuri
[ -d "$APP" ] || { echo "build first: platform/macos/build.sh" >&2; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")

WORK=$BUILD/pkgwork
rm -rf "$WORK"
mkdir -p "$WORK/root"
cp -R "$APP" "$WORK/root/"
# drop removable extended attributes; com.apple.provenance stays, pkgbuild stores it as ._ entries and Installer
# turns them back into attributes (the installed bundle has no ._ files and a valid signature)
xattr -cr "$WORK/root" 2>/dev/null || true
codesign --verify --strict "$WORK/root/Tsuzuri.app"
# Installer would otherwise "relocate" the update into any other copy with the same bundle id it finds
# (such as build/Tsuzuri.app): pin the location.
pkgbuild --analyze --root "$WORK/root" "$WORK/component.plist" >/dev/null
/usr/libexec/PlistBuddy -c "Delete :0:BundleIsRelocatable" "$WORK/component.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :0:BundleIsRelocatable bool false" "$WORK/component.plist"
pkgbuild --root "$WORK/root" --component-plist "$WORK/component.plist" --identifier "$ID" --version "$VERSION" \
  --install-location "/Library/Input Methods" --scripts "$HERE/pkg/scripts" "$WORK/Tsuzuri-component.pkg" >/dev/null

cat > "$WORK/distribution.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>Tsuzuri 綴</title>
    <welcome file="welcome.html" mime-type="text/html"/>
    <conclusion file="conclusion.html" mime-type="text/html"/>
    <domains enable_anywhere="false" enable_currentUserHome="true" enable_localSystem="false"/>
    <options customize="never" require-scripts="false" hostArchitectures="arm64,x86_64"/>
    <allowed-os-versions><os-version min="13.0"/></allowed-os-versions>
    <choices-outline><line choice="$ID"/></choices-outline>
    <choice id="$ID" visible="false"><pkg-ref id="$ID"/></choice>
    <pkg-ref id="$ID" version="$VERSION" onConclusion="none">Tsuzuri-component.pkg</pkg-ref>
</installer-gui-script>
XML
OUT=$BUILD/Tsuzuri-$VERSION.pkg
productbuild --distribution "$WORK/distribution.xml" --resources "$HERE/pkg/resources" --package-path "$WORK" "$OUT" >/dev/null
rm -rf "$WORK"
echo "built $OUT ($(du -h "$OUT" | cut -f1))"
