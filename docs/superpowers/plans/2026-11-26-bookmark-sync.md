# BookmarkSync Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A login-launched macOS menu bar app that keeps Safari and Chrome bookmarks identical in both directions.

**Architecture:** A single Swift/AppKit binary. A pure three-way merge engine compares the last synced snapshot with both browser files; side-specific document types read and atomically write each format; a service orchestrates and records outcomes; AppKit provides the menu bar and status window.

**Tech Stack:** Swift 5.7, AppKit, Foundation (`PropertyListSerialization`, `JSONSerialization`), launchd, macOS 12.

**Spec:** `docs/superpowers/specs/2026-11-26-bookmark-sync-design.md`

## Global Constraints

- macOS 12.0+, Swift 5.7, no third-party dependencies.
- Never write to a browser that is running.
- Back up before every write; keep 20 per side.
- Do not touch Safari Reading List or Chrome `synced` root.
- Preserve every key the app does not own.
- Bundle id `com.pavansagar.bookmarksync`.

## Review Focus

- A bookmark deleted in one browser must not reappear after a deferred write.
- A write that fails midway must not advance `state.json`.
- Chrome must load the rewritten JSON without resetting bookmarks (checksum).
- Safari's plist must keep working after a round-trip (UUIDs, file version).
- A running browser must never be written to, even when the merge is urgent.

---

### Task 1: Model and URL identity

**Files:** Create `Sources/Model.swift`, `Tests/main.swift`

**Interfaces:** `Side`, `Root`, `Bookmark`, `StateItem`, `SideSnapshot`, `State`, `normalizeURL(_:) -> String`, `Paths`, `Preferences`.

- [x] Test normalization: host case, trailing slash, default port, non-http schemes.
- [x] Implement `normalizeURL` with `URLComponents`.
- [x] Run tests; expect pass.

### Task 2: Three-way merge

**Files:** Create `Sources/MergeEngine.swift`, extend `Tests/main.swift`

**Interfaces:** `Action`, `PlannedMutation`, `MergeResult`, `mergeBookmarks(last:safari:chrome:) -> MergeResult`.

- [x] Tests: first-run union, add each way, delete each way, delete both, title change, folder move, both-changed conflicts in each direction, identical changes.
- [x] Implement the decision table; return mutations plus `desired`/`absent`.
- [x] Run tests; expect pass.

### Task 3: Atomic writes and backups

**Files:** Create `Sources/AtomicFile.swift`, `Sources/StateStore.swift`, `Sources/Log.swift`

**Interfaces:** `AtomicFile.write(_:to:mode:)`, `AtomicFile.backup(_:prefix:)`, `StateStore.load()/save(_:)`, `Log.shared.write(_:)`, `Log.shared.recent(_:)`.

- [x] Implement temp-file replace with permission preservation.
- [x] Implement timestamped backups with 20-file retention.
- [x] Implement rotating log at `~/Library/Logs/BookmarkSync/sync.log`.
- [x] Verify state round-trips through JSON.

### Task 4: Safari document

**Files:** Create `Sources/SafariDocument.swift`, extend `Tests/main.swift`

**Interfaces:** `SafariDocument.read(at:)`, `.snapshot`, `.apply(_:)`, `.write()`.

- [x] Test: reading a synthetic plist maps `BookmarksBar` → `.bar`, skips Reading List.
- [x] Test: `put` creates nested folders; `remove` deletes; unknown keys survive.
- [x] Implement deep-mutable plist traversal, leaf/folder creation with UUIDs.
- [x] Run tests; expect pass.

### Task 5: Chrome document

**Files:** Create `Sources/ChromeDocument.swift`, extend `Tests/main.swift`

**Interfaces:** `ChromeDocument.read(at:)`, `.snapshot`, `.apply(_:)`, `.write()`.

- [x] Test: reading maps `bookmark_bar`/`other`, ignores `synced`.
- [x] Test: `put` creates folders and unique ids; `sync_metadata` survives.
- [x] Test: checksum is cleared.
- [x] Implement id allocation, Chrome timestamps, GUIDs.
- [x] Run tests; expect pass.

### Task 6: Chrome acceptance check

- [x] Create a scratch Chrome profile with `--user-data-dir`.
- [x] Apply bookmarks with the document writer.
- [x] Relaunch Chrome, quit it, confirm the bookmarks survive and checksum is regenerated.

### Task 7: Sync service

**Files:** Create `Sources/SyncService.swift`

**Interfaces:** `SyncOutcome`, `SyncService.run(reason:) -> SyncOutcome`.

- [x] Read both documents; on Safari read failure set `needsPermission` and write nothing.
- [x] Merge, compute writable sides from `NSWorkspace.runningApplications`.
- [x] Apply to writable sides only; write modified documents; track failures.
- [x] Advance state only for keys whose mutations all landed.
- [x] Record counts, pending, conflicts, duration; log one line.

### Task 8: Menu bar and status window

**Files:** Create `Sources/AppDelegate.swift`, `Sources/DetailsWindowController.swift`, `Sources/main.swift`

- [x] Status item with state icon and tooltip.
- [x] Menu: state, last check, counts, pending, Sync Now, Details, backups, log, launch-at-login, pause, quit.
- [x] 30-minute timer with 60s tolerance; sync on launch, wake, browser quit.
- [x] Details window with status, guidance, activity log, and action buttons.
- [x] Full Disk Access flow: open settings, reveal the app, explain the steps.

### Task 9: Login item and packaging

**Files:** Create `Sources/LaunchAgentManager.swift`, `Resources/Info.plist`, `build.sh`, `install.sh`, `uninstall.sh`

- [x] Build a signed `.app` bundle with `LSUIElement`.
- [x] Install to `~/Applications` and register a LaunchAgent.
- [x] Toggle the login item from the menu.
- [x] Provide a clean uninstall with optional `--purge`.

### Task 10: Verification

- [x] `./run-tests.sh` passes.
- [x] App builds, launches, and shows a menu bar icon.
- [ ] Live Safari↔Chrome sync after Full Disk Access is granted (user step).
