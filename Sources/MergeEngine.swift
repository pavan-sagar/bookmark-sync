import Foundation

enum Action: Equatable {
    case put(Bookmark)
    case remove(url: String)
}

struct PlannedMutation: Equatable {
    var side: Side
    var key: String
    var action: Action
}

struct MergeResult {
    var mutations: [PlannedMutation] = []
    var desired: [String: Bookmark] = [:]
    var absent: Set<String> = []
    var conflicts: [String] = []
    var collapsed: Int = 0
}

/// Three-way merge between the last synced state and the two current snapshots.
///
/// - A bookmark present on one side only and not in `last` is new: copy it.
/// - A bookmark in `last` but gone from one side was deleted there: delete it
///   on the other side.
/// - A bookmark present on both sides but different from `last` was edited:
///   take the edit. If both sides changed, the more recently written file wins.
func mergeBookmarks(last: [String: StateItem],
                    safari: SideSnapshot,
                    chrome: SideSnapshot) -> MergeResult {
    var result = MergeResult()
    result.collapsed = safari.duplicates + chrome.duplicates

    let keys = Set(last.keys).union(safari.bookmarks.keys).union(chrome.bookmarks.keys)
    for key in keys.sorted() {
        let previous = last[key]
        let safariBookmark = safari.bookmarks[key]
        let chromeBookmark = chrome.bookmarks[key]

        if previous == nil {
            if let bs = safariBookmark, let bc = chromeBookmark {
                if bs.stateItem == bc.stateItem {
                    result.desired[key] = bs
                } else {
                    let winner = newerBookmark(bs, bc, safari.mtime, chrome.mtime)
                    result.desired[key] = winner
                    result.conflicts.append(key)
                    if winner.stateItem == bs.stateItem {
                        result.mutations.append(PlannedMutation(side: .chrome, key: key, action: .put(winner)))
                    } else {
                        result.mutations.append(PlannedMutation(side: .safari, key: key, action: .put(winner)))
                    }
                }
            } else if let bs = safariBookmark {
                result.desired[key] = bs
                result.mutations.append(PlannedMutation(side: .chrome, key: key, action: .put(bs)))
            } else if let bc = chromeBookmark {
                result.desired[key] = bc
                result.mutations.append(PlannedMutation(side: .safari, key: key, action: .put(bc)))
            }
            continue
        }

        if safariBookmark == nil && chromeBookmark == nil {
            result.absent.insert(key)
            continue
        }

        if let bs = safariBookmark, chromeBookmark == nil {
            result.absent.insert(key)
            result.mutations.append(PlannedMutation(side: .safari, key: key, action: .remove(url: bs.url)))
            continue
        }

        if safariBookmark == nil, let bc = chromeBookmark {
            result.absent.insert(key)
            result.mutations.append(PlannedMutation(side: .chrome, key: key, action: .remove(url: bc.url)))
            continue
        }

        guard let bs = safariBookmark, let bc = chromeBookmark, let old = previous else { continue }

        if bs.stateItem == bc.stateItem {
            result.desired[key] = bs
            continue
        }

        let safariChanged = bs.stateItem != old
        let chromeChanged = bc.stateItem != old

        if safariChanged && !chromeChanged {
            result.desired[key] = bs
            result.mutations.append(PlannedMutation(side: .chrome, key: key, action: .put(bs)))
        } else if chromeChanged && !safariChanged {
            result.desired[key] = bc
            result.mutations.append(PlannedMutation(side: .safari, key: key, action: .put(bc)))
        } else {
            let winner = newerBookmark(bs, bc, safari.mtime, chrome.mtime)
            result.desired[key] = winner
            result.conflicts.append(key)
            if winner.stateItem == bs.stateItem {
                result.mutations.append(PlannedMutation(side: .chrome, key: key, action: .put(winner)))
            } else {
                result.mutations.append(PlannedMutation(side: .safari, key: key, action: .put(winner)))
            }
        }
    }

    return result
}

func newerBookmark(_ a: Bookmark, _ b: Bookmark, _ aTime: Date?, _ bTime: Date?) -> Bookmark {
    let aDate = aTime ?? .distantPast
    let bDate = bTime ?? .distantPast
    return bDate > aDate ? b : a
}

/// Advance the synced snapshot only for bookmarks whose changes reached every
/// side they targeted. A deferred write must leave the old snapshot in place,
/// otherwise the next run would read the deletion as a fresh addition.
@discardableResult
func advanceState(_ items: inout [String: StateItem], merge: MergeResult, written: Set<Side>, failed: Set<String> = []) -> Bool {
    var changed = false
    let touched = Set(merge.mutations.map(\.key))
        .union(merge.desired.keys)
        .union(merge.absent)

    for key in touched {
        guard !failed.contains(key) else { continue }
        let sides = Set(merge.mutations.filter { $0.key == key }.map(\.side))
        guard sides.isSubset(of: written) else { continue }

        if let bookmark = merge.desired[key] {
            let item = bookmark.stateItem
            if items[key] != item {
                items[key] = item
                changed = true
            }
        } else if items.removeValue(forKey: key) != nil {
            changed = true
        }
    }

    return changed
}
