#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

LABEL="com.pavansagar.bookmarksync"
APP_DIR="$HOME/Applications"
APP="$APP_DIR/BookmarkSync.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

./build.sh

mkdir -p "$APP_DIR"
rm -rf "$APP"
cp -R "dist/BookmarkSync.app" "$APP"

mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST" <<PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$APP/Contents/MacOS/BookmarkSync</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <false/>
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
PLIST_EOF

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
pkill -x BookmarkSync 2>/dev/null || true
sleep 1
launchctl bootstrap "gui/$(id -u)" "$PLIST"
launchctl kickstart -k "gui/$(id -u)/$LABEL" 2>/dev/null || true

HOST_DIR="$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"
if [[ -f generated/com.pavansagar.bookmarksync.json ]]; then
    mkdir -p "$HOST_DIR"
    cp generated/com.pavansagar.bookmarksync.json "$HOST_DIR/"
fi

EXT_DIR="$(pwd)/extension"
cat <<DONE

BookmarkSync is installed and running in the menu bar.

ONE MANUAL STEP FOR SAFARI
--------------------------
macOS blocks access to Safari's bookmarks until you allow it:

  1. Click the BookmarkSync icon in the menu bar -> "Grant Full Disk Access…".
  2. Drag BookmarkSync into the Full Disk Access list and switch it on.
  3. The app retries every 20 seconds and starts syncing on its own.

CHROME EXTENSION (keeps Chrome Sync deletions working)
------------------------------------------------------
  1. Open chrome://extensions and turn on Developer mode.
  2. Click "Load unpacked" and choose:  $EXT_DIR
  3. Restart Chrome once so it reads the native host manifest.
  4. Within a minute the BookmarkSync menu shows "Chrome extension connected".

The signed package is also here: $(pwd)/BookmarkSyncExtension.crx
Chrome only installs a CRX from the Web Store or enterprise policy, so
"Load unpacked" is the working path for a local build.
DONE
