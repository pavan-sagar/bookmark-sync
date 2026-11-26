import Foundation

/// Native messaging host used by the Chrome extension.
///
/// Chrome launches this when the extension connects. It forwards the live
/// bookmark tree to the running BookmarkSync app over a local socket, then
/// passes the operations back for the extension to apply through Chrome's API.
/// Going through the app keeps the Full Disk Access grant in the process that
/// already has it.
enum NativeHost {
    static func run() -> Never {
        Paths.ensureDirectories()

        guard let request = readMessage(),
              (request["cmd"] as? String) == "sync",
              let tree = request["tree"] as? [[String: Any]] else {
            send(["cmd": "error", "message": "expected a sync request with a tree"])
            exit(1)
        }

        guard let client = ControlClient() else {
            send(["cmd": "error", "message": "BookmarkSync isn't running. Open it from the menu bar."])
            exit(0)
        }

        do {
            let ops = try client.sync(tree: tree)
            guard send(ops) else {
                client.close()
                exit(1)
            }

            var failed: [String] = []
            if let reply = readMessage(), (reply["cmd"] as? String) == "done" {
                failed = (reply["failed"] as? [String]) ?? []
            }

            let acknowledgement = try client.done(failed: failed)
            _ = send(acknowledgement)
        } catch {
            _ = send(["cmd": "error", "message": error.localizedDescription])
        }

        client.close()
        exit(0)
    }

    static func readMessage() -> [String: Any]? {
        guard let header = readExactly(4) else { return nil }
        let bytes = [UInt8](header)
        let size = Int(bytes[0])
            | (Int(bytes[1]) << 8)
            | (Int(bytes[2]) << 16)
            | (Int(bytes[3]) << 24)
        guard size > 0, size < 32_000_000, let body = readExactly(size) else { return nil }
        return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }

    @discardableResult
    static func send(_ object: [String: Any]) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        var size = UInt32(data.count).littleEndian
        let header = withUnsafeBytes(of: &size) { Data($0) }
        FileHandle.standardOutput.write(header)
        FileHandle.standardOutput.write(data)
        return true
    }

    private static func readExactly(_ count: Int) -> Data? {
        var data = Data()
        while data.count < count {
            let chunk = FileHandle.standardInput.readData(ofLength: count - data.count)
            if chunk.isEmpty { return nil }
            data.append(chunk)
        }
        return data
    }
}
