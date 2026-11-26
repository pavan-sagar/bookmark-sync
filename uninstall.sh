#!/bin/bash
set -euo pipefail

LABEL="com.pavansagar.bookmarksync"
APP="$HOME/Applications/BookmarkSync.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
pkill -x BookmarkSync 2>/dev/null || true
rm -f "$PLIST"
rm -rf "$APP"
rm -f "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts/$LABEL.json"

if [[ "${1:-}" == "--purge" ]]; then
    rm -rf "$HOME/Library/Application Support/BookmarkSync"
    rm -rf "$HOME/Library/Logs/BookmarkSync"
    echo "Removed the app, its settings, backups and logs."
else
    echo "Removed the app and its login item. Backups and logs were kept."
    echo "Run ./uninstall.sh --purge to delete those too."
fi
