import Foundation

/// Best-effort detection of Chrome's own bookmark sync.
///
/// Chrome keeps its synced account state in a LevelDB that cannot be read
/// safely, so this uses the signals that are available: a signed-in account, a
/// non-empty `sync_metadata` blob in the bookmark file, and the recorded status
/// for the bookmarks data type.
enum ChromeSync {
    struct Status {
        var signedIn: Bool
        var bookmarksSynced: Bool
        var hasSyncMetadata: Bool

        var active: Bool { signedIn && (bookmarksSynced || hasSyncMetadata) }
    }

    static func status() -> Status {
        let profile = Paths.chrome.deletingLastPathComponent()
        let chromeRoot = profile.deletingLastPathComponent()

        var signedIn = false
        if let data = try? Data(contentsOf: chromeRoot.appendingPathComponent("Local State")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let signin = json["signin"] as? [String: Any],
           let accounts = signin["active_accounts"] as? [String: Any] {
            signedIn = !accounts.isEmpty
        }

        var bookmarksSynced = false
        if let data = try? Data(contentsOf: profile.appendingPathComponent("Preferences")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let sync = json["sync"] as? [String: Any],
           let types = sync["data_type_status_for_sync_to_signin"] as? [String: Any],
           let bookmarks = types["bookmarks"] as? Bool {
            bookmarksSynced = bookmarks
        }

        var hasSyncMetadata = false
        if let data = try? Data(contentsOf: Paths.chrome),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let metadata = json["sync_metadata"] as? String {
            hasSyncMetadata = !metadata.isEmpty
        }

        return Status(signedIn: signedIn,
                      bookmarksSynced: bookmarksSynced,
                      hasSyncMetadata: hasSyncMetadata)
    }
}
