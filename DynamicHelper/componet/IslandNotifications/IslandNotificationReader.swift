// Reads recently delivered notifications locally, without copying databases or logging content.
import Foundation
import CoreFoundation
import SQLite3

struct IslandNotification: Equatable {
    let id: String
    let appIdentifier: String
    let title: String?
    let body: String?
    let date: Date
    var alternateAppIdentifier: String? = nil
    // Optional companion metadata, separate from notification title/body.
    var sourceDisplayName: String? = nil
    // App-generated alerts do not represent macOS notification-center banners.
    var requiresAcknowledgement = false

    // App-generated schedule alerts expire at the event start or local midnight.
    var agendaDeadline: Date? = nil
    var verificationCodeCopied = false

    var isAgendaReminder: Bool { id.hasPrefix("agenda-") }
    var isAgentNotification: Bool { id.hasPrefix("agent-notification-") }
    static let verificationCodePrefix = "verification-code-"
    var verificationCodeSourceID: String? {
        guard id.hasPrefix(Self.verificationCodePrefix) else { return nil }
        return String(id.dropFirst(Self.verificationCodePrefix.count))
    }
    var isVerificationCodeConfirmation: Bool { verificationCodeSourceID != nil }
    var showsVerificationCodeBadge: Bool { verificationCodeCopied || isVerificationCodeConfirmation }

    func withoutPreview() -> Self {
        Self(id: id, appIdentifier: appIdentifier, title: nil, body: nil, date: date,
             alternateAppIdentifier: alternateAppIdentifier, sourceDisplayName: sourceDisplayName,
             requiresAcknowledgement: requiresAcknowledgement, agendaDeadline: agendaDeadline,
             verificationCodeCopied: verificationCodeCopied)
    }
}

final class IslandNotificationReader {
    private let database: URL
    private let remoteRoot: URL
    private var remoteVersions: [URL: Date] = [:]
    #if DEBUG
    private var diagnosedRemoteIconApps = Set<String>()
    #endif

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        database = home.appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2/db")
        remoteRoot = home.appendingPathComponent("Library/Group Containers/group.com.apple.UserNotifications/Library/UserNotifications")
    }

    // The caller supplies a short freshness window. Never fetch notification history.
    func readDatabase(since: Date, preview: Bool) throws -> [IslandNotification] {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw ReaderError.unavailable
        }
        sqlite3_busy_timeout(db, 150)
        let sql = """
            SELECT r.ROWID, r.delivered_date, a.identifier, r.data
            FROM record r LEFT JOIN app a ON r.app_id = a.ROWID
            WHERE r.delivered_date >= ?
            ORDER BY r.delivered_date DESC, r.ROWID DESC LIMIT 64
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw ReaderError.incompatible
        }
        sqlite3_bind_double(statement, 1, since.timeIntervalSinceReferenceDate)
        var result: [IslandNotification] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { throw ReaderError.unavailable }
            let row = sqlite3_column_int64(statement, 0)
            let date = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 1))
            guard date <= Date().addingTimeInterval(2) else { continue }
            let identifier = sqlite3_column_text(statement, 2).map { String(cString: $0) }
            var root: [String: Any] = [:]
            let length = Int(sqlite3_column_bytes(statement, 3))
            if (preview || identifier == nil), length > 0, length <= 2_000_000,
               let bytes = sqlite3_column_blob(statement, 3),
               let plist = try? PropertyListSerialization.propertyList(from: Data(bytes: bytes, count: length), options: [], format: nil) {
                root = (ArchiveReader.resolve(plist) as? [String: Any]) ?? [:]
            }
            let app = identifier ?? (root["app"] as? String) ?? ""
            guard !app.isEmpty else { continue }
            let request = root["req"] as? [String: Any] ?? [:]
            result.append(IslandNotification(id: "db-\(row)-\(date.timeIntervalSinceReferenceDate)",
                appIdentifier: app, title: preview ? Self.clean(request["titl"]) : nil,
                body: preview ? (Self.clean(request["body"]) ?? Self.clean(request["subt"])) : nil, date: date,
                alternateAppIdentifier: Self.clean(root["app"])))
        }
        return result
    }

    // The companion-device plists are inspected only when modified; no archive
    // objects are instantiated and no files are written.
    func readRemote(since: Date, preview: Bool) throws -> [IslandNotification] {
        let manager = FileManager.default
        guard manager.isReadableFile(atPath: remoteRoot.path),
              let enumerator = manager.enumerator(at: remoteRoot,
                  includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                  options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            throw ReaderError.unavailable
        }
        var result: [IslandNotification] = []
        var present = Set<URL>()
        for case let url as URL in enumerator where url.lastPathComponent == "DeliveredNotifications.plist" {
            present.insert(url)
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let modified = values.contentModificationDate, modified >= since,
                  remoteVersions[url] != modified, let size = values.fileSize, size <= 4_000_000,
                  let data = try? Data(contentsOf: url),
                  let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else { continue }
            let resolved = ArchiveReader.resolve(plist)
            let items = (resolved as? [[String: Any]]) ?? (resolved as? [String: Any]).map { [$0] } ?? []
            for item in items {
                let event = ((item["EventBehavior"] as? [String: Any])?["eventDetails"] as? [String: Any]) ?? [:]
                let creation = item["AppNotificationCreationDate"]
                let seconds = (creation as? [String: Any])?["NS.time"] as? NSNumber
                guard let date = (creation as? Date) ?? seconds.map({ Date(timeIntervalSinceReferenceDate: $0.doubleValue) }),
                      date >= since, date <= Date().addingTimeInterval(2) else { continue }
                let app = Self.clean(event["bundleIdentifier"]) ?? url.deletingLastPathComponent().lastPathComponent
                let id = Self.clean(event["identifier"]) ?? Self.clean(item["AppNotificationIdentifier"]) ?? ""
                #if DEBUG
                if diagnosedRemoteIconApps.insert(app).inserted {
                    let origin = Self.clean(event["bundleIdentifier"]) != nil ? "event" : "folder"
                    let shape = UUID(uuidString: app) != nil ? "UUID" : app.contains(".") ? "bundle-like" : "other"
                    print("[DH-REMOTE-ICON] source=\(origin), id-shape=\(shape), length=\(app.count); notification metadata: \(Self.iconFieldSummary(item))")
                }
                #endif
                // Use only explicit application-name metadata, not sender or title.
                let sourceName = Self.companionDisplayName(event: event, item: item)
                result.append(IslandNotification(id: "remote-\(app)-\(id)-\(date.timeIntervalSinceReferenceDate)",
                    appIdentifier: app,
                    title: preview ? (Self.clean(event["title"]) ?? Self.clean(item["AppNotificationTitle"])) : nil,
                    body: preview ? (Self.clean(event["body"]) ?? Self.clean(item["AppNotificationMessage"]) ?? Self.clean(event["subtitle"]) ?? Self.clean(item["AppNotificationSubtitle"])) : nil, date: date, sourceDisplayName: sourceName))
            }
            remoteVersions[url] = modified
        }
        remoteVersions = remoteVersions.filter { present.contains($0.key) }
        return result
    }

    #if DEBUG
    // Only field names and data shapes are logged. Never print field values,
    // notification text, attachment paths, App IDs or decoded image bytes.
    private static func iconFieldSummary(_ item: [String: Any]) -> String {
        var fields = Set<String>()
        var budget = 512
        func visit(_ value: Any, depth: Int) {
            guard depth < 8, budget > 0 else { return }
            budget -= 1
            if let dictionary = value as? [String: Any] {
                for (key, child) in dictionary {
                    if key.localizedCaseInsensitiveContains("icon"), key.count <= 64,
                       key.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                           (48...57).contains($0) || $0 == 95 }) {
                        let shape: String
                        switch child {
                        case let data as Data: shape = "data(\(data.count) bytes)"
                        case is String: shape = "string"
                        case let number as NSNumber: shape = CFGetTypeID(number) == CFBooleanGetTypeID() ? "boolean" : "number"
                        case is Date: shape = "date"
                        case is [String: Any]: shape = "dictionary"
                        case is [Any]: shape = "array"
                        default: shape = "other"
                        }
                        fields.insert("\(key):\(shape)")
                    }
                    if child is [String: Any] || child is [Any] { visit(child, depth: depth + 1) }
                    if budget <= 0 { break }
                }
            } else if let values = value as? [Any] {
                for child in values.prefix(32) { visit(child, depth: depth + 1) }
            }
        }
        visit(item, depth: 0)
        return fields.isEmpty ? "no icon fields" : fields.sorted().joined(separator: ", ")
    }
    #endif

    static func companionDisplayName(event: [String: Any], item: [String: Any]) -> String? {
        let names = [event["appDisplayName"], event["applicationDisplayName"], event["appName"],
                     event["applicationName"], item["AppNotificationAppDisplayName"], item["AppNotificationAppName"]]
        let genericLabels: Set<String> = ["iphone", "ipad", "apple watch", "通知", "跨裝置通知", "notification", "unknown"]
        return names.lazy.compactMap(Self.clean).first { $0.count <= 80 && !genericLabels.contains($0.lowercased()) }
    }

    private static func clean(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let text = string.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !text.isEmpty, text != "$null" else { return nil }
        return String(text.prefix(250))
    }

    enum ReaderError: Error { case unavailable, incompatible }
}

// Resolve only property-list values in keyed archives; never invoke arbitrary
// NSCoding classes. Bounds protect against malformed/cyclic archives.
private final class ArchiveReader {
    let objects: [Any]
    var budget = 20_000
    init(_ objects: [Any]) { self.objects = objects }

    static func resolve(_ value: Any) -> Any? {
        guard let root = value as? [String: Any], let objects = root["$objects"] as? [Any],
              let top = root["$top"] as? [String: Any], let uid = top["root"] else { return value }
        return ArchiveReader(objects).walk(uid, depth: 0)
    }

    private func walk(_ value: Any, depth: Int) -> Any? {
        guard depth < 30, budget > 0 else { return nil }
        budget -= 1
        // UID descriptions are used by the supplied reader for CFKeyedArchiverUID.
        if !(value is String), !(value is NSNumber), !(value is [Any]), !(value is [String: Any]),
           !(value is Data), !(value is Date) {
            let description = String(describing: value)
            if let range = description.range(of: "value = "),
               let index = Int(description[range.upperBound...].prefix(while: { $0.isNumber })),
               objects.indices.contains(index) {
                return walk(objects[index], depth: depth + 1)
            }
        }
        if let values = value as? [Any] { return values.compactMap { walk($0, depth: depth + 1) } }
        if let dictionary = value as? [String: Any] {
            if let keys = dictionary["NS.keys"] as? [Any], let values = dictionary["NS.objects"] as? [Any] {
                var result: [String: Any] = [:]
                for (key, item) in zip(keys, values) {
                    if let name = walk(key, depth: depth + 1) as? String {
                        result[name] = walk(item, depth: depth + 1)
                    }
                }
                return result
            }
            if let values = dictionary["NS.objects"] as? [Any] { return walk(values, depth: depth + 1) }
            var result: [String: Any] = [:]
            for (key, item) in dictionary where key != "$class" {
                result[key] = walk(item, depth: depth + 1)
            }
            return result
        }
        return value
    }
}
