import Foundation
import CommonCrypto

/// Reproduces Chrome's bookmark file checksum (BookmarkCodec::Encode).
///
/// Chrome compares the stored checksum with one computed from the loaded model.
/// A mismatch marks the file as recovered-from-disk-corruption, and Chrome's
/// sync client may then re-download bookmarks from the account — which makes
/// external deletions reappear. Writing the correct checksum keeps the file
/// authoritative.
enum ChromeChecksum {
    static func md5(_ root: NSMutableDictionary) -> String {
        var context = CC_MD5_CTX()
        CC_MD5_Init(&context)

        func push(_ data: Data) {
            guard !data.isEmpty else { return }
            data.withUnsafeBytes { buffer in
                _ = CC_MD5_Update(&context, buffer.baseAddress, CC_LONG(buffer.count))
            }
        }

        func push(_ string: String) {
            push(Data(string.utf8))
        }

        /// Chrome feeds UTF-16 code units exactly as stored in an std::u16string,
        /// which is little-endian on every Mac.
        func pushUTF16(_ string: String) {
            var data = Data(capacity: string.utf16.count * 2)
            for unit in string.utf16 {
                data.append(UInt8(unit & 0xFF))
                data.append(UInt8(unit >> 8))
            }
            push(data)
        }

        func visit(_ node: NSMutableDictionary) {
            push((node["id"] as? String) ?? "")
            pushUTF16((node["name"] as? String) ?? "")

            if (node["type"] as? String) == "url" {
                push("url")
                push((node["url"] as? String) ?? "")
            } else {
                push("folder")
                for child in (node["children"] as? NSMutableArray) ?? [] {
                    if let dictionary = child as? NSMutableDictionary { visit(dictionary) }
                }
            }
        }

        if let roots = root["roots"] as? NSMutableDictionary {
            for key in ["bookmark_bar", "other", "synced"] {
                if let node = roots[key] as? NSMutableDictionary { visit(node) }
            }
        }

        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        CC_MD5_Final(&digest, &context)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(_ root: NSMutableDictionary) -> String {
        var context = CC_SHA256_CTX()
        CC_SHA256_Init(&context)

        func push(_ data: Data) {
            guard !data.isEmpty else { return }
            data.withUnsafeBytes { buffer in
                _ = CC_SHA256_Update(&context, buffer.baseAddress, CC_LONG(buffer.count))
            }
        }

        func push(_ string: String) { push(Data(string.utf8)) }

        func pushUTF16(_ string: String) {
            var data = Data(capacity: string.utf16.count * 2)
            for unit in string.utf16 {
                data.append(UInt8(unit & 0xFF))
                data.append(UInt8(unit >> 8))
            }
            push(data)
        }

        func visit(_ node: NSMutableDictionary) {
            push((node["id"] as? String) ?? "")
            pushUTF16((node["name"] as? String) ?? "")
            if (node["type"] as? String) == "url" {
                push("url")
                push((node["url"] as? String) ?? "")
            } else {
                push("folder")
                for child in (node["children"] as? NSMutableArray) ?? [] {
                    if let dictionary = child as? NSMutableDictionary { visit(dictionary) }
                }
            }
        }

        if let roots = root["roots"] as? NSMutableDictionary {
            for key in ["bookmark_bar", "other", "synced"] {
                if let node = roots[key] as? NSMutableDictionary { visit(node) }
            }
        }

        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256_Final(&digest, &context)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
