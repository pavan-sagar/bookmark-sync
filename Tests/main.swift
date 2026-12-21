import Foundation

var failures = 0

func expect(_ condition: Bool, _ message: String) {
    if condition {
        print("ok   \(message)")
    } else {
        failures += 1
        print("FAIL \(message)")
    }
}

func tempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("bookmarksync-tests-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func snapshot(_ side: Side, _ bookmarks: [Bookmark], mtime: Date? = Date()) -> SideSnapshot {
    var map: [String: Bookmark] = [:]
    for bookmark in bookmarks { map[bookmark.key] = bookmark }
    return SideSnapshot(side: side, bookmarks: map, duplicates: 0, mtime: mtime)
}

func bookmark(_ url: String, _ title: String, _ root: Root = .bar, _ folders: [String] = []) -> Bookmark {
    Bookmark(url: url, title: title, root: root, folders: folders)
}

func mergeBookmarks(last: [String: StateItem], safari: SideSnapshot, chrome: SideSnapshot) -> MergeResult {
    mergeBookmarks(last: last, snapshots: [safari, chrome])
}

// Integration helper: apply two bookmarks to a scratch Chrome profile.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--apply-demo" {
    let file = URL(fileURLWithPath: CommandLine.arguments[2])
    let document = try! ChromeDocument.read(at: file)
    document.apply([
        .put(bookmark("https://example.com/one", "Example One")),
        .put(bookmark("https://example.com/two", "Example Two", .menu, ["Folder"]))
    ])
    try! document.write()
    print("applied demo bookmarks to \(file.path)")
    exit(0)
}

// Integration helper: print the checksum Chrome would compute for a file.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--checksum" {
    let data = try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
    let object = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    let root = deepMutable(object) as! NSMutableDictionary
    print(ChromeChecksum.md5(root))
    exit(0)
}

// MARK: - URL normalisation

expect(normalizeURL("https://Example.COM/") == "https://example.com", "normalizes host case and trailing slash")
expect(normalizeURL("  https://a.example/x  ") == "https://a.example/x", "trims whitespace")
expect(normalizeURL("https://a.example:443/x") == "https://a.example/x", "drops default port")
expect(normalizeURL("mailto:someone@example.com") == "mailto:someone@example.com", "keeps non-http schemes")

// MARK: - Merge engine

let a = bookmark("https://a.example", "A")
let b = bookmark("https://b.example", "B")
let oldA = a.stateItem

do {
    let result = mergeBookmarks(last: [:], safari: snapshot(.safari, [a]), chrome: snapshot(.chrome, []))
    expect(result.mutations.contains { $0.side == .chrome && $0.key == a.key },
           "first run copies a new Safari bookmark to Chrome")
    expect(result.desired[a.key] != nil, "first run keeps the bookmark")
}

do {
    let result = mergeBookmarks(last: [a.key: oldA], safari: snapshot(.safari, [a]), chrome: snapshot(.chrome, [a]))
    expect(result.mutations.isEmpty, "identical sides produce no work")
}

do {
    let result = mergeBookmarks(last: [a.key: oldA], safari: snapshot(.safari, [a, b]), chrome: snapshot(.chrome, [a]))
    expect(result.mutations.count == 1 && result.mutations[0].side == .chrome && result.mutations[0].key == b.key,
           "new bookmark on Safari is copied to Chrome")
}

do {
    let result = mergeBookmarks(last: [a.key: oldA], safari: snapshot(.safari, []), chrome: snapshot(.chrome, [a]))
    expect(result.absent.contains(a.key), "deletion on Safari is recorded")
    expect(result.mutations.contains { $0.side == .chrome && $0.key == a.key },
           "deletion on Safari removes it from Chrome")
}

do {
    let result = mergeBookmarks(last: [a.key: oldA], safari: snapshot(.safari, []), chrome: snapshot(.chrome, []))
    expect(result.absent.contains(a.key), "deleting on both sides clears the state")
    expect(result.mutations.isEmpty, "deleting on both sides needs no writes")
}

do {
    let renamed = bookmark("https://a.example", "Renamed")
    let result = mergeBookmarks(last: [a.key: oldA], safari: snapshot(.safari, [renamed]), chrome: snapshot(.chrome, [a]))
    expect(result.mutations.count == 1 && result.mutations[0].side == .chrome,
           "title change on Safari updates Chrome")
}

do {
    let moved = bookmark("https://a.example", "A", .bar, ["Dev"])
    let result = mergeBookmarks(last: [a.key: oldA], safari: snapshot(.safari, [moved]), chrome: snapshot(.chrome, [a]))
    expect(result.mutations.count == 1 && result.mutations[0].side == .chrome,
           "folder move on Safari updates Chrome")
}

do {
    let safariVersion = bookmark("https://a.example", "Safari title")
    let chromeVersion = bookmark("https://a.example", "Chrome title")
    let old = Date(timeIntervalSince1970: 100)
    let result = mergeBookmarks(
        last: [a.key: oldA],
        safari: snapshot(.safari, [safariVersion], mtime: old),
        chrome: snapshot(.chrome, [chromeVersion], mtime: Date(timeIntervalSince1970: 200))
    )
    expect(result.mutations.count == 1 && result.mutations[0].side == .safari,
           "conflict: the newer Chrome file wins")
    expect(result.desired[a.key]?.title == "Chrome title", "conflict keeps the winning title")
}

do {
    let safariVersion = bookmark("https://a.example", "Safari title")
    let chromeVersion = bookmark("https://a.example", "Chrome title")
    let result = mergeBookmarks(
        last: [a.key: oldA],
        safari: snapshot(.safari, [safariVersion], mtime: Date(timeIntervalSince1970: 300)),
        chrome: snapshot(.chrome, [chromeVersion], mtime: Date(timeIntervalSince1970: 200))
    )
    expect(result.mutations.count == 1 && result.mutations[0].side == .chrome,
           "conflict: the newer Safari file wins")
}

do {
    let changed = bookmark("https://a.example", "Same")
    let result = mergeBookmarks(
        last: [a.key: oldA],
        safari: snapshot(.safari, [changed]),
        chrome: snapshot(.chrome, [changed])
    )
    expect(result.mutations.isEmpty, "both sides changing to the same value is a no-op")
}

do {
    let result = mergeBookmarks(last: [:], safari: snapshot(.safari, [a]), chrome: snapshot(.chrome, [b]))
    expect(result.mutations.count == 2, "first run merges both directions")
    expect(result.desired.count == 2, "first run keeps both bookmarks")
}

do {
    var items = [a.key: oldA]
    let merge = mergeBookmarks(last: items, safari: snapshot(.safari, []), chrome: snapshot(.chrome, [a]))
    advanceState(&items, merge: merge, written: [])
    expect(items[a.key] != nil, "a deferred deletion is not recorded as synced")
    advanceState(&items, merge: merge, written: [.chrome])
    expect(items[a.key] == nil, "a deletion is recorded once the write lands")
}

do {
    var items: [String: StateItem] = [:]
    let merge = mergeBookmarks(last: [:], safari: snapshot(.safari, [a]), chrome: snapshot(.chrome, []))
    advanceState(&items, merge: merge, written: [])
    expect(items[a.key] == nil, "a deferred addition is not recorded as synced")
    advanceState(&items, merge: merge, written: [.chrome])
    expect(items[a.key] != nil, "an addition is recorded once the write lands")
}

// MARK: - Safari document

do {
    let directory = tempDir()
    let file = directory.appendingPathComponent("Bookmarks.plist")
    let plist: [String: Any] = [
        "WebBookmarkFileVersion": 3,
        "WebBookmarkType": "WebBookmarkTypeList",
        "WebBookmarkUUID": "ROOT",
        "Children": [
            [
                "WebBookmarkType": "WebBookmarkTypeList",
                "Title": "BookmarksBar",
                "WebBookmarkUUID": "BAR",
                "Children": [
                    [
                        "WebBookmarkType": "WebBookmarkTypeLeaf",
                        "URLString": "https://a.example",
                        "WebBookmarkUUID": "A",
                        "URIDictionary": ["title": "A"]
                    ]
                ]
            ],
            [
                "WebBookmarkType": "WebBookmarkTypeList",
                "Title": "BookmarksMenu",
                "WebBookmarkUUID": "MENU",
                "Children": []
            ],
            [
                "WebBookmarkType": "WebBookmarkTypeList",
                "Title": "com.apple.ReadingList",
                "WebBookmarkUUID": "RL",
                "Children": [
                    [
                        "WebBookmarkType": "WebBookmarkTypeLeaf",
                        "URLString": "https://read.example",
                        "WebBookmarkUUID": "R",
                        "URIDictionary": ["title": "R"]
                    ]
                ]
            ]
        ]
    ]
    let data = try! PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    try! data.write(to: file)

    let document = try! SafariDocument.read(at: file)
    expect(document.snapshot.count == 1, "Safari reader skips the Reading List")
    expect(document.snapshot.bookmarks[a.key]?.root == .bar, "Safari reader maps the bookmarks bar")

    document.apply([
        .remove(url: "https://a.example"),
        .put(bookmark("https://b.example", "B", .bar, ["Dev"])),
        .put(bookmark("https://c.example", "C", .menu))
    ])
    try! document.write()

    let written = try! Data(contentsOf: file)
    var format = PropertyListSerialization.PropertyListFormat.binary
    let object = try! PropertyListSerialization.propertyList(from: written, options: [], format: &format)
    let dictionary = object as! [String: Any]
    expect(dictionary["WebBookmarkFileVersion"] as? Int == 3, "Safari writer preserves unknown keys")

    let children = dictionary["Children"] as! [[String: Any]]
    let bar = children.first { ($0["Title"] as? String) == "BookmarksBar" }!
    let barChildren = bar["Children"] as! [[String: Any]]
    let devFolder = barChildren.first { ($0["Title"] as? String) == "Dev" }!
    let devChildren = devFolder["Children"] as! [[String: Any]]
    expect(devChildren.contains { ($0["URLString"] as? String) == "https://b.example" }, "Safari writer adds a bookmark")
    expect(!barChildren.contains { ($0["URLString"] as? String) == "https://a.example" }, "Safari writer removes a bookmark")
    expect(barChildren.contains { ($0["Title"] as? String) == "Dev" }, "Safari writer creates folders")

    let readingList = children.first { ($0["Title"] as? String) == "com.apple.ReadingList" }!
    expect((readingList["Children"] as! [[String: Any]]).count == 1, "Safari writer leaves the Reading List alone")

    let reread = try! SafariDocument.read(at: file)
    expect(reread.snapshot.count == 2, "Safari round-trip keeps both new bookmarks")
}

do {
    let tree: [[String: Any]] = [[
        "id": "0", "title": "", "children": [
            ["id": "1", "title": "Bookmarks bar", "children": [
                ["id": "4", "title": "A", "url": "https://a.example"],
                ["id": "5", "title": "Dev", "children": [
                    ["id": "6", "title": "B", "url": "https://b.example"]
                ]]
            ]],
            ["id": "2", "title": "Other bookmarks", "children": []],
            ["id": "3", "title": "Mobile bookmarks", "children": [
                ["id": "7", "title": "Mobile", "url": "https://mobile.example"]
            ]]
        ]
    ]]
    let snapshot = ChromeTree.snapshot(from: tree)
    expect(snapshot.count == 2, "extension tree maps URL nodes and ignores mobile bookmarks")
    expect(snapshot.bookmarks[normalizeURL("https://b.example")]?.folders == ["Dev"],
           "extension tree keeps folder paths")
}

do {
    var items = [a.key: oldA]
    let merge = mergeBookmarks(last: items, safari: snapshot(.safari, []), chrome: snapshot(.chrome, [a]))
    advanceState(&items, merge: merge, written: [.chrome], failed: [a.key])
    expect(items[a.key] != nil, "a failed delegated deletion leaves the state alone")
    advanceState(&items, merge: merge, written: [.chrome])
    expect(items[a.key] == nil, "a successful delegated deletion advances the state")
}

// MARK: - Chrome checksum

do {
    let root = deepMutable([
        "roots": [
            "bookmark_bar": [
                "id": "1", "name": "Bookmarks bar", "type": "folder",
                "children": [
                    ["id": "4", "name": "Example", "type": "url", "url": "https://example.com/one"]
                ]
            ],
            "other": ["id": "2", "name": "Other bookmarks", "type": "folder", "children": []],
            "synced": ["id": "3", "name": "Mobile Bookmarks", "type": "folder", "children": []]
        ]
    ]) as! NSMutableDictionary
    expect(ChromeChecksum.md5(root) == "1df5c6a25c727cf81835ee5b0c84f091",
           "Chrome checksum matches Chrome's own algorithm")
}

// MARK: - Chrome document

do {
    let directory = tempDir()
    let file = directory.appendingPathComponent("Bookmarks")
    let json: [String: Any] = [
        "checksum": "abc",
        "version": 1,
        "sync_metadata": "keep-me",
        "roots": [
            "bookmark_bar": [
                "type": "folder", "id": "1", "name": "Bookmarks bar",
                "guid": "g1", "date_added": "1", "date_modified": "1",
                "date_last_used": "0", "children": []
            ],
            "other": [
                "type": "folder", "id": "2", "name": "Other bookmarks",
                "guid": "g2", "date_added": "1", "date_modified": "1",
                "date_last_used": "0", "children": []
            ],
            "synced": [
                "type": "folder", "id": "3", "name": "Mobile Bookmarks",
                "guid": "g3", "date_added": "1", "date_modified": "1",
                "date_last_used": "0", "children": []
            ]
        ]
    ]
    let data = try! JSONSerialization.data(withJSONObject: json, options: [])
    try! data.write(to: file)

    let document = try! ChromeDocument.read(at: file)
    expect(document.snapshot.count == 0, "Chrome reader starts empty")

    document.apply([
        .put(bookmark("https://b.example", "B", .bar, ["Dev"])),
        .put(bookmark("https://c.example", "C", .menu)),
        .put(bookmark("https://d.example", "D", .bar, ["Dev", "Deep"]))
    ])
    try! document.write()

    let written = try! Data(contentsOf: file)
    let dictionary = try! JSONSerialization.jsonObject(with: written, options: []) as! [String: Any]
    expect(dictionary["sync_metadata"] as? String == "keep-me", "Chrome writer preserves sync metadata")
    let checksum = dictionary["checksum"] as? String ?? ""
    expect(checksum.count == 32 && checksum.allSatisfy { $0.isHexDigit },
           "Chrome writer stores a real checksum")
    expect(checksum == ChromeChecksum.md5(deepMutable(dictionary) as! NSMutableDictionary),
           "Chrome checksum matches the written tree")

    let roots = dictionary["roots"] as! [String: Any]
    let bar = roots["bookmark_bar"] as! [String: Any]
    let barChildren = bar["children"] as! [[String: Any]]
    let devFolder = barChildren.first { ($0["name"] as? String) == "Dev" }!
    let devChildren = devFolder["children"] as! [[String: Any]]
    expect(devChildren.contains { ($0["url"] as? String) == "https://b.example" }, "Chrome writer adds a bookmark")
    expect(barChildren.contains { ($0["name"] as? String) == "Dev" }, "Chrome writer creates folders")

    func collectIDs(_ node: [String: Any]) -> [String] {
        var ids: [String] = []
        if let id = node["id"] as? String { ids.append(id) }
        for child in (node["children"] as? [[String: Any]]) ?? [] { ids.append(contentsOf: collectIDs(child)) }
        return ids
    }
    var allIDs: [String] = []
    for value in roots.values { allIDs.append(contentsOf: collectIDs(value as! [String: Any])) }
    expect(Set(allIDs).count == allIDs.count, "Chrome writer keeps ids unique")

    let reread = try! ChromeDocument.read(at: file)
    expect(reread.snapshot.count == 3, "Chrome round-trip keeps all three bookmarks")
    expect(reread.snapshot.bookmarks[normalizeURL("https://d.example")]?.folders == ["Dev", "Deep"],
           "Chrome round-trip keeps nested folders")
}

// MARK: - Three-way merge with Brave

do {
    let result = mergeBookmarks(
        last: [:],
        snapshots: [snapshot(.safari, [a]), snapshot(.chrome, [a]), snapshot(.brave, [b])]
    )
    expect(result.mutations.contains { $0.side == .safari && $0.key == b.key }
           && result.mutations.contains { $0.side == .chrome && $0.key == b.key },
           "a new Brave bookmark copies to Safari and Chrome")
}

do {
    let result = mergeBookmarks(
        last: [a.key: oldA],
        snapshots: [snapshot(.safari, []), snapshot(.chrome, [a]), snapshot(.brave, [a])]
    )
    expect(result.absent.contains(a.key), "deletion on Safari is recorded with Brave")
    expect(result.mutations.contains { $0.side == .chrome && $0.key == a.key }
           && result.mutations.contains { $0.side == .brave && $0.key == a.key },
           "deletion on Safari removes it from Chrome and Brave")
}

do {
    let result = mergeBookmarks(
        last: [a.key: oldA],
        snapshots: [snapshot(.safari, [a]), snapshot(.chrome, [a]), snapshot(.brave, [])],
        newSides: [.brave]
    )
    expect(!result.mutations.contains { $0.side == .safari || $0.side == .chrome },
           "onboarding Brave never deletes bookmarks from the other browsers")
    expect(result.mutations.contains { $0.side == .brave && $0.key == a.key },
           "onboarding Brave copies existing bookmarks into it")
    expect(result.desired[a.key] != nil, "onboarding Brave keeps existing synced bookmarks")
}

do {
    let stale = bookmark("https://a.example", "Brave old copy")
    let result = mergeBookmarks(
        last: [a.key: oldA],
        snapshots: [snapshot(.safari, [a]), snapshot(.chrome, [a]), snapshot(.brave, [stale])],
        newSides: [.brave]
    )
    expect(result.mutations.count == 1 && result.mutations[0].side == .brave,
           "onboarding Brave overwrites its differing copy with the synced version")
    expect(result.conflicts.contains(a.key), "onboarding Brave reports the differing copy as a conflict")
    expect(result.desired[a.key]?.title == "A", "onboarding Brave keeps the synced title")
}

do {
    let result = mergeBookmarks(
        last: [a.key: oldA],
        snapshots: [snapshot(.safari, [a]), snapshot(.chrome, [a]), snapshot(.brave, [])]
    )
    expect(result.mutations.contains { $0.side == .safari && $0.key == a.key }
           && result.mutations.contains { $0.side == .chrome && $0.key == a.key },
           "after onboarding, deletion on Brave removes it from Safari and Chrome")
}

do {
    let result = mergeBookmarks(
        last: [a.key: oldA],
        snapshots: [
            snapshot(.safari, [bookmark("https://a.example", "Safari")], mtime: Date(timeIntervalSince1970: 300)),
            snapshot(.chrome, [bookmark("https://a.example", "Chrome")], mtime: Date(timeIntervalSince1970: 200)),
            snapshot(.brave, [bookmark("https://a.example", "Brave")], mtime: Date(timeIntervalSince1970: 100))
        ]
    )
    expect(result.desired[a.key]?.title == "Safari", "three-way conflict: newest file wins")
    expect(result.mutations.contains { $0.side == .chrome && $0.key == a.key }
           && result.mutations.contains { $0.side == .brave && $0.key == a.key },
           "three-way conflict: the winner is written to the other two browsers")
}

// MARK: - Result

if failures > 0 {
    print("\n\(failures) test(s) failed")
    exit(1)
}
print("\nall tests passed")
