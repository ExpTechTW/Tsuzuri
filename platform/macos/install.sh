#!/bin/sh
# Installs build/Tsuzuri.app into ~/Library/Input Methods and registers it with the system. Only Tsuzuri.app
# is touched, never another input method. It does not enable the input source: add it yourself in
# System Settings > Keyboard > Input Sources > Edit > + > Chinese, Traditional > Tsuzuri.
#
#   platform/macos/install.sh            # first install; refuses if Tsuzuri is already installed
#   platform/macos/install.sh --replace  # replace an installed Tsuzuri and restart its process
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
APP=$HERE/build/Tsuzuri.app
DIR="$HOME/Library/Input Methods"
DEST="$DIR/Tsuzuri.app"

[ -d "$APP" ] || { echo "build first: platform/macos/build.sh" >&2; exit 1; }
if [ -e "$DEST" ] && [ "${1:-}" != "--replace" ]; then
  echo "$DEST exists; use --replace to replace it (Tsuzuri restarts)" >&2
  exit 1
fi
mkdir -p "$DIR"
rm -rf "$DEST.new"
cp -R "$APP" "$DEST.new"
rm -rf "$DEST"
mv "$DEST.new" "$DEST"
# a running old copy keeps the old binary mapped: stop it (only the Tsuzuri process), the system relaunches it
pkill -x Tsuzuri 2>/dev/null || true
"$DEST/Contents/MacOS/Tsuzuri" --register
echo "installed $DEST"
