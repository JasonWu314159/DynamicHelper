// Synthetic tests only. No real clipboard, shelf, or user files are touched.
// xcrun swiftc -module-cache-path /tmp/dh-retention-unit-cache DynamicHelper/componet/StorageRetention/StorageRetentionPolicy.swift Tests/StorageRetention/main.swift -o /tmp/dh-retention-tests && /tmp/dh-retention-tests
import Foundation

let now = Date()
precondition(!StorageRetentionPolicy.isExpired(now.addingTimeInterval(-7200), hours: 0, now: now))
precondition(!StorageRetentionPolicy.isExpired(now.addingTimeInterval(-7200), hours: -1, now: now))
precondition(!StorageRetentionPolicy.isExpired(now.addingTimeInterval(-3599), hours: 1, now: now))
precondition(StorageRetentionPolicy.isExpired(now.addingTimeInterval(-3600), hours: 1, now: now))
precondition(!StorageRetentionPolicy.isExpired(now.addingTimeInterval(1), hours: 1, now: now))
precondition(StorageRetentionPolicy.deadline(for: now, hours: 168) == now.addingTimeInterval(604800))

let fm = FileManager.default
let sandbox = fm.temporaryDirectory.appendingPathComponent("DHRetentionTest-\(UUID().uuidString)", isDirectory: true)
defer { try? fm.removeItem(at: sandbox) }
let root = sandbox.appendingPathComponent("CopiedItems", isDirectory: true)
let adjacent = sandbox.appendingPathComponent("CopiedItems-other", isDirectory: true)
let original = sandbox.appendingPathComponent("original.txt")
try fm.createDirectory(at: root, withIntermediateDirectories: true)
try fm.createDirectory(at: adjacent, withIntermediateDirectories: true)
try Data("original".utf8).write(to: original)
let owned = root.appendingPathComponent("local-123", isDirectory: true).appendingPathComponent("original.txt")
try fm.createDirectory(at: owned.deletingLastPathComponent(), withIntermediateDirectories: true)
try fm.copyItem(at: original, to: owned)
precondition(StorageRetentionPolicy.owns(owned, within: root))
precondition(!StorageRetentionPolicy.owns(original, within: root))
precondition(!StorageRetentionPolicy.owns(root, within: root))
precondition(!StorageRetentionPolicy.owns(adjacent.appendingPathComponent("file"), within: root))
let link = root.appendingPathComponent("escape")
try fm.createSymbolicLink(at: link, withDestinationURL: original)
precondition(!StorageRetentionPolicy.owns(link, within: root))
let linkDir = root.appendingPathComponent("escapeDir")
try fm.createSymbolicLink(at: linkDir, withDestinationURL: adjacent)
precondition(!StorageRetentionPolicy.owns(linkDir.appendingPathComponent("file"), within: root))
if StorageRetentionPolicy.owns(owned, within: root) { try fm.removeItem(at: owned) }
precondition(fm.fileExists(atPath: original.path))
print("PASS: expiry boundaries, disabled/invalid retention, owned-copy deletion, original and symlink protection.")
