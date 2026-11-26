import Foundation

final class SafariDocument {
    private var root: NSMutableDictionary
    private let url: URL
    private var dirty = false
    private(set) var snapshot: SideSnapshot

    private init(root: NSMutableDictionary, url: URL, snapshot: SideSnapshot) {
        self.root = root
        self.url = url
        self.snapshot = snapshot
    }

    static func read(at url: URL) throws -> SafariDocument {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw SyncError.noAccess(url.path)
        }

        var format = PropertyListSerialization.PropertyListFormat.binary
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
        } catch {
            throw SyncError.malformed("Safari bookmarks file is not a valid plist")
        }
        guard let dictionary = object as? [String: Any] else {
            throw SyncError.malformed("Unexpected Safari bookmarks format")
        }

        let mutable = deepMutable(dictionary) as! NSMutableDictionary
        var mtime: Date?
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) {
            mtime = attributes[.modificationDate] as? Date
        }
        let snapshot = buildSnapshot(root: mutable, mtime: mtime)
        return SafariDocument(root: mutable, url: url, snapshot: snapshot)
    }

    func apply(_ actions: [Action]) {
        for action in actions {
            switch action {
            case .remove(let rawURL):
                let key = normalizeURL(rawURL)
                var removed = false
                while removeFirst(key: key) { removed = true }
                if removed { dirty = true }
            case .put(let bookmark):
                while removeFirst(key: bookmark.key) { }
                insert(bookmark)
                dirty = true
            }
        }
        if dirty {
            snapshot = Self.buildSnapshot(root: root, mtime: snapshot.mtime)
        }
    }

    func write() throws {
        guard dirty else { return }
        let data = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        try AtomicFile.backup(url, prefix: "safari")
        try AtomicFile.write(data, to: url, mode: 0o644)
        dirty = false
    }

    // MARK: - Reading

    static func buildSnapshot(root: NSMutableDictionary, mtime: Date?) -> SideSnapshot {
        var bookmarks: [String: Bookmark] = [:]
        var duplicates = 0

        guard let children = root["Children"] as? NSMutableArray else {
            return SideSnapshot(side: .safari, bookmarks: [:], duplicates: 0, mtime: mtime)
        }

        for child in children {
            guard let node = child as? NSMutableDictionary,
                  let kind = rootKind(forTitle: safariTitle(node)),
                  let kids = node["Children"] as? NSMutableArray else { continue }
            walk(kids, root: kind, folders: [], into: &bookmarks, duplicates: &duplicates)
        }

        return SideSnapshot(side: .safari, bookmarks: bookmarks, duplicates: duplicates, mtime: mtime)
    }

    private static func walk(_ array: NSMutableArray, root: Root, folders: [String],
                             into out: inout [String: Bookmark], duplicates: inout Int) {
        for child in array {
            guard let node = child as? NSMutableDictionary else { continue }
            if let urlString = node["URLString"] as? String, !urlString.isEmpty {
                let bookmark = Bookmark(url: urlString, title: safariTitle(node), root: root, folders: folders)
                if out[bookmark.key] != nil {
                    duplicates += 1
                } else {
                    out[bookmark.key] = bookmark
                }
            } else if let kids = node["Children"] as? NSMutableArray {
                let name = safariTitle(node)
                walk(kids, root: root, folders: folders + (name.isEmpty ? [] : [name]),
                     into: &out, duplicates: &duplicates)
            }
        }
    }

    static func safariTitle(_ node: NSMutableDictionary) -> String {
        if let uri = node["URIDictionary"] as? NSDictionary,
           let title = uri["title"] as? String, !title.isEmpty {
            return title
        }
        if let title = node["Title"] as? String, !title.isEmpty {
            return title
        }
        return ""
    }

    static func rootKind(forTitle title: String) -> Root? {
        let normalized = title.lowercased().replacingOccurrences(of: " ", with: "")
        if normalized == "bookmarksbar" || normalized == "bookmarkstoolbar" || normalized == "favoritesbar" {
            return .bar
        }
        if normalized == "bookmarksmenu" {
            return .menu
        }
        return nil
    }

    // MARK: - Writing

    private func existingRootArray(_ kind: Root) -> NSMutableArray? {
        guard let children = root["Children"] as? NSMutableArray else { return nil }
        for child in children {
            guard let node = child as? NSMutableDictionary,
                  let nodeKind = Self.rootKind(forTitle: Self.safariTitle(node)),
                  nodeKind == kind,
                  let kids = node["Children"] as? NSMutableArray else { continue }
            return kids
        }
        return nil
    }

    private func ensureRootArray(_ kind: Root) -> NSMutableArray {
        if let existing = existingRootArray(kind) { return existing }

        let node = NSMutableDictionary()
        node["WebBookmarkType"] = "WebBookmarkTypeList"
        node["WebBookmarkUUID"] = UUID().uuidString
        node["Title"] = kind == .bar ? "BookmarksBar" : "BookmarksMenu"
        let kids = NSMutableArray()
        node["Children"] = kids

        if root["Children"] == nil {
            root["Children"] = NSMutableArray()
        }
        (root["Children"] as! NSMutableArray).add(node)
        return kids
    }

    private func removeFirst(key: String) -> Bool {
        for kind in [Root.bar, Root.menu] {
            if let array = existingRootArray(kind), removeFirst(in: array, key: key) {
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
            if let urlString = node["URLString"] as? String,
               normalizeURL(urlString) == key {
                array.removeObject(at: index)
                return true
            }
            if let kids = node["Children"] as? NSMutableArray,
               removeFirst(in: kids, key: key) {
                return true
            }
            index += 1
        }
        return false
    }

    private func insert(_ bookmark: Bookmark) {
        let array = ensureRootArray(bookmark.root)
        let folder = ensureFolders(bookmark.folders, in: array)
        folder.add(makeLeaf(url: bookmark.url, title: bookmark.title))
    }

    private func ensureFolders(_ names: [String], in base: NSMutableArray) -> NSMutableArray {
        var current = base
        for name in names {
            var match: NSMutableDictionary?
            for child in current {
                guard let node = child as? NSMutableDictionary,
                      node["URLString"] == nil,
                      let kids = node["Children"] as? NSMutableArray,
                      Self.safariTitle(node).caseInsensitiveCompare(name) == .orderedSame else { continue }
                match = node
                _ = kids
                break
            }
            if let node = match, let kids = node["Children"] as? NSMutableArray {
                current = kids
            } else {
                let folder = NSMutableDictionary()
                folder["WebBookmarkType"] = "WebBookmarkTypeList"
                folder["WebBookmarkUUID"] = UUID().uuidString
                folder["Title"] = name
                let kids = NSMutableArray()
                folder["Children"] = kids
                current.add(folder)
                current = kids
            }
        }
        return current
    }

    private func makeLeaf(url: String, title: String) -> NSMutableDictionary {
        let node = NSMutableDictionary()
        node["WebBookmarkType"] = "WebBookmarkTypeLeaf"
        node["WebBookmarkUUID"] = UUID().uuidString
        node["URLString"] = url
        let uri = NSMutableDictionary()
        uri["title"] = title
        node["URIDictionary"] = uri
        return node
    }
}
