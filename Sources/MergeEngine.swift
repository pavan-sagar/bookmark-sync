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

/// Three-way merge between the last synced state and every browser snapshot.
///
/// - A bookmark present on one side only and not in `last` is new: copy it.
/// - A bookmark in `last` but gone from an already-synced side was deleted
///   there: delete it on the other sides.
/// - A bookmark present on several sides but different from `last` was edited:
///   take the edit. If several sides changed differently, the newest file wins.
/// - A newly added browser (in `newSides`) starts as a union: its missing
///   bookmarks are copied in rather than treated as deletions. Existing synced
///   values win over stale copies in the new browser.
func mergeBookmarks(last: [String: StateItem],
                    snapshots: [SideSnapshot],
                    newSides: Set<Side> = []) -> MergeResult {
    var result = MergeResult()
    result.collapsed = snapshots.reduce(0) { $0 + $1.duplicates }

    let bySide = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.side, $0) })
    let sides = snapshots.map(\.side)
    let oldSides = sides.filter { !newSides.contains($0) }
    let newSideList = sides.filter { newSides.contains($0) }

    let keys = Set(last.keys).union(snapshots.flatMap { $0.bookmarks.keys })
    for key in keys.sorted() {
        let previous = last[key]

        if previous == nil {
            let present = sides.compactMap { side in
                bySide[side]?.bookmarks[key].map { (side: side, bookmark: $0) }
            }
            guard !present.isEmpty else { continue }

            let winner: Bookmark
            if Set(present.map { $0.bookmark.stateItem }).count == 1 {
                winner = present[0].bookmark
            } else {
                winner = newestBookmark(present, snapshots: bySide)
                result.conflicts.append(key)
            }
            result.desired[key] = winner
            for side in sides where bySide[side]?.bookmarks[key]?.stateItem != winner.stateItem {
                result.mutations.append(PlannedMutation(side: side, key: key, action: .put(winner)))
            }
            continue
        }

        let oldPresent = oldSides.compactMap { side in
            bySide[side]?.bookmarks[key].map { (side: side, bookmark: $0) }
        }
        if oldSides.contains(where: { bySide[$0]?.bookmarks[key] == nil }) {
            result.absent.insert(key)
            for side in sides {
                if let bookmark = bySide[side]?.bookmarks[key] {
                    result.mutations.append(PlannedMutation(side: side, key: key, action: .remove(url: bookmark.url)))
                }
            }
            continue
        }

        guard let fallback = oldPresent.first else { continue }

        let base: Bookmark
        if oldPresent.allSatisfy({ $0.bookmark.stateItem == previous }) {
            base = fallback.bookmark
        } else {
            let changed = oldPresent.filter { $0.bookmark.stateItem != previous }
            if Set(changed.map { $0.bookmark.stateItem }).count <= 1 {
                base = changed[0].bookmark
            } else {
                base = newestBookmark(changed, snapshots: bySide)
                result.conflicts.append(key)
            }
        }
        result.desired[key] = base

        for (side, bookmark) in oldPresent where bookmark.stateItem != base.stateItem {
            result.mutations.append(PlannedMutation(side: side, key: key, action: .put(base)))
        }

        for side in newSideList {
            let current = bySide[side]?.bookmarks[key]
            guard current?.stateItem != base.stateItem else { continue }
            if let current = current, current.stateItem != previous {
                result.conflicts.append(key)
            }
            result.mutations.append(PlannedMutation(side: side, key: key, action: .put(base)))
        }
    }

    return result
}

func newerBookmark(_ a: Bookmark, _ b: Bookmark, _ aTime: Date?, _ bTime: Date?) -> Bookmark {
    let aDate = aTime ?? .distantPast
    let bDate = bTime ?? .distantPast
    return bDate > aDate ? b : a
}

func newestBookmark(_ candidates: [(side: Side, bookmark: Bookmark)],
                    snapshots: [Side: SideSnapshot]) -> Bookmark {
    var winner = candidates[0]
    for candidate in candidates.dropFirst() {
        let winnerTime = snapshots[winner.side]?.mtime ?? .distantPast
        let candidateTime = snapshots[candidate.side]?.mtime ?? .distantPast
        if candidateTime > winnerTime { winner = candidate }
    }
    return winner.bookmark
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
