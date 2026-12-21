import Foundation
import Darwin

struct ChromeRemoveOp: Codable, Equatable {
    var url: String
    var key: String
}

struct ChromeCreateOp: Codable, Equatable {
    var url: String
    var title: String
    var root: String
    var folders: [String]
    var key: String
}

struct ChromeOps: Codable, Equatable {
    var removes: [ChromeRemoveOp] = []
    var creates: [ChromeCreateOp] = []
    var isEmpty: Bool { removes.isEmpty && creates.isEmpty }
}

struct ExtensionStatus: Codable {
    var lastSync: Date
    var safariCount: Int
    var chromeCount: Int
    var pendingSafari: Int
    var error: String?
    var braveCount: Int?
    var pendingBrave: Int?
}

/// Parses the tree returned by `chrome.bookmarks.getTree()` into the same shape
/// the file reader produces, so both sources feed the merge engine identically.
enum ChromeTree {
    static func snapshot(from tree: [[String: Any]]) -> SideSnapshot {
        var bookmarks: [String: Bookmark] = [:]
        var duplicates = 0

        guard let root = tree.first, let children = root["children"] as? [[String: Any]] else {
            return SideSnapshot(side: .chrome, bookmarks: [:], duplicates: 0, mtime: Date())
        }

        for child in children {
            guard let id = child["id"] as? String,
                  let kind: Root = (id == "1" ? .bar : (id == "2" ? .menu : nil)),
                  let kids = child["children"] as? [[String: Any]] else { continue }
            walk(kids, root: kind, folders: [], into: &bookmarks, duplicates: &duplicates)
        }

        return SideSnapshot(side: .chrome, bookmarks: bookmarks, duplicates: duplicates, mtime: Date())
    }

    private static func walk(_ nodes: [[String: Any]], root: Root, folders: [String],
                             into out: inout [String: Bookmark], duplicates: inout Int) {
        for node in nodes {
            if let url = node["url"] as? String, !url.isEmpty {
                let bookmark = Bookmark(url: url,
                                        title: (node["title"] as? String) ?? "",
                                        root: root,
                                        folders: folders)
                if out[bookmark.key] != nil {
                    duplicates += 1
                } else {
                    out[bookmark.key] = bookmark
                }
            } else if let kids = node["children"] as? [[String: Any]] {
                let name = (node["title"] as? String) ?? ""
                walk(kids, root: root, folders: folders + (name.isEmpty ? [] : [name]),
                     into: &out, duplicates: &duplicates)
            }
        }
    }
}

enum FileLock {
    static func withLock<T>(_ body: () -> T) -> T {
        Paths.ensureDirectories()
        let descriptor = open(Paths.lock.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { return body() }
        flock(descriptor, LOCK_EX)
        defer {
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
        return body()
    }
}
