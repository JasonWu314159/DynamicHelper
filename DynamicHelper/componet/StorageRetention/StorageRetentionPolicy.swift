// Retention intervals and safe ownership checks shared by the history and shelf.
import Foundation

enum StorageRetentionPolicy {
    static let clipboardKey = "StorageRetention.clipboardHours"
    static let shelfKey = "StorageRetention.shelfHours"
    static let options = [0, 1, 3, 6, 12, 24, 48, 72, 168]

    static func hours(for key: String, defaults: UserDefaults = .standard) -> Int {
        let value = defaults.integer(forKey: key)
        return options.contains(value) ? value : 0
    }

    static func deadline(for date: Date, hours: Int) -> Date? {
        guard options.contains(hours), hours > 0 else { return nil }
        return date.addingTimeInterval(TimeInterval(hours) * 3600)
    }

    static func isExpired(_ date: Date, hours: Int, now: Date) -> Bool {
        deadline(for: date, hours: hours).map { $0 <= now } ?? false
    }

    // Only a proper descendant of the app-owned cache may be deleted.
    // Resolving symlinks prevents a cache entry from targeting an external path.
    static func owns(_ url: URL, within root: URL) -> Bool {
        guard url.isFileURL, root.isFileURL else { return false }
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        let target = url.standardizedFileURL.resolvingSymlinksInPath().path
        let lexicalBase = root.standardizedFileURL.path
        let lexicalTarget = url.standardizedFileURL.path
        guard target.hasPrefix(base + "/"), lexicalTarget.hasPrefix(lexicalBase + "/") else { return false }
        // Foundation can leave a symlinked ancestor unresolved when the
        // final path does not yet exist. Reject symlinks component by component.
        var current = lexicalTarget
        let fm = FileManager.default
        while current != lexicalBase {
            if (try? fm.destinationOfSymbolicLink(atPath: current)) != nil { return false }
            let parent = (current as NSString).deletingLastPathComponent
            guard parent != current, !parent.isEmpty else { return false }
            current = parent
        }
        return (try? fm.destinationOfSymbolicLink(atPath: lexicalBase)) == nil
    }
}
