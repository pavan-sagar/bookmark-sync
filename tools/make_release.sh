#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="1.0.0"
NAME="BookmarkSync $VERSION"
OUT="release"
STAGE="$OUT/$NAME"

./build.sh
./build-extension.sh

EXT_ID="$(cat generated/extension-id.txt)"

rm -rf "$OUT"
mkdir -p "$STAGE"

cp -R "dist/BookmarkSync.app" "$STAGE/BookmarkSync.app"
cp -R "extension" "$STAGE/extension"
cp "BookmarkSyncExtension.crx" "$STAGE/BookmarkSyncExtension.crx"

cat > "$STAGE/Install BookmarkSync.command" <<'SCRIPT'
#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP_SOURCE="$PWD/BookmarkSync.app"
APP_DEST="$HOME/Applications/BookmarkSync.app"
SUPPORT="$HOME/Library/Application Support/BookmarkSync"
EXT_DEST="$SUPPORT/extension"
HOST_DIR="$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"
LABEL="com.pavansagar.bookmarksync"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

echo "Installing BookmarkSync..."

mkdir -p "$HOME/Applications"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
pkill -x BookmarkSync 2>/dev/null || true
sleep 1

rm -rf "$APP_DEST"
cp -R "$APP_SOURCE" "$APP_DEST"
xattr -dr com.apple.quarantine "$APP_DEST" 2>/dev/null || true

# Unpacked extensions load from disk, so keep a stable copy.
mkdir -p "$SUPPORT"
rm -rf "$EXT_DEST"
cp -R "$PWD/extension" "$EXT_DEST"

mkdir -p "$HOST_DIR"
cat > "$HOST_DIR/com.pavansagar.bookmarksync.json" <<EOF
{
  "name": "com.pavansagar.bookmarksync",
  "description": "BookmarkSync native host",
  "path": "$APP_DEST/Contents/MacOS/BookmarkSync",
  "type": "stdio",
  "allowed_origins": ["chrome-extension://__EXT_ID__/"]
}
EOF

mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$APP_DEST/Contents/MacOS/BookmarkSync</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <false/>
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
EOF

launchctl bootstrap "gui/$(id -u)" "$PLIST" 2>/dev/null || true
open "$APP_DEST"

cat <<TEXT

BookmarkSync is installed.

Next:
  1. Click the BookmarkSync menu bar icon -> "Grant Full Disk Access…"
     Drag BookmarkSync into the list and switch it on.
  2. Open chrome://extensions, turn on Developer mode, click "Load unpacked",
     and choose:
       $EXT_DEST
  3. Restart Chrome once.

TEXT
SCRIPT

sed -i '' "s/__EXT_ID__/$EXT_ID/" "$STAGE/Install BookmarkSync.command"
chmod +x "$STAGE/Install BookmarkSync.command"

cat > "$STAGE/READ ME.txt" <<'TEXT'
BookmarkSync for macOS
======================

1. Double-click "Install BookmarkSync.command".
   If macOS blocks it: right-click -> Open -> Open.

2. Click the BookmarkSync menu bar icon -> "Grant Full Disk Access…"
   Drag BookmarkSync into the list in System Settings and switch it on.

3. Open chrome://extensions, turn on Developer mode, click "Load unpacked",
   and choose:
     ~/Library/Application Support/BookmarkSync/extension

4. Restart Chrome once.

The app is ad-hoc signed, not notarized. If macOS refuses to open it, either
right-click the app -> Open, or run:

  xattr -dr com.apple.quarantine ~/Applications/BookmarkSync.app

The extension is also included as BookmarkSyncExtension.crx. Chrome only
installs CRX files from the Web Store or enterprise policy; "Load unpacked"
is the working path.

More: https://github.com/pavan-sagar/bookmark-sync
TEXT

ditto -c -k --keepParent "$STAGE" "$OUT/BookmarkSync-macOS.zip"
ditto -c -k --keepParent "$STAGE/extension" "$OUT/BookmarkSyncExtension.zip"

echo "Release assets:"
ls -lh "$OUT"/*.zip "$STAGE/BookmarkSyncExtension.crx"
