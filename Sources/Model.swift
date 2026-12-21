import Foundation

enum Side: String, Codable, CaseIterable {
    case safari
    case chrome
    case brave

    var displayName: String {
        switch self {
        case .safari: return "Safari"
        case .chrome: return "Chrome"
        case .brave: return "Brave"
        }
    }

    var bundleID: String {
        switch self {
        case .safari: return "com.apple.Safari"
        case .chrome: return "com.google.Chrome"
        case .brave: return "com.brave.Browser"
        }
    }
}

enum Root: String, Codable {
    case bar
    case menu

    var displayName: String { self == .bar ? "Bookmarks bar" : "Other bookmarks" }
}

struct Bookmark: Equatable {
    var url: String
    var title: String
    var root: Root
    var folders: [String]

    var key: String { normalizeURL(url) }
    var stateItem: StateItem { StateItem(title: title, root: root, folders: folders) }
    var displayPath: String { ([root.displayName] + folders).joined(separator: " / ") }
}

struct StateItem: Codable, Hashable {
    var title: String
    var root: Root
    var folders: [String]
}

struct SideSnapshot {
    var side: Side
    var bookmarks: [String: Bookmark]
    var duplicates: Int
    var mtime: Date?

    var count: Int { bookmarks.count }
}

struct State: Codable {
    var version: Int = 1
    var items: [String: StateItem] = [:]
    var initializedSides: Set<Side>?
    var lastSync: Date?
    var lastChange: Date?
}

func normalizeURL(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    guard var components = URLComponents(string: trimmed),
          let scheme = components.scheme, !scheme.isEmpty else {
        return trimmed
    }
    let lowered = scheme.lowercased()
    components.scheme = lowered
    if let host = components.host, !host.isEmpty { components.host = host.lowercased() }
    if (lowered == "http" && components.port == 80) || (lowered == "https" && components.port == 443) {
        components.port = nil
    }
    if components.path == "/" { components.path = "" }
    return components.string ?? trimmed
}

enum SyncError: LocalizedError {
    case noAccess(String)
    case malformed(String)

    var errorDescription: String? {
        switch self {
        case .noAccess(let path): return "No permission to read \(path)"
        case .malformed(let message): return message
        }
    }
}

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let support = home.appendingPathComponent("Library/Application Support/BookmarkSync", isDirectory: true)
    static let backups = support.appendingPathComponent("backups", isDirectory: true)
    static let state = support.appendingPathComponent("state.json")
    static let logs = home.appendingPathComponent("Library/Logs/BookmarkSync", isDirectory: true)
    static let log = logs.appendingPathComponent("sync.log")
    static let lock = support.appendingPathComponent("sync.lock")
    static let controlSocket = support.appendingPathComponent("control.sock")
    static let extensionHeartbeat = support.appendingPathComponent("extension.heartbeat")
    static let extensionStatus = support.appendingPathComponent("extension-status.json")
    static let safari = home.appendingPathComponent("Library/Safari/Bookmarks.plist")
    static let chrome = home.appendingPathComponent("Library/Application Support/Google/Chrome/Default/Bookmarks")
    static let brave = home.appendingPathComponent("Library/Application Support/BraveSoftware/Brave-Browser/Default/Bookmarks")

    static func ensureDirectories() {
        let fm = FileManager.default
        try? fm.createDirectory(at: support, withIntermediateDirectories: true)
        try? fm.createDirectory(at: backups, withIntermediateDirectories: true)
        try? fm.createDirectory(at: logs, withIntermediateDirectories: true)
    }
}

func deepMutable(_ value: Any) -> Any {
    if let dictionary = value as? NSDictionary {
        let out = NSMutableDictionary()
        for (key, item) in dictionary { out[key] = deepMutable(item) }
        return out
    }
    if let array = value as? NSArray {
        let out = NSMutableArray()
        for item in array { out.add(deepMutable(item)) }
        return out
    }
    return value
}

func relativeTime(_ date: Date?) -> String {
    guard let date = date else { return "never" }
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .full
    return formatter.localizedString(for: date, relativeTo: Date())
}

func chromeTime() -> String {
    let value = (Date().timeIntervalSince1970 + 978_307_200.0) * 1_000_000.0
    return String(Int64(value))
}

enum Preferences {
    private static let pausedKey = "paused"

    static var paused: Bool {
        get { UserDefaults.standard.bool(forKey: pausedKey) }
        set { UserDefaults.standard.set(newValue, forKey: pausedKey) }
    }
}
