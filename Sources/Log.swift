import Foundation

final class Log {
    static let shared = Log()

    private let queue = DispatchQueue(label: "com.pavansagar.bookmarksync.log")
    private let maxSize = 512 * 1024

    func write(_ message: String) {
        queue.async {
            Paths.ensureDirectories()
            let line = "\(Log.timestamp())  \(message)\n"
            guard let data = line.data(using: .utf8) else { return }

            let fm = FileManager.default
            if !fm.fileExists(atPath: Paths.log.path) {
                fm.createFile(atPath: Paths.log.path, contents: nil)
            }

            if let attributes = try? fm.attributesOfItem(atPath: Paths.log.path),
               let size = attributes[.size] as? Int, size > self.maxSize {
                let rotated = Paths.log.deletingPathExtension().appendingPathExtension("1.log")
                try? fm.removeItem(at: rotated)
                try? fm.moveItem(at: Paths.log, to: rotated)
                fm.createFile(atPath: Paths.log.path, contents: nil)
            }

            if let handle = try? FileHandle(forWritingTo: Paths.log) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            }
        }
    }

    func recent(_ count: Int) -> [String] {
        guard let data = try? Data(contentsOf: Paths.log) else { return [] }
        let text = String(decoding: data.suffix(16_384), as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        return Array(lines.suffix(count))
    }

    static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: Date())
    }
}
