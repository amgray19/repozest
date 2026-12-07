#!/bin/bash
# Test, build, assemble, sign, and install /Applications/RepoCleaner.app.
# Signs with the Developer ID Application certificate when it's in the Keychain (hardened runtime, secure timestamp),
# otherwise ad hoc. --release also notarizes, staples, and writes dist/RepoCleaner-<version>.zip; it doesn't install.
set -euo pipefail
cd "$(dirname "$0")/.."
RELEASE=0; [ "${1:-}" = "--release" ] && RELEASE=1
ID="$(security find-identity -v -p codesigning | grep -o '"Developer ID Application: Leftward Labs LLC ([A-Z0-9]*)"' | head -1 | tr -d '"' || true)"
if [ -n "$ID" ]; then SIGN=(--sign "$ID" --timestamp); else SIGN=(--sign -); fi
if [ $RELEASE = 1 ] && [ -z "$ID" ]; then echo "--release needs the Developer ID Application certificate in the Keychain."; exit 1; fi
swift test 2>&1 | grep -E '✘|Expectation failed|error:|Test run with' || true
swift test >/dev/null 2>&1 || { echo "Tests failed: run swift test"; exit 1; }
# Releases run on Apple silicon and Intel; local installs build only this Mac's architecture, which is faster.
ARCH=(); [ $RELEASE = 1 ] && ARCH=(--arch arm64 --arch x86_64)
for product in RepoCleaner RepoCleanerCLI RepoCleanerFinder; do swift build -c release ${ARCH[@]+"${ARCH[@]}"} --product $product; done
BIN="$(swift build -c release ${ARCH[@]+"${ARCH[@]}"} --show-bin-path)"
APP=build/RepoCleaner.app
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources/Licenses"
cp "$BIN/RepoCleaner" "$APP/Contents/MacOS/"
cp "$BIN/RepoCleanerCLI" "$APP/Contents/Helpers/repocleaner"
EXT="$APP/Contents/PlugIns/RepoCleanerFinder.appex"
mkdir -p "$EXT/Contents/MacOS"
cp "$BIN/RepoCleanerFinder" "$EXT/Contents/MacOS/"
cp Resources/Finder/Info.plist "$EXT/Contents/"
cp Info.plist "$APP/Contents/"
cp Resources/git-filter-repo "$APP/Contents/Resources/"
cp -R Resources/Brand "$APP/Contents/Resources/"
cp Resources/Licenses/* "$APP/Contents/Resources/Licenses/"
cp LICENSE "$APP/Contents/Resources/Licenses/RepoCleaner-LICENSE.txt"
swift scripts/icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
xattr -cr "$APP"
codesign --force --options runtime "${SIGN[@]}" "$APP/Contents/Helpers/repocleaner"
codesign --force --options runtime "${SIGN[@]}" --entitlements Resources/Finder/Finder.entitlements "$EXT"
codesign --force --options runtime "${SIGN[@]}" "$APP"
codesign --verify --strict --deep "$APP"
if [ $RELEASE = 1 ]; then
  # App Store Connect API key from ~/.zshrc; notarytool reads the .p8 itself and never prints it.
  if [ -z "${EXPO_ASC_KEY_ID:-}" ]; then eval "$(grep -E '^export EXPO_ASC_(KEY_ID|ISSUER_ID|API_KEY_PATH)=' ~/.zshrc)"; fi
  KEY="${EXPO_ASC_API_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_${EXPO_ASC_KEY_ID}.p8}"; KEY="${KEY/#\~/$HOME}"
  VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
  mkdir -p dist; ZIP="dist/RepoCleaner-$VERSION.zip"; rm -f "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" --key "$KEY" --key-id "$EXPO_ASC_KEY_ID" --issuer "$EXPO_ASC_ISSUER_ID" --wait
  xcrun stapler staple "$APP"
  rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "$ZIP"
  spctl --assess --type execute --verbose=2 "$APP"
  lipo -archs "$APP/Contents/MacOS/RepoCleaner"
  echo "Notarized: $ZIP"
  exit 0
fi
if pgrep -x RepoCleaner >/dev/null; then echo "Quit RepoCleaner first."; exit 1; fi
rm -rf /Applications/RepoCleaner.app
ditto "$APP" /Applications/RepoCleaner.app
codesign --verify --strict /Applications/RepoCleaner.app
# Only the installed copy may stay registered, or Finder picks up the staging copy's extension.
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREG" -u "$PWD/$APP" 2>/dev/null || true
rm -rf "$APP"
"$LSREG" -f /Applications/RepoCleaner.app
pluginkit -a /Applications/RepoCleaner.app/Contents/PlugIns/RepoCleanerFinder.appex
echo "Installed /Applications/RepoCleaner.app"
