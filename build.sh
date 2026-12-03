#!/bin/zsh
# Builds Quarry.app and installs it to ~/Applications. Usage: ./build.sh [--no-install]
set -e
cd "$(dirname "$0")"
swift build -c release --product Quarry
APP=build/Quarry.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Quarry "$APP/Contents/MacOS/Quarry"
cp Resources/Info.plist "$APP/Contents/Info.plist"
scripts/icon.sh
cp build/icon/Assets.car build/icon/AppIcon.icns "$APP/Contents/Resources/"
# hardened runtime like release builds, so anything it would break shows up in everyday use;
# the fixed designated requirement keeps privacy permissions across rebuilds
codesign --force --sign - --options runtime --entitlements Resources/Quarry.entitlements \
  --identifier io.github.kaanbaba77.quarry -r='designated => identifier "io.github.kaanbaba77.quarry"' "$APP"
echo "Built $APP"
if [[ "$1" != "--no-install" ]]; then
  pkill -x Quarry 2>/dev/null && sleep 0.5 || true
  # the app used to be called MacSearch: retire the old copy so both don't fight over the shortcuts
  pkill -x MacSearch 2>/dev/null && sleep 0.5 || true
  rm -rf ~/Applications/MacSearch.app
  mkdir -p ~/Applications
  rm -rf ~/Applications/Quarry.app
  cp -R "$APP" ~/Applications/
  open ~/Applications/Quarry.app
  echo "Installed and launched ~/Applications/Quarry.app"
fi
