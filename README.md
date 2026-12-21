# BookmarkSync

## What's new in v1.1.0

- **Brave support** — three-way bookmark sync between Safari, Chrome, and Brave.
- **Safe Brave onboarding** — existing bookmarks are merged into Brave without deleting anything from Safari or Chrome.
- **Chrome Sync fix** — when Google Sync is on, Chrome changes now wait and go through the extension's bookmarks API instead of direct file writes that Chrome could revert.
- **Chrome extension fix** — native-host launches from Chrome are now recognized, so extension sync works reliably.
- **UI updates** — Brave counts, multi-browser pending status, and "Open Chrome to apply" prompts.

**BookmarkSync keeps Safari, Chrome, and Brave bookmarks in sync — three ways — on macOS.**
Add a bookmark in any browser and it appears in the others. Delete it and it
disappears from all of them. Folders, titles, and moves follow too.

![BookmarkSync status window](docs/screenshot-synced.png)

## Why this app is needed

macOS has no built-in way to keep Safari and Chrome bookmarks in sync. Apple's
iCloud Bookmarks extension for Chrome only runs on **Windows**, so a Mac has no
official bridge between the two browsers:

- Safari syncs bookmarks only through iCloud, to Apple devices.
- Chrome syncs bookmarks only through a Google account, to Chrome instances.
- Moving bookmarks between them means exporting an HTML file and importing it —
  every time, in one direction only.

BookmarkSync closes that gap with a small menu bar app that reads the bookmark
stores both browsers already keep on disk, merges them, and writes changes back.
An optional Chrome extension routes Chrome-side edits through Chrome's own
bookmarks API so Google Sync stays consistent, including deletions.

## What it does

- **Three-way sync** — Safari ↔ Chrome ↔ Brave, including additions, edits, moves, and deletions. Brave is picked up automatically if it is installed.
- **Folder structure** — folders are recreated on the other side.
- **Runs at login** and checks in the background (every 30 minutes, plus when a
  browser quits or the Mac wakes). With the extension connected it syncs about
  once a minute.
- **Safe writes** — atomic file replacement, a timestamped backup before every
  write, and no writes to a browser while it is open.
- **Menu bar UI** — current state, last check, bookmark counts, pending work, and
  recent activity.
- **No account, no cloud** — everything happens locally on your Mac.

## Screenshots

| In sync | Browser open |
| --- | --- |
| ![In sync](docs/screenshot-synced.png) | ![Waiting for Chrome](docs/screenshot-waiting.png) |

## Install

Download the latest **BookmarkSync-macOS.zip** from
[Releases](https://github.com/pavan-sagar/bookmark-sync/releases), then:

### 1. Run the installer

Unzip the download and double-click **Install BookmarkSync.command**.
It copies the app to `~/Applications`, installs the login item, registers the
Chrome native-messaging host, and puts the extension in a stable folder.

> If macOS blocks the script, right-click it → **Open** → **Open** again.
> The app is ad-hoc signed (not notarized), so Gatekeeper asks once.

If you prefer to do it by hand, drag `BookmarkSync.app` into `Applications`
and run the installer later for the Chrome parts.

### 2. Give BookmarkSync access to Safari

macOS protects Safari's bookmark file. With the app running:

1. Click the **BookmarkSync icon in the menu bar** → **Grant Full Disk Access…**
2. In *System Settings → Privacy & Security → Full Disk Access*, drag
   **BookmarkSync** from the Finder window into the list and switch it on.
3. The app notices within about 20 seconds and starts syncing.

The menu shows a warning and the app writes nothing until this is done, so
there is no risk of a half-finished first sync.

### 3. Install the Chrome extension

1. Open `chrome://extensions`.
2. Turn on **Developer mode** (top right).
3. Click **Load unpacked** and choose:
   `~/Library/Application Support/BookmarkSync/extension`

   (If you skipped the installer, choose the `extension` folder from the zip.)

### 4. Restart Chrome once

Chrome reads the native-messaging manifest at startup. After restarting, the
BookmarkSync menu should say **“Chrome extension connected”** within a minute,
and the extension badge clears.

### 5. Check it works

Leave Chrome open, then delete a bookmark in Safari. Within about a minute it
disappears from Chrome, and it stays gone after restarting Chrome.

That's it. Additions, renames, moves, and new folders work the same way.

## About Chrome Sync

Chrome Sync is a second writer for the same bookmark set. If you delete a
bookmark *outside* Chrome (for example in Safari) while Chrome Sync is on,
Chrome can download it back from your Google account. That is why deletions
need one of these:

- **Use the extension (recommended).** It applies changes through
  `chrome.bookmarks`, which Chrome treats as a normal local edit, so the
  deletion is uploaded instead of undone. Chrome Sync can stay on.
- **Or turn Bookmarks off** in `chrome://settings/syncSetup`. Local bookmarks
  stay, but they no longer sync to your Google account.

BookmarkSync detects this and warns in the Details window if neither is in place.

## About the `.crx`

A signed `BookmarkSyncExtension.crx` is attached to each release for
completeness. Chrome only installs CRX files from the Web Store or enterprise
policy, so **Load unpacked** is the working install path for a local build.

The extension ID is fixed by the public key in its manifest, so the native host
manifest always matches.

## Backups and logs

- Backups (last 20 per browser, including Brave):
  `~/Library/Application Support/BookmarkSync/backups/`
- Log:
  `~/Library/Logs/BookmarkSync/sync.log`
- Synced state:
  `~/Library/Application Support/BookmarkSync/state.json`

To restore a backup, quit the browser, copy the backup over its bookmark file,
then reopen the browser.

## How it works

```
Safari bookmarks.plist  ⇄  BookmarkSync.app  ⇄  chrome.bookmarks API
                                   ⇅
                     Chrome Bookmarks file  ⇄  Brave Bookmarks file
```

- The app reads Safari's binary plist plus Chrome's and Brave's JSON, and runs a
  three-way merge against the last synced snapshot (`state.json`).
- Writes go through a temporary file and an atomic replace, after a backup.
- A browser that is open is never written to directly — its in-memory copy would
  overwrite the file.
- With the extension connected, Chrome's live tree comes from
  `chrome.bookmarks.getTree()` and changes go back through the same API.

## Build from source

Requirements: macOS 12+, Xcode Command Line Tools, Python 3.

```bash
./build.sh             # builds dist/BookmarkSync.app
./build-icon.sh        # regenerates Resources/AppIcon.icns
./build-extension.sh   # builds the extension, CRX and native-host manifest
./install.sh           # installs the app, login item and Chrome host
./run-tests.sh         # merge engine + both file formats
```

The app is a single Swift binary with no third-party dependencies.

## Limitations

- One Mac and the `Default` Chrome and Brave profiles.
- Brave syncs through its bookmark file (no extension bridge yet): quit Brave to apply changes, and turn off Brave Sync for bookmarks if deletions made elsewhere get restored.
- Safari's Reading List and Chrome's mobile bookmarks are left alone.
- The same URL saved twice is treated as one bookmark; duplicates are collapsed.
- If a bookmark changes in several browsers between checks, the more recently
  written file wins; the Details window reports the conflict.
- The app is ad-hoc signed, not notarized, so macOS asks for confirmation on
  first launch.

## Uninstall

```bash
./uninstall.sh          # keeps backups and logs
./uninstall.sh --purge  # removes everything
```

Or drag the app to the Trash, then remove the login item and the extension from
`chrome://extensions`.

## License

MIT — see [LICENSE](LICENSE).
