#!/bin/zsh
# Builds a release: a universal (Intel + Apple Silicon) app, signed and hardened, packed into dist/<Name>-<version>.dmg,
# and (with a Developer ID certificate) notarized by Apple. See RELEASING.md.
#
#   scripts/release.sh 1.0.0
#
# Settings (environment variables, all optional):
#   APP_NAME        the name people see (default: Quarix); also names the .app and the .dmg
#   BUNDLE_ID       app identifier, e.g. io.github.yourname.appname (default: the one in Resources/Info.plist)
#   SIGN_IDENTITY   "Developer ID Application: Your Name (TEAMID)" (default: the first one in your keychain)
#   NOTARY_PROFILE  notarytool keychain profile (default: quarix-notary)
#   UPDATE_REPO     GitHub "owner/repo" the app checks for new versions (default: none, update checks off)
#   SUPPORT_URL     sponsor / donation page, shown as "Support …" in the menu (default: none)
#
# Without a Developer ID certificate it builds an unsigned *preview* DMG. That can be published as a GitHub
# pre-release: people open it once via System Settings › Privacy & Security › Open Anyway (the notes file says how).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=${1:-}
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo "usage: scripts/release.sh <version>   e.g. scripts/release.sh 1.0.0"; exit 1; }
PLIST=Resources/Info.plist
PB=/usr/libexec/PlistBuddy
APP_NAME=${APP_NAME:-Quarix}
BUNDLE_ID=${BUNDLE_ID:-$($PB -c "Print :CFBundleIdentifier" $PLIST)}
NOTARY_PROFILE=${NOTARY_PROFILE:-quarix-notary}
UPDATE_REPO=${UPDATE_REPO:-}
SUPPORT_URL=${SUPPORT_URL:-}
IDENTITY=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}
BUILD_NUMBER=$(git rev-list --count HEAD 2>/dev/null || echo 1)
APP="dist/$APP_NAME.app"
DMG="dist/${APP_NAME// /-}-$VERSION.dmg"

step() { print -P "\n%F{blue}▸ $1%f" }
warn() { print -P "%F{yellow}! $1%f" }

if [[ -n "$(git status --porcelain 2>/dev/null)" ]]; then warn "There are uncommitted changes; the release will include them."; fi
if [[ -z "$IDENTITY" ]]; then
  warn "No 'Developer ID Application' certificate: building an unsigned preview."
  warn "It can go out as a GitHub pre-release; people open it once via Privacy & Security › Open Anyway."
fi

step "Building $APP_NAME $VERSION (build $BUILD_NUMBER) for Intel and Apple Silicon"
swift build -c release --arch arm64 --arch x86_64 --product Quarix 2>&1 | grep -E "error:|Build complete" | grep -v "warning:" || true
BIN="$(swift build -c release --arch arm64 --arch x86_64 --product Quarix --show-bin-path)/Quarix"
[[ -x "$BIN" ]] || { echo "build failed"; exit 1; }
lipo -archs "$BIN"

step "Assembling $APP"
rm -rf dist; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Quarix"
cp $PLIST "$APP/Contents/Info.plist"
scripts/icon.sh
cp build/icon/Assets.car build/icon/AppIcon.icns "$APP/Contents/Resources/"
IPL="$APP/Contents/Info.plist"
$PB -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD_NUMBER" -c "Set :CFBundleIdentifier $BUNDLE_ID" "$IPL"
if [[ "$APP_NAME" != "Quarix" ]]; then
  # the visible name, including the wording of the permission prompts
  $PB -c "Set :CFBundleName $APP_NAME" -c "Set :CFBundleDisplayName $APP_NAME" "$IPL"
  for key in $(plutil -convert xml1 -o - "$IPL" | sed -n 's/.*<key>\(NS[A-Za-z]*UsageDescription\)<\/key>.*/\1/p'); do
    text=$($PB -c "Print :$key" "$IPL")
    $PB -c "Set :$key ${text//Quarix/$APP_NAME}" "$IPL"
  done
fi
for key in MSUpdateRepo MSSupportURL; do $PB -c "Delete :$key" "$IPL" 2>/dev/null || true; done
if [[ -n "$UPDATE_REPO" ]]; then $PB -c "Add :MSUpdateRepo string $UPDATE_REPO" "$IPL"; fi
if [[ -n "$SUPPORT_URL" ]]; then $PB -c "Add :MSSupportURL string $SUPPORT_URL" "$IPL"; fi

step "Signing (hardened runtime)"
if [[ -n "$IDENTITY" ]]; then
  codesign --force --options runtime --timestamp --entitlements Resources/Quarix.entitlements --sign "$IDENTITY" "$APP"
else
  codesign --force --options runtime --entitlements Resources/Quarix.entitlements --sign - "$APP"
fi
codesign --verify --strict --verbose=1 "$APP"

step "Packing $DMG"
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "$APP_NAME $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
rm -rf "$STAGE"

if [[ -n "$IDENTITY" ]]; then
  codesign --force --timestamp --sign "$IDENTITY" "$DMG"
  step "Notarizing with Apple (usually 1–5 minutes)"
  if ! xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait; then
    warn "Notarization failed. See the log with: xcrun notarytool log <submission id> --keychain-profile $NOTARY_PROFILE"
    exit 1
  fi
  xcrun stapler staple "$DMG"
  step "Checking that Gatekeeper accepts it"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi

shasum -a 256 "$DMG" | tee "$DMG.sha256"
SUM=$(cut -d' ' -f1 "$DMG.sha256")
step "Done: $DMG ($(du -h "$DMG" | cut -f1))"

NOTES="dist/release-notes-$VERSION.md"
if [[ -n "$IDENTITY" ]]; then
  {
    echo "Open the DMG and drag **$APP_NAME** to Applications."
    echo ""
    echo "SHA-256: \`$SUM\`"
  } > "$NOTES"
  echo "Publish it (after trying it on another Mac):"
  echo "  git tag v$VERSION && git push --tags"
  echo "  gh release create v$VERSION \"$DMG\" --title \"$APP_NAME $VERSION\" --notes-file $NOTES"
else
  {
    echo "**Preview build.** It isn't notarized by Apple yet, so macOS asks you to confirm it once:"
    echo ""
    echo "1. Open the DMG and drag **$APP_NAME** to Applications."
    echo "2. Open $APP_NAME. macOS says it can't check it for malware; close that message."
    echo "3. Open **System Settings › Privacy & Security**, scroll down, click **Open Anyway** next to $APP_NAME and confirm."
    echo ""
    echo "Each preview update asks for Full Disk Access again (macOS treats unsigned builds as new apps)."
    echo "Prefer to build it yourself? Clone the repository and run \`./build.sh\` (needs Xcode 26 or later)."
    echo ""
    echo "SHA-256: \`$SUM\`"
  } > "$NOTES"
  warn "Unsigned preview. To publish it (a normal release titled 'preview', so the update check finds it):"
  echo "  git tag v$VERSION && git push --tags"
  echo "  gh release create v$VERSION \"$DMG\" --title \"$APP_NAME $VERSION (preview)\" --notes-file $NOTES"
fi
