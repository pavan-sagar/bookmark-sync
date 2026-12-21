import Foundation

final class ChromeDocument {
    private var root: NSMutableDictionary
    private let url: URL
    private let side: Side
    private var dirty = false
    private(set) var snapshot: SideSnapshot

    private init(root: NSMutableDictionary, url: URL, side: Side, snapshot: SideSnapshot) {
        self.root = root
        self.url = url
        self.side = side
        self.snapshot = snapshot
    }

    static func read(at url: URL, side: Side = .chrome) throws -> ChromeDocument {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw SyncError.noAccess(url.path)
        }

        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw SyncError.malformed("\(side.displayName) bookmarks file is not valid JSON")
        }
        guard let dictionary = object as? [String: Any] else {
            throw SyncError.malformed("Unexpected \(side.displayName) bookmarks format")
        }

        let mutable = deepMutable(dictionary) as! NSMutableDictionary
        var mtime: Date?
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) {
            mtime = attributes[.modificationDate] as? Date
        }
        let snapshot = buildSnapshot(root: mutable, mtime: mtime, side: side)
        return ChromeDocument(root: mutable, url: url, side: side, snapshot: snapshot)
    }

    func apply(_ actions: [Action]) {
        for action in actions {
            switch action {
            case .remove(let rawURL):
                let key = normalizeURL(rawURL)
                while removeFirst(key: key) { dirty = true }
            case .put(let bookmark):
                while removeFirst(key: bookmark.key) { dirty = true }
                let parent = ensureFolder(bookmark.folders, rootKind: bookmark.root)
                parent.add(makeURLNode(bookmark, id: newID()))
                touchRoot(bookmark.root)
                dirty = true
            }
        }
        if dirty {
            snapshot = Self.buildSnapshot(root: root, mtime: snapshot.mtime, side: side)
        }
    }

    func write() throws {
        guard dirty else { return }
        root["checksum"] = ChromeChecksum.md5(root)
        if root["checksum_sha256"] != nil {
            root["checksum_sha256"] = ChromeChecksum.sha256(root)
        }
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try AtomicFile.backup(url, prefix: side.rawValue)
        try AtomicFile.write(data, to: url, mode: 0o600)
        dirty = false
    }

    // MARK: - Reading

    static func buildSnapshot(root: NSMutableDictionary, mtime: Date?, side: Side = .chrome) -> SideSnapshot {
        var bookmarks: [String: Bookmark] = [:]
        var duplicates = 0

        guard let roots = root["roots"] as? NSMutableDictionary else {
            return SideSnapshot(side: side, bookmarks: [:], duplicates: 0, mtime: mtime)
        }

        let mapping: [(String, Root)] = [("bookmark_bar", .bar), ("other", .menu)]
        for (name, kind) in mapping {
            guard let node = roots[name] as? NSMutableDictionary,
                  let children = node["children"] as? NSMutableArray else { continue }
            walk(children, root: kind, folders: [], into: &bookmarks, duplicates: &duplicates)
        }

        return SideSnapshot(side: side, bookmarks: bookmarks, duplicates: duplicates, mtime: mtime)
    }

    private static func walk(_ array: NSMutableArray, root: Root, folders: [String],
                             into out: inout [String: Bookmark], duplicates: inout Int) {
        for child in array {
            guard let node = child as? NSMutableDictionary else { continue }
            let type = node["type"] as? String ?? ""
            if type == "url", let urlString = node["url"] as? String, !urlString.isEmpty {
                let bookmark = Bookmark(url: urlString,
                                        title: (node["name"] as? String) ?? "",
                                        root: root,
                                        folders: folders)
                if out[bookmark.key] != nil {
                    duplicates += 1
                } else {
                    out[bookmark.key] = bookmark
                }
            } else if let kids = node["children"] as? NSMutableArray {
                let name = (node["name"] as? String) ?? ""
                walk(kids, root: root, folders: folders + (name.isEmpty ? [] : [name]),
                     into: &out, duplicates: &duplicates)
            }
        }
    }

    // MARK: - Writing

    private func rootsDictionary() -> NSMutableDictionary? {
        root["roots"] as? NSMutableDictionary
    }

    private func rootNode(_ kind: Root) -> NSMutableDictionary? {
        rootsDictionary()?[kind == .bar ? "bookmark_bar" : "other"] as? NSMutableDictionary
    }

    private func newID() -> String {
        String(maxID() + 1)
    }

    private func maxID() -> Int {
        var maximum = 0
        func walk(_ node: NSMutableDictionary) {
            if let raw = node["id"] as? String, let value = Int(raw) {
                maximum = max(maximum, value)
            }
            if let kids = node["children"] as? NSMutableArray {
                for child in kids {
                    if let dictionary = child as? NSMutableDictionary { walk(dictionary) }
                }
            }
        }
        if let roots = rootsDictionary() {
            for value in roots.allValues {
                if let dictionary = value as? NSMutableDictionary { walk(dictionary) }
            }
        }
        return maximum
    }

    private func removeFirst(key: String) -> Bool {
        for kind in [Root.bar, Root.menu] {
            guard let node = rootNode(kind), let children = node["children"] as? NSMutableArray else { continue }
            if removeFirst(in: children, key: key) {
                touchRoot(kind)
                return true
            }
        }
        return false
    }

    private func removeFirst(in array: NSMutableArray, key: String) -> Bool {
        var index = 0
        while index < array.count {
            guard let node = array[index] as? NSMutableDictionary else {
                index += 1
                continue
            }
            if (node["type"] as? String) == "url",
               let urlString = node["url"] as? String,
               normalizeURL(urlString) == key {
                array.removeObject(at: index)
                return true
            }
            if let kids = node["children"] as? NSMutableArray,
               removeFirst(in: kids, key: key) {
                return true
            }
            index += 1
        }
        return false
    }

    private func ensureFolder(_ names: [String], rootKind kind: Root) -> NSMutableArray {
        guard let roots = rootsDictionary() else { return NSMutableArray() }
        let key = kind == .bar ? "bookmark_bar" : "other"

        var node: NSMutableDictionary
        if let existing = roots[key] as? NSMutableDictionary {
            node = existing
        } else {
            node = NSMutableDictionary()
            node["children"] = NSMutableArray()
            node["name"] = kind == .bar ? "Bookmarks bar" : "Other bookmarks"
            node["type"] = "folder"
            node["id"] = newID()
            node["guid"] = UUID().uuidString.lowercased()
            node["date_added"] = chromeTime()
            node["date_modified"] = chromeTime()
            node["date_last_used"] = "0"
            roots[key] = node
        }

        guard let children = node["children"] as? NSMutableArray else { return NSMutableArray() }
        var current = children
        for name in names {
            var match: NSMutableDictionary?
            for child in current {
                guard let candidate = child as? NSMutableDictionary,
                      (candidate["type"] as? String) == "folder",
                      let candidateName = candidate["name"] as? String,
                      candidateName.caseInsensitiveCompare(name) == .orderedSame,
                      let kids = candidate["children"] as? NSMutableArray else { continue }
                match = candidate
                _ = kids
                break
            }
            if let candidate = match, let kids = candidate["children"] as? NSMutableArray {
                current = kids
            } else {
                let folder = NSMutableDictionary()
                folder["children"] = NSMutableArray()
                folder["name"] = name
                folder["type"] = "folder"
                folder["id"] = newID()
                folder["guid"] = UUID().uuidString.lowercased()
                folder["date_added"] = chromeTime()
                folder["date_modified"] = chromeTime()
                folder["date_last_used"] = "0"
                current.add(folder)
                current = folder["children"] as! NSMutableArray
            }
        }
        return current
    }

    private func makeURLNode(_ bookmark: Bookmark, id: String) -> NSMutableDictionary {
        let node = NSMutableDictionary()
        node["type"] = "url"
        node["name"] = bookmark.title
        node["url"] = bookmark.url
        node["id"] = id
        node["guid"] = UUID().uuidString.lowercased()
        node["date_added"] = chromeTime()
        node["date_last_used"] = "0"
        return node
    }

    private func touchRoot(_ kind: Root) {
        rootNode(kind)?["date_modified"] = chromeTime()
    }
}
