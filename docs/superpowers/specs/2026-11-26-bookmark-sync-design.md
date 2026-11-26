# BookmarkSync — design

**Date:** 2026-11-26
**Status:** approved, implemented

## Intent

Keep Safari and Chrome bookmarks identical on a single Mac, in both directions,
without browser extensions and without a cloud service in the middle. The user
creates a bookmark in either browser and expects to find it in the other.

## Goals

- Two-way sync of bookmarks, folders, titles, and deletions.
- Runs automatically at login, checks every 30 minutes, and after a browser quits.
- Effectively free when idle; no polling of file contents.
- A minimal menu bar UI: state, last check, counts, pending work, and recent activity.
- Safe by default: never corrupt a bookmark file, always back up before writing.
- Simple to install and simple to understand.

## Non-goals

- Syncing across machines (iCloud/Google already do that per browser).
- Syncing history, tabs, favicons, or extensions.
- Safari Reading List and Chrome mobile bookmarks.
- Supporting more than one Chrome profile in v1 (uses `Default`).

## Constraints

- Safari stores bookmarks at `~/Library/Safari/Bookmarks.plist` (binary plist),
  protected by TCC. The app must be granted Full Disk Access by the user.
- Chrome stores bookmarks at
  `~/Library/Application Support/Google/Chrome/Default/Bookmarks` (JSON).
- Both browsers rewrite their file from memory. External writes while a browser
  is running are lost, so writes are only made to a browser that is not running.
- macOS 12 (Monterey), Swift 5.7, no third-party dependencies.

## Decisions

- **Poll, don't watch.** A 30-minute timer plus immediate passes on browser quit
  and system wake. File watching would add latency but not capability, because
  writes to a running browser are unsafe either way.
- **Three-way merge against a snapshot.** `state.json` stores the last agreed
  state per URL. That makes deletions distinguishable from "never synced" and
  prevents deleted bookmarks from reappearing.
- **URL is the identity.** One logical bookmark per normalized URL. Duplicates on
  a side are collapsed. This keeps the model deterministic and avoids the
  duplicate explosion that location-keyed sync causes on first run.
- **Deletes propagate.** Explicit user decision.
- **Newest file wins a conflict.** If both sides changed between checks, the file
  with the later modification time is taken as truth; the conflict is logged.
- **Menu bar app, not a daemon plus dashboard.** One process, one click to status.
- **Atomic writes with backups.** Write to a temp file, replace, keep the last 20
  backups per browser.
- **Deferred writes are visible.** The UI names the browser being waited on and
  the number of queued changes, so the behaviour is never mysterious.

## Architecture

```
Sources/
  Model.swift              types, URL normalization, paths, preferences
  MergeEngine.swift        pure three-way merge (no I/O)
  SafariDocument.swift     read/apply/write Safari binary plist
  ChromeDocument.swift     read/apply/write Chrome JSON
  AtomicFile.swift         atomic write + backup/prune
  StateStore.swift         state.json load/save
  SyncService.swift        orchestration, writability, outcomes
  Log.swift                rotating log
  LaunchAgentManager.swift login item
  AppDelegate.swift        menu bar, timer, notifications
  DetailsWindowController.swift  status window
  main.swift               entry point
```

`MergeEngine` is pure and fully unit-tested. `SafariDocument` and
`ChromeDocument` are tested against synthetic files, including preservation of
keys the app does not own.

## Behaviour

| Situation | Result |
| --- | --- |
| Bookmark added on one side | Copied to the other at the same folder path |
| Bookmark deleted on one side | Deleted on the other |
| Title or folder changed on one side | Updated on the other |
| Changed on both sides | Later-modified file wins; conflict logged |
| Target browser running | Change queued; applied when it quits |
| Safari unreadable (no FDA) | Nothing is written; UI explains the fix |
| First run | Union of both browsers; no deletions |

## Risks

- **Full Disk Access friction.** Unavoidable; the app detects it and walks the
  user through the one-time step.
- **Chrome checksum.** Chrome stores a checksum of its bookmark tree. The app
  clears it after editing; Chrome recomputes it on load. Verified against a
  scratch profile.
- **iCloud/Google sync interference.** Both browsers may reconcile the file
  against their cloud copy on launch. Backups make recovery possible.
- **Duplicate collapse.** Intentional duplicates of the same URL become one.
