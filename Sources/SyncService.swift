import AppKit

struct SyncOutcome {
    var at = Date()
    var reason = ""
    var safariCount = 0
    var chromeCount = 0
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

    var pendingSide: Side? {
        if let count = pending[.safari], count > 0 { return .safari }
        if let count = pending[.chrome], count > 0 { return .chrome }
        return nil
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
    private var pendingConfirmation: (merge: MergeResult, written: Set<Side>)?
    private let serial = DispatchQueue(label: "com.pavansagar.bookmarksync.service")

    init() {
        Paths.ensureDirectories()
        state = stateStore.load()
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
                if status.pendingSafari > 0 { out.pending[.safari] = status.pendingSafari }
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
        }

        out.safariCount = safariDocument.snapshot.count
        out.chromeCount = chromeSnapshot.count

        let merge = mergeBookmarks(last: state.items,
                                   safari: safariDocument.snapshot,
                                   chrome: chromeSnapshot)
        out.conflicts = merge.conflicts.count

        var writable: Set<Side> = []
        if !Self.isRunning(.safari) { writable.insert(.safari) }

        var delegatedChrome = false
        switch chromeSource {
        case .file:
            if !Self.isRunning(.chrome) { writable.insert(.chrome) }
        case .extensionHost:
            writable.insert(.chrome)
            delegatedChrome = true
        }

        for mutation in merge.mutations {
            let snapshot = mutation.side == .safari ? safariDocument.snapshot : chromeSnapshot
            let existed = snapshot.bookmarks[mutation.key] != nil
            switch mutation.action {
            case .put:
                if existed { out.updated += 1 } else { out.added += 1 }
            case .remove:
                out.removed += 1
            }
        }

        for side in Side.allCases where !writable.contains(side) {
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
            }
        }

        var written: Set<Side> = []
        for side in modified {
            do {
                switch side {
                case .safari: try safariDocument.write()
                case .chrome: try chromeDocument?.write()
                }
                written.insert(side)
            } catch {
                out.error = "Couldn't write \(side.displayName) bookmarks: \(error.localizedDescription)"
                Log.shared.write("[sync] write \(side.rawValue) failed: \(error.localizedDescription)")
            }
        }

        let changed = advanceState(&state.items, merge: merge, written: written)

        out.safariCount = safariDocument.snapshot.count
        out.chromeCount = chromeDocument?.snapshot.count ?? chromeSnapshot.count

        state.lastSync = Date()
        if changed { state.lastChange = Date() }
        stateStore.save(state)

        if delegatedChrome {
            pendingConfirmation = (merge, written)
        }

        let pendingText = out.pending
            .map { "\($0.key.displayName):\($0.value)" }
            .sorted()
            .joined(separator: " ")
        Log.shared.write(String(
            format: "[sync] %@ safari=%d chrome=%d +%d -%d ~%d conflicts=%d pending=[%@] delegated=%d %.2fs%@",
            reason,
            out.safariCount,
            out.chromeCount,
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
            error: outcome.error
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(status) else { return }
        try? AtomicFile.write(data, to: Paths.extensionStatus, mode: 0o600)
    }
}
