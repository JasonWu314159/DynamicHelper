// Content-based, connection-scoped text synchronization. Clipboard changeCount
// alone cannot distinguish a new copy from a second clipboard sync utility.
import Foundation
import CryptoKit

struct RemoteClipboardEchoPolicy {
    private(set) var synchronizedFingerprint: SHA256.Digest?

    static func fingerprint(_ text: String) -> SHA256.Digest {
        // Windows/other sync tools can rewrite LF as CRLF. Preserve all
        // other whitespace and actual text, including trailing newlines.
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return SHA256.hash(data: Data(normalized.utf8))
    }

    mutating func shouldSend(_ fingerprint: SHA256.Digest) -> Bool {
        guard synchronizedFingerprint != fingerprint else { return false }
        synchronizedFingerprint = fingerprint
        return true
    }

    mutating func noteSynchronized(_ fingerprint: SHA256.Digest) {
        synchronizedFingerprint = fingerprint
    }

    mutating func reset() { synchronizedFingerprint = nil }

    static func needsPasteboardWrite(incoming: SHA256.Digest, current: SHA256.Digest?) -> Bool {
        incoming != current
    }
}
