#!/bin/zsh
# Compiles Resources/AppIcon.icon (Icon Composer document) into build/icon/{Assets.car,AppIcon.icns}.
# Assets.car carries the light/dark/clear/tinted icon for macOS 26+; AppIcon.icns is the fixed icon for macOS 14–15.
# Used by build.sh and scripts/release.sh. Redraw the layers with: swift scripts/make_icon.swift Resources/AppIcon.icon/Assets
set -e
cd "$(dirname "$0")/.."
OUT=build/icon
if [[ -f $OUT/Assets.car && -z "$(find Resources/AppIcon.icon -newer $OUT/Assets.car)" ]]; then exit 0; fi
rm -rf $OUT; mkdir -p $OUT
xcrun actool Resources/AppIcon.icon --compile $OUT --platform macosx --minimum-deployment-target 14.0 \
  --app-icon AppIcon --output-partial-info-plist $OUT/partial.plist --errors --warnings >/dev/null
[[ -f $OUT/Assets.car && -f $OUT/AppIcon.icns ]] || { echo "actool didn't produce the icon"; exit 1; }
# actool's fallback stops at 256 px; render the light icon at full size for a sharp macOS 14–15 icon
ICTOOL="$(dirname "$(xcode-select -p)")/Applications/Icon Composer.app/Contents/Executables/ictool"
if [[ -x "$ICTOOL" ]]; then
  "$ICTOOL" Resources/AppIcon.icon --export-image --output-file $OUT/icon_1024.png --platform macOS --rendition Default \
    --width 1024 --height 1024 --scale 1 >/dev/null
  SET=$OUT/AppIcon.iconset; mkdir -p $SET
  for s in 16 32 128 256 512; do
    sips -z $s $s $OUT/icon_1024.png --out $SET/icon_${s}x${s}.png >/dev/null
    sips -z $((s*2)) $((s*2)) $OUT/icon_1024.png --out $SET/icon_${s}x${s}@2x.png >/dev/null
  done
  iconutil -c icns $SET -o $OUT/AppIcon.icns
fi
