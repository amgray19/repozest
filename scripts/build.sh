#!/bin/bash
# Build, self-test, assemble, sign, and install /Applications/RepoCleaner.app
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
BIN="$(swift build -c release --show-bin-path)/RepoCleaner"
"$BIN" --selftest
APP=build/RepoCleaner.app
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
swift scripts/icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"
if pgrep -x RepoCleaner >/dev/null; then echo "Quit RepoCleaner first."; exit 1; fi
rm -rf /Applications/RepoCleaner.app
ditto "$APP" /Applications/RepoCleaner.app
codesign --verify --strict /Applications/RepoCleaner.app
echo "Installed /Applications/RepoCleaner.app"
