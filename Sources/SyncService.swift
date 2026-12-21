import AppKit

struct SyncOutcome {
    var at = Date()
    var reason = ""
    var safariCount = 0
    var chromeCount = 0
    var braveCount = 0
    var added = 0
    var removed = 0
    var updated = 0
    var conflicts = 0
    var pending: [Side: Int] = [:]
    var error: String?
    var needsPermission = false
    var chromeSyncActive = false
    var extensionConnected = false
    var chromeOps = ChromeOps()
    var duration: TimeInterval = 0

    var hasPending: Bool {
        pending.values.contains { $0 > 0 }
    }

    var pendingSides: [Side] {
        Side.allCases.filter { (pending[$0] ?? 0) > 0 }
    }
}

enum ChromeSource {
    /// Read and write Chrome's bookmark file directly (Chrome must be closed).
    case file
    /// Use the tree supplied by the running extension and delegate writes to it.
    case extensionHost(SideSnapshot)
}

final class SyncService {
    private let stateStore = StateStore()
    private var state: State
    private var pendingConfirmation: (merge: MergeResult, written: Set<Side>, newSides: Set<Side>)?
    private let serial = DispatchQueue(label: "com.pavansagar.bookmarksync.service")

    init() {
        Paths.ensureDirectories()
        state = stateStore.load()
        if state.initializedSides == nil {
            // Older state files only ever synced Safari and Chrome.
            state.initializedSides = state.items.isEmpty && state.lastSync == nil ? [] : [.safari, .chrome]
        }
    }

    var currentState: State { serial.sync { state } }

    func run(reason: String, chromeSource: ChromeSource = .file) -> SyncOutcome {
        let started = Date()
        if case .extensionHost = chromeSource {
            Self.touchExtensionHeartbeat()
        }
        var outcome = serial.sync {
            FileLock.withLock {
                perform(reason: reason, chromeSource: chromeSource)
            }
        }
        outcome.duration = Date().timeIntervalSince(started)
        return outcome
    }

    /// Called after the extension reports which delegated operations it applied.
    func confirmDelegatedChrome(failedKeys: Set<String>) {
        serial.sync {
            guard let pending = pendingConfirmation else { return }
            pendingConfirmation = nil

            var written = pending.written
            written.insert(.chrome)
            let changed = advanceState(&state.items, merge: pending.merge, written: written, failed: failedKeys)
            if pending.newSides.contains(.chrome) {
                state.initializedSides?.insert(.chrome)
            }
            state.lastSync = Date()
            if changed { state.lastChange = Date() }
            stateStore.save(state)
        }
    }

    private func perform(reason: String, chromeSource: ChromeSource) -> SyncOutcome {
        let started = Date()
        var out = SyncOutcome()
        out.reason = reason
        out.chromeSyncActive = ChromeSync.status().active

        // When the extension host is alive it owns Chrome and also syncs Safari.
        // Reading Chrome's file here could see a stale tree mid-change and
        // resurrect a deletion, so stay out of the way entirely.
        if case .file = chromeSource, Self.isRunning(.chrome), Self.extensionActive() {
            out.extensionConnected = true
            if !Self.canReadSafari() {
                out.needsPermission = true
                out.error = "Safari bookmarks can't be read. Grant Full Disk Access."
            } else if let status = Self.readExtensionStatus() {
                out.at = status.lastSync
                out.safariCount = status.safariCount
                out.chromeCount = status.chromeCount
                out.braveCount = status.braveCount ?? 0
                if status.pendingSafari > 0 { out.pending[.safari] = status.pendingSafari }
                if let pendingBrave = status.pendingBrave, pendingBrave > 0 {
                    out.pending[.brave] = pendingBrave
                }
                out.error = status.error
            }
            Log.shared.write("[sync] \(reason) skipped: Chrome extension is handling it")
            return out
        }

        let safariDocument: SafariDocument
        do {
            safariDocument = try SafariDocument.read(at: Paths.safari)
        } catch {
            out.needsPermission = true
            out.error = "Safari bookmarks can't be read. Grant Full Disk Access."
            if reason != "permission-check" {
                Log.shared.write("[sync] \(reason) failed: \(error.localizedDescription)")
            }
            return out
        }

        let chromeDocument: ChromeDocument?
        let chromeSnapshot: SideSnapshot
        var delegatedChrome = false
        switch chromeSource {
        case .file:
            do {
                let document = try ChromeDocument.read(at: Paths.chrome)
                chromeDocument = document
                chromeSnapshot = document.snapshot
            } catch {
                out.error = "Chrome bookmarks can't be read: \(error.localizedDescription)"
                Log.shared.write("[sync] \(reason) failed: \(error.localizedDescription)")
                return out
            }
        case .extensionHost(let snapshot):
            chromeDocument = nil
            chromeSnapshot = snapshot
            out.extensionConnected = true
            delegatedChrome = true
        }

        let braveDocument: ChromeDocument?
        let braveSnapshot: SideSnapshot?
        if FileManager.default.fileExists(atPath: Paths.brave.path) {
            do {
                let document = try ChromeDocument.read(at: Paths.brave, side: .brave)
                braveDocument = document
                braveSnapshot = document.snapshot
            } catch {
                out.error = "Brave bookmarks can't be read: \(error.localizedDescription)"
                Log.shared.write("[sync] \(reason) failed: \(error.localizedDescription)")
                return out
            }
        } else {
            braveDocument = nil
            braveSnapshot = nil
            state.initializedSides?.remove(.brave)
        }

        out.safariCount = safariDocument.snapshot.count
        out.chromeCount = chromeSnapshot.count
        out.braveCount = braveSnapshot?.count ?? 0

        var snapshots = [safariDocument.snapshot, chromeSnapshot]
        if let braveSnapshot = braveSnapshot { snapshots.append(braveSnapshot) }
        let includedSides = Set(snapshots.map(\.side))
        let newSides = includedSides.subtracting(state.initializedSides ?? [])
        let merge = mergeBookmarks(last: state.items, snapshots: snapshots, newSides: newSides)
        out.conflicts = merge.conflicts.count

        var writable: Set<Side> = []
        if !Self.isRunning(.safari) { writable.insert(.safari) }
        switch chromeSource {
        case .file:
            // With Chrome Sync on, a direct file write while Chrome is closed can
            // be reverted when Chrome merges its cloud state. Leave the change
            // pending so the extension applies it through chrome.bookmarks instead.
            if !Self.isRunning(.chrome), !out.chromeSyncActive { writable.insert(.chrome) }
        case .extensionHost:
            writable.insert(.chrome)
        }
        if includedSides.contains(.brave), !Self.isRunning(.brave) { writable.insert(.brave) }

        let snapshotsBySide = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.side, $0) })
        for mutation in merge.mutations {
            guard let snapshot = snapshotsBySide[mutation.side] else { continue }
            let existed = snapshot.bookmarks[mutation.key] != nil
            switch mutation.action {
            case .put:
                if existed { out.updated += 1 } else { out.added += 1 }
            case .remove:
                out.removed += 1
            }
        }

        for side in Side.allCases where includedSides.contains(side) && !writable.contains(side) {
            let keys = Set(merge.mutations.filter { $0.side == side }.map(\.key))
            if !keys.isEmpty { out.pending[side] = keys.count }
        }

        var modified: Set<Side> = []
        for side in Side.allCases {
            let mutations = merge.mutations.filter { $0.side == side }
            guard !mutations.isEmpty else { continue }

            if side == .chrome && delegatedChrome {
                for mutation in mutations {
                    switch mutation.action {
                    case .remove(let url):
                        out.chromeOps.removes.append(ChromeRemoveOp(url: url, key: mutation.key))
                    case .put(let bookmark):
                        out.chromeOps.creates.append(ChromeCreateOp(
                            url: bookmark.url,
                            title: bookmark.title,
                            root: bookmark.root.rawValue,
                            folders: bookmark.folders,
                            key: mutation.key
                        ))
                    }
                }
                continue
            }

            guard writable.contains(side) else { continue }
            switch side {
            case .safari:
                safariDocument.apply(mutations.map(\.action))
                modified.insert(.safari)
            case .chrome:
                chromeDocument?.apply(mutations.map(\.action))
                modified.insert(.chrome)
            case .brave:
                braveDocument?.apply(mutations.map(\.action))
                modified.insert(.brave)
            }
        }

        var written: Set<Side> = []
        var failedWrites: Set<Side> = []
        for side in modified {
            do {
                switch side {
                case .safari: try safariDocument.write()
                case .chrome: try chromeDocument?.write()
                case .brave: try braveDocument?.write()
                }
                written.insert(side)
            } catch {
                failedWrites.insert(side)
                out.error = "Couldn't write \(side.displayName) bookmarks: \(error.localizedDescription)"
                Log.shared.write("[sync] write \(side.rawValue) failed: \(error.localizedDescription)")
            }
        }

        let changed = advanceState(&state.items, merge: merge, written: written)
        for side in newSides where includedSides.contains(side) {
            guard out.pending[side] == nil, !failedWrites.contains(side) else { continue }
            if side == .chrome && delegatedChrome { continue }
            state.initializedSides?.insert(side)
        }

        out.safariCount = safariDocument.snapshot.count
        out.chromeCount = chromeDocument?.snapshot.count ?? chromeSnapshot.count
        out.braveCount = braveDocument?.snapshot.count ?? braveSnapshot?.count ?? 0

        state.lastSync = Date()
        if changed { state.lastChange = Date() }
        stateStore.save(state)

        if delegatedChrome {
            pendingConfirmation = (merge, written, newSides)
        }

        let pendingText = out.pending
            .map { "\($0.key.displayName):\($0.value)" }
            .sorted()
            .joined(separator: " ")
        Log.shared.write(String(
            format: "[sync] %@ safari=%d chrome=%d brave=%d +%d -%d ~%d conflicts=%d pending=[%@] delegated=%d %.2fs%@",
            reason,
            out.safariCount,
            out.chromeCount,
            out.braveCount,
            out.added,
            out.removed,
            out.updated,
            out.conflicts,
            pendingText,
            out.chromeOps.removes.count + out.chromeOps.creates.count,
            Date().timeIntervalSince(started),
            out.error.map { " error=\($0)" } ?? ""
        ))

        return out
    }

    static func isRunning(_ side: Side) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == side.bundleID }
    }

    static func canReadSafari() -> Bool {
        (try? Data(contentsOf: Paths.safari)) != nil
    }

    static func touchExtensionHeartbeat() {
        Paths.ensureDirectories()
        try? Data().write(to: Paths.extensionHeartbeat)
    }

    static func extensionActive() -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: Paths.extensionHeartbeat.path),
              let date = attributes[.modificationDate] as? Date else { return false }
        return Date().timeIntervalSince(date) < 180
    }

    static func readExtensionStatus() -> ExtensionStatus? {
        guard let data = try? Data(contentsOf: Paths.extensionStatus) else { return nil }
        return try? JSONDecoder().decode(ExtensionStatus.self, from: data)
    }

    static func writeExtensionStatus(_ outcome: SyncOutcome) {
        let status = ExtensionStatus(
            lastSync: outcome.at,
            safariCount: outcome.safariCount,
            chromeCount: outcome.chromeCount,
            pendingSafari: outcome.pending[.safari] ?? 0,
            error: outcome.error,
            braveCount: outcome.braveCount,
            pendingBrave: outcome.pending[.brave]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(status) else { return }
        try? AtomicFile.write(data, to: Paths.extensionStatus, mode: 0o600)
    }
}
