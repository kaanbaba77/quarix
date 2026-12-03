#!/bin/zsh
# Builds Quarix.app and installs it to ~/Applications. Usage: ./build.sh [--no-install]
set -e
cd "$(dirname "$0")"
swift build -c release --product Quarix
APP=build/Quarix.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Quarix "$APP/Contents/MacOS/Quarix"
cp Resources/Info.plist "$APP/Contents/Info.plist"
scripts/icon.sh
cp build/icon/Assets.car build/icon/AppIcon.icns "$APP/Contents/Resources/"
# hardened runtime like release builds, so anything it would break shows up in everyday use;
# the fixed designated requirement keeps privacy permissions across rebuilds
codesign --force --sign - --options runtime --entitlements Resources/Quarix.entitlements \
  --identifier io.github.kaanbaba77.quarix -r='designated => identifier "io.github.kaanbaba77.quarix"' "$APP"
echo "Built $APP"
if [[ "$1" != "--no-install" ]]; then
  pkill -x Quarix 2>/dev/null && sleep 0.5 || true
  # the app used to be called Quarry, and before that MacSearch: retire old copies so they don't fight over the shortcuts
  for old in Quarry MacSearch; do pkill -x $old 2>/dev/null && sleep 0.5 || true; rm -rf ~/Applications/$old.app; done
  mkdir -p ~/Applications
  rm -rf ~/Applications/Quarix.app
  cp -R "$APP" ~/Applications/
  open ~/Applications/Quarix.app
  echo "Installed and launched ~/Applications/Quarix.app"
fi
