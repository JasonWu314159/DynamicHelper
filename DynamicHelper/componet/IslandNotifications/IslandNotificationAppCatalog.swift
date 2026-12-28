// Persistent source-app metadata and per-app display preferences.
// No notification text, dates or individual notifications are stored.
import Foundation
import AppKit

struct IslandNotificationApp: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    var identifiers: [String]
    var enabled: Bool
    // Optional preserves decoding of catalogues saved by older builds.
    var previewHidden: Bool? = nil
    // Only positive source evidence is persisted. Older catalogues decode as unknown.
    var receivedRemoteNotification: Bool? = nil
    var hidesPreview: Bool { previewHidden == true }
}

struct IslandNotificationAppIdentity {
    let id: String
    let name: String
    let identifiers: [String]
    let url: URL?

    // Some notification identifiers include a developer team prefix.
    static func normalize(_ identifier: String) -> String {
        let parts = identifier.split(separator: ".")
        if parts.count > 2, let prefix = parts.first, prefix.count == 10,
           prefix.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) {
            return parts.dropFirst().joined(separator: ".")
        }
        return identifier
    }

    static func identifiers(for notification: IslandNotification) -> [String] {
        var result: [String] = []
        for value in [notification.appIdentifier, notification.alternateAppIdentifier].compactMap({ $0 }) {
            let normalized = normalize(value.trimmingCharacters(in: .whitespacesAndNewlines))
            if !normalized.isEmpty, !result.contains(normalized) { result.append(normalized) }
        }
        return result
    }

    static func applicationURL(for identifiers: [String]) -> URL? {
        for identifier in identifiers {
            if identifier == Bundle.main.bundleIdentifier { return Bundle.main.bundleURL }
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) { return url }
            if let url = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first?.bundleURL { return url }
        }
        return nil
    }

    static func resolve(_ notification: IslandNotification) -> Self {
        var identifiers = Self.identifiers(for: notification)
        if notification.isAgentNotification {
            return Self(id: notification.appIdentifier, name: notification.sourceDisplayName ?? "Agent",
                        identifiers: identifiers, url: nil)
        }
        // Try original IDs as well, for applications whose registered ID includes a prefix.
        let candidates = [notification.appIdentifier, notification.alternateAppIdentifier].compactMap { $0 } + identifiers
        let url = applicationURL(for: candidates)
        let bundle = url.flatMap { Bundle(url: $0) }
        let id = bundle?.bundleIdentifier.map(normalize)
            ?? identifiers.first(where: { UUID(uuidString: $0) == nil })
            ?? identifiers.first ?? "unknown"
        if !identifiers.contains(id) { identifiers.append(id) }
        let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url?.deletingPathExtension().lastPathComponent
            ?? (UUID(uuidString: id) != nil ? "跨裝置通知" : id.split(separator: ".").last.map(String.init))
            ?? "通知"
        return Self(id: id, name: name, identifiers: identifiers, url: url)
    }
}

struct IslandNotificationAppCatalog {
    private(set) var apps: [IslandNotificationApp]

    init(data: Data? = nil) {
        apps = data.flatMap { try? JSONDecoder().decode([IslandNotificationApp].self, from: $0) } ?? []
    }

    func encoded() -> Data? {
        try? JSONEncoder().encode(apps)
    }

    // Register new source identities and merge aliases without losing a
    // previously disabled preference (even when an alternate ID is discovered later).
    @discardableResult
    mutating func record(_ notifications: [IslandNotification], defaultEnabled: Bool = true,
                         resolve: (IslandNotification) -> IslandNotificationAppIdentity = IslandNotificationAppIdentity.resolve) -> Bool {
        let previous = apps
        for notification in notifications {
            let sourceIDs = Set(IslandNotificationAppIdentity.identifiers(for: notification))
            guard !sourceIDs.isEmpty else { continue }
            if let index = apps.firstIndex(where: { sourceIDs.isSubset(of: Set($0.identifiers)) }) {
                if notification.id.hasPrefix("remote-") { apps[index].receivedRemoteNotification = true }
                continue
            }
            let identity = resolve(notification)
            var identifiers = sourceIDs.union(identity.identifiers).union([identity.id])
            let matching = apps.filter { !identifiers.isDisjoint(with: $0.identifiers) || identifiers.contains($0.id) }
            for app in matching { identifiers.formUnion(app.identifiers); identifiers.insert(app.id) }
            let entry = IslandNotificationApp(
                id: matching.first?.id ?? identity.id,
                name: identity.url != nil ? identity.name : (matching.first?.name ?? identity.name),
                identifiers: identifiers.sorted(),
                enabled: matching.isEmpty ? defaultEnabled : matching.allSatisfy(\.enabled),
                previewHidden: matching.contains(where: \.hidesPreview),
                receivedRemoteNotification: notification.id.hasPrefix("remote-") || matching.contains(where: { $0.receivedRemoteNotification == true }) ? true : nil
            )
            apps.removeAll { matched in matching.contains(where: { $0.id == matched.id }) }
            apps.append(entry)
        }
        return previous != apps
    }

    // A duplicate mirrored notification may not be admitted for playback.
    // Mark existing identities without creating or merging app preferences.
    @discardableResult
    mutating func recordRemoteSources(_ notifications: [IslandNotification]) -> Bool {
        var changed = false
        for notification in notifications where notification.id.hasPrefix("remote-") {
            let sourceIDs = Set(IslandNotificationAppIdentity.identifiers(for: notification))
            guard !sourceIDs.isEmpty else { continue }
            for index in apps.indices where apps[index].receivedRemoteNotification != true &&
                (!sourceIDs.isDisjoint(with: apps[index].identifiers) || sourceIDs.contains(apps[index].id)) {
                apps[index].receivedRemoteNotification = true
                changed = true
            }
        }
        return changed
    }

    @discardableResult
    mutating func setEnabled(_ enabled: Bool, id: String) -> Bool {
        guard let index = apps.firstIndex(where: { $0.id == id }), apps[index].enabled != enabled else { return false }
        apps[index].enabled = enabled
        return true
    }

    @discardableResult
    mutating func setPreviewHidden(_ hidden: Bool, id: String) -> Bool {
        guard let index = apps.firstIndex(where: { $0.id == id }), apps[index].hidesPreview != hidden else { return false }
        apps[index].previewHidden = hidden
        return true
    }

    func hidesPreview(_ notification: IslandNotification) -> Bool {
        if notification.id.hasPrefix("test-") { return false }
        let identifiers = Set(IslandNotificationAppIdentity.identifiers(for: notification))
        return apps.contains { $0.hidesPreview && (!identifiers.isDisjoint(with: $0.identifiers) || identifiers.contains($0.id)) }
    }

    func allows(_ notification: IslandNotification) -> Bool {
        // Synthetic UI tests do not belong to the source-app catalogue.
        if notification.id.hasPrefix("test-") { return true }
        let identifiers = Set(IslandNotificationAppIdentity.identifiers(for: notification))
        return !apps.contains { !$0.enabled && (!identifiers.isDisjoint(with: $0.identifiers) || identifiers.contains($0.id)) }
    }
}
