#!/bin/bash
# Test, build, assemble, sign, and install /Applications/RepoZest.app.
# Signs with the Developer ID Application certificate when it's in the Keychain (hardened runtime, secure timestamp),
# otherwise ad hoc. --release also notarizes, staples, and writes dist/RepoZest-<version>.zip; it doesn't install.
set -euo pipefail
cd "$(dirname "$0")/.."
RELEASE=0; [ "${1:-}" = "--release" ] && RELEASE=1
ID="$(security find-identity -v -p codesigning | grep -o '"Developer ID Application: Leftward Labs LLC ([A-Z0-9]*)"' | head -1 | tr -d '"' || true)"
if [ -n "$ID" ]; then SIGN=(--sign "$ID" --timestamp); else SIGN=(--sign -); fi
if [ $RELEASE = 1 ] && [ -z "$ID" ]; then echo "--release needs the Developer ID Application certificate in the Keychain."; exit 1; fi
TESTS=0; OUT="$(swift test 2>&1)" || TESTS=$?
echo "$OUT" | grep -E '✘|Expectation failed|error:|Test run with' || true
[ $TESTS = 0 ] || { echo "Tests failed: run swift test"; exit 1; }
# Releases run on Apple silicon and Intel; local installs build only this Mac's architecture, which is faster.
ARCH=(); [ $RELEASE = 1 ] && ARCH=(--arch arm64 --arch x86_64)
for product in RepoZest RepoZestCLI RepoZestFinder; do swift build -c release ${ARCH[@]+"${ARCH[@]}"} --product $product; done
BIN="$(swift build -c release ${ARCH[@]+"${ARCH[@]}"} --show-bin-path)"
APP=build/RepoZest.app
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources/Licenses"
cp "$BIN/RepoZest" "$APP/Contents/MacOS/"
cp "$BIN/RepoZestCLI" "$APP/Contents/Helpers/repozest"
EXT="$APP/Contents/PlugIns/RepoZestFinder.appex"
mkdir -p "$EXT/Contents/MacOS"
cp "$BIN/RepoZestFinder" "$EXT/Contents/MacOS/"
cp Resources/Finder/Info.plist "$EXT/Contents/"
cp Info.plist "$APP/Contents/"
cp Resources/git-filter-repo "$APP/Contents/Resources/"
cp -R Resources/Brand "$APP/Contents/Resources/"
cp Resources/Licenses/* "$APP/Contents/Resources/Licenses/"
# `swift build` doesn't process localizations: the .lproj folders are copied as they are, into the app and the extension.
mkdir -p "$EXT/Contents/Resources"
cp -R Resources/Localization/*.lproj "$APP/Contents/Resources/"
cp -R Resources/Localization/*.lproj "$EXT/Contents/Resources/"
cp LICENSE "$APP/Contents/Resources/Licenses/RepoZest-LICENSE.txt"
# The icon is drawn in LeftwardLabs (docs/brand/repozest/repozest-icon.svg); Resources/AppIcon-1024.png is its macOS render.
mkdir -p build/AppIcon.iconset
for pt in 16 32 128 256 512; do
  sips -z $pt $pt Resources/AppIcon-1024.png --out build/AppIcon.iconset/icon_${pt}x${pt}.png >/dev/null
  sips -z $((pt*2)) $((pt*2)) Resources/AppIcon-1024.png --out build/AppIcon.iconset/icon_${pt}x${pt}@2x.png >/dev/null
done
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
xattr -cr "$APP"
codesign --force --options runtime "${SIGN[@]}" "$APP/Contents/Helpers/repozest"
codesign --force --options runtime "${SIGN[@]}" --entitlements Resources/Finder/Finder.entitlements "$EXT"
codesign --force --options runtime "${SIGN[@]}" --entitlements Resources/RepoZest.entitlements "$APP"
codesign --verify --strict --deep "$APP"
if [ $RELEASE = 1 ]; then
  # App Store Connect API key from ~/.zshrc; notarytool reads the .p8 itself and never prints it.
  if [ -z "${EXPO_ASC_KEY_ID:-}" ]; then eval "$(grep -E '^export EXPO_ASC_(KEY_ID|ISSUER_ID|API_KEY_PATH)=' ~/.zshrc)"; fi
  KEY="${EXPO_ASC_API_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_${EXPO_ASC_KEY_ID}.p8}"; KEY="${KEY/#\~/$HOME}"
  VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
  mkdir -p dist; ZIP="dist/RepoZest-$VERSION.zip"; rm -f "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" --key "$KEY" --key-id "$EXPO_ASC_KEY_ID" --issuer "$EXPO_ASC_ISSUER_ID" --wait
  xcrun stapler staple "$APP"
  rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "$ZIP"
  spctl --assess --type execute --verbose=2 "$APP"
  lipo -archs "$APP/Contents/MacOS/RepoZest"
  echo "Notarized: $ZIP"
  exit 0
fi
if pgrep -x RepoZest >/dev/null || pgrep -x RepoCleaner >/dev/null; then echo "Quit RepoZest first."; exit 1; fi
# The app was called RepoCleaner before 2026-12-07: retire that copy so its Finder extension and menu items go too.
if [ -d /Applications/RepoCleaner.app ]; then
  pluginkit -r /Applications/RepoCleaner.app/Contents/PlugIns/RepoCleanerFinder.appex 2>/dev/null || true
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u /Applications/RepoCleaner.app 2>/dev/null || true
  mv /Applications/RepoCleaner.app ~/.Trash/RepoCleaner-$(date +%Y%m%d%H%M%S).app
fi
rm -rf /Applications/RepoZest.app
ditto "$APP" /Applications/RepoZest.app
codesign --verify --strict /Applications/RepoZest.app
# Only the installed copy may stay registered, or Finder picks up the staging copy's extension.
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREG" -u "$PWD/$APP" 2>/dev/null || true
rm -rf "$APP"
"$LSREG" -f /Applications/RepoZest.app
pluginkit -a /Applications/RepoZest.app/Contents/PlugIns/RepoZestFinder.appex
echo "Installed /Applications/RepoZest.app"
