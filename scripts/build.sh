#!/bin/bash
# Test, build, assemble, sign (ad hoc, hardened runtime), and install /Applications/RepoCleaner.app.
# Developer ID signing and notarization for public downloads are a separate, owner-approved step.
set -euo pipefail
cd "$(dirname "$0")/.."
swift test 2>&1 | grep -E '✘|Expectation failed|error:|Test run with' || true
swift test >/dev/null 2>&1 || { echo "Tests failed: run swift test"; exit 1; }
swift build -c release --product RepoCleaner
swift build -c release --product RepoCleanerCLI
swift build -c release --product RepoCleanerFinder
BIN="$(swift build -c release --show-bin-path)"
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
cp Resources/Licenses/* "$APP/Contents/Resources/Licenses/"
cp LICENSE "$APP/Contents/Resources/Licenses/RepoCleaner-LICENSE.txt"
swift scripts/icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
xattr -cr "$APP"
codesign --force --options runtime --sign - "$APP/Contents/Helpers/repocleaner"
codesign --force --options runtime --sign - --entitlements Resources/Finder/Finder.entitlements "$EXT"
codesign --force --options runtime --sign - "$APP"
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
