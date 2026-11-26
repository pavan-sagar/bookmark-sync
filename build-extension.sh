#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

python3 tools/make_icons.py
sips -z 48 48 extension/icons/icon128.png --out extension/icons/icon48.png >/dev/null
sips -z 16 16 extension/icons/icon128.png --out extension/icons/icon16.png >/dev/null

python3 tools/build_crx.py
cp generated/BookmarkSyncExtension.crx ./BookmarkSyncExtension.crx

echo
echo "Wrote ./BookmarkSyncExtension.crx"
echo "Unpacked extension ready in: $(pwd)/extension"
