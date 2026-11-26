#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p build
swiftc -O \
    Sources/Model.swift \
    Sources/MergeEngine.swift \
    Sources/AtomicFile.swift \
    Sources/ChromeChecksum.swift \
    Sources/ExtensionBridge.swift \
    Sources/SafariDocument.swift \
    Sources/ChromeDocument.swift \
    Tests/main.swift \
    -o build/tests

BOOKMARKSYNC_NO_BACKUP=1 ./build/tests
