import Foundation
import Darwin

enum ControlError: LocalizedError {
    case notRunning
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notRunning: return "BookmarkSync isn't running. Open it from the menu bar."
        case .failed(let message): return message
        }
    }
}

enum ControlFraming {
    static func write(_ descriptor: Int32, _ object: [String: Any]) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        var size = UInt32(data.count).littleEndian
        let header = withUnsafeBytes(of: &size) { Data($0) }
        return writeAll(descriptor, header) && writeAll(descriptor, data)
    }

    static func read(_ descriptor: Int32) -> [String: Any]? {
        guard let header = readExactly(descriptor, 4) else { return nil }
        let bytes = [UInt8](header)
        let size = Int(bytes[0])
            | (Int(bytes[1]) << 8)
            | (Int(bytes[2]) << 16)
            | (Int(bytes[3]) << 24)
        guard size > 0, size < 32_000_000, let body = readExactly(descriptor, size) else { return nil }
        return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }

    static func disableSIGPIPE(_ descriptor: Int32) {
        var one: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE,
                   &one, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func writeAll(_ descriptor: Int32, _ data: Data) -> Bool {
        var offset = 0
        return data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return true }
            while offset < data.count {
                let written = Darwin.write(descriptor, base.advanced(by: offset), data.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if written == 0 { return false }
                offset += written
            }
            return true
        }
    }

    private static func readExactly(_ descriptor: Int32, _ count: Int) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: min(count, 65_536))
        while data.count < count {
            let wanted = min(buffer.count, count - data.count)
            let readCount = Darwin.read(descriptor, &buffer, wanted)
            if readCount < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if readCount == 0 { return nil }
            data.append(buffer, count: readCount)
        }
        return data
    }
}

/// Local socket the native host uses to ask the running app (which holds the
/// Full Disk Access grant) to do the actual sync.
final class ControlServer {
    private let service: SyncService
    private let path: String
    private var listener: Int32 = -1
    private var thread: Thread?
    var onOutcome: ((SyncOutcome) -> Void)?

    init(service: SyncService) {
        self.service = service
        self.path = Paths.controlSocket.path
    }

    func start() {
        Paths.ensureDirectories()
        unlink(path)

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < 104 else { close(descriptor); return }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }

        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length)
            }
        }
        guard bound == 0, listen(descriptor, 4) == 0 else {
            close(descriptor)
            return
        }
        chmod(path, 0o600)
        listener = descriptor

        let thread = Thread { [weak self] in self?.acceptLoop(descriptor) }
        thread.start()
        self.thread = thread
        Log.shared.write("[control] listening on \(path)")
    }

    private func acceptLoop(_ descriptor: Int32) {
        while true {
            let client = accept(descriptor, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                break
            }
            handle(client)
            close(client)
        }
    }

    private func handle(_ descriptor: Int32) {
        var uid: uid_t = 0
        var gid: gid_t = 0
        if getpeereid(descriptor, &uid, &gid) == 0, uid != getuid() { return }

        ControlFraming.disableSIGPIPE(descriptor)
        var timeout = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO,
                   &timeout, socklen_t(MemoryLayout<timeval>.size))

        guard let request = ControlFraming.read(descriptor),
              let command = request["cmd"] as? String else { return }

        switch command {
        case "ping":
            _ = ControlFraming.write(descriptor, ["cmd": "pong"])

        case "sync":
            guard let tree = request["tree"] as? [[String: Any]] else {
                _ = ControlFraming.write(descriptor, ["cmd": "error", "message": "missing tree"])
                return
            }
            let snapshot = ChromeTree.snapshot(from: tree)
            let outcome = service.run(reason: "extension", chromeSource: .extensionHost(snapshot))

            if outcome.needsPermission {
                _ = ControlFraming.write(descriptor, [
                    "cmd": "error",
                    "message": "Safari access needed. Grant Full Disk Access to BookmarkSync."
                ])
                publish(outcome)
                return
            }

            let removes = outcome.chromeOps.removes.map { ["url": $0.url, "key": $0.key] }
            let creates = outcome.chromeOps.creates.map {
                ["url": $0.url, "title": $0.title, "root": $0.root,
                 "folders": $0.folders, "key": $0.key]
            }
            guard ControlFraming.write(descriptor, ["cmd": "ops", "removes": removes, "creates": creates]) else { return }

            guard let reply = ControlFraming.read(descriptor),
                  (reply["cmd"] as? String) == "done" else { return }
            let failed = Set((reply["failed"] as? [String]) ?? [])
            service.confirmDelegatedChrome(failedKeys: failed)

            var final = outcome
            final.chromeCount += outcome.chromeOps.creates.count - outcome.chromeOps.removes.count
            SyncService.writeExtensionStatus(final)
            SyncService.touchExtensionHeartbeat()

            _ = ControlFraming.write(descriptor, [
                "cmd": "ack",
                "applied": outcome.chromeOps.removes.count + outcome.chromeOps.creates.count - failed.count
            ])
            publish(final)

        default:
            _ = ControlFraming.write(descriptor, ["cmd": "error", "message": "unknown command"])
        }
    }

    private func publish(_ outcome: SyncOutcome) {
        guard let handler = onOutcome else { return }
        DispatchQueue.main.async { handler(outcome) }
    }
}

struct ControlClient {
    private let descriptor: Int32

    init?() {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(Paths.controlSocket.path.utf8)
        guard bytes.count < 104 else { Darwin.close(descriptor); return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }

        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, length)
            }
        }
        guard connected == 0 else { Darwin.close(descriptor); return nil }

        ControlFraming.disableSIGPIPE(descriptor)
        var timeout = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO,
                   &timeout, socklen_t(MemoryLayout<timeval>.size))
        self.descriptor = descriptor
    }

    func sync(tree: [[String: Any]]) throws -> [String: Any] {
        guard ControlFraming.write(descriptor, ["cmd": "sync", "tree": tree]),
              let response = ControlFraming.read(descriptor) else {
            throw ControlError.notRunning
        }
        if (response["cmd"] as? String) == "error" {
            throw ControlError.failed((response["message"] as? String) ?? "BookmarkSync error")
        }
        return response
    }

    func done(failed: [String]) throws -> [String: Any] {
        guard ControlFraming.write(descriptor, ["cmd": "done", "failed": failed]),
              let response = ControlFraming.read(descriptor) else {
            throw ControlError.notRunning
        }
        return response
    }

    func close() {
        Darwin.close(descriptor)
    }
}
