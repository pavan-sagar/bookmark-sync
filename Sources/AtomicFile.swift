import Foundation

enum AtomicFile {
    static func write(_ data: Data, to url: URL, mode: Int) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        try data.write(to: temporary)
        try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: temporary.path)

        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } catch {
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: temporary, to: url)
        }
    }

    static func backup(_ url: URL, prefix: String) throws {
        if ProcessInfo.processInfo.environment["BOOKMARKSYNC_NO_BACKUP"] == "1" { return }
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        try fm.createDirectory(at: Paths.backups, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let ext = url.pathExtension.isEmpty ? "bak" : url.pathExtension
        let destination = Paths.backups.appendingPathComponent("\(prefix)-\(formatter.string(from: Date())).\(ext)")
        try? fm.copyItem(at: url, to: destination)
        prune(prefix: prefix, ext: ext, keep: 20)
    }

    private static func prune(prefix: String, ext: String, keep: Int) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: Paths.backups,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let matching = files
            .filter { $0.lastPathComponent.hasPrefix("\(prefix)-") && $0.pathExtension == ext }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }

        for old in matching.dropFirst(keep) {
            try? fm.removeItem(at: old)
        }
    }
}
