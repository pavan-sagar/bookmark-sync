#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP="dist/BookmarkSync.app"
ARCH="$(uname -m)"

rm -rf build dist
mkdir -p build "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O \
    -target "${ARCH}-apple-macos12.0" \
    -framework AppKit \
    Sources/*.swift \
    -o "$APP/Contents/MacOS/BookmarkSync"

cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then
    cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi
codesign --force --sign - --identifier com.pavansagar.bookmarksync "$APP"

echo "Built $APP"
