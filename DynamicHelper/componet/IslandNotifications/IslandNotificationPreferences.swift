// Notification settings with backwards-compatible defaults.
import Foundation

enum IslandNotificationPreferences {
    static let capacityKey = "IslandNotifications.queueCapacity"
    static let maximumAgeKey = "IslandNotifications.queueMaximumAge"
    static let duringMusicKey = "IslandNotifications.duringMusic"
    static let duringGameKey = "IslandNotifications.duringGame"
    static let newAppsEnabledKey = "IslandNotifications.newAppsEnabled"
    static let agentEnabledKey = "IslandNotifications.agentEnabled"
    static let copyVerificationCodesKey = "IslandNotifications.copyVerificationCodes"
    static var copyVerificationCodes: Bool { UserDefaults.standard.bool(forKey: copyVerificationCodesKey) }
    static let hideNativeBannerKey = "IslandNotifications.hideNativeBanner"
    static var hideNativeBanner: Bool { UserDefaults.standard.bool(forKey: hideNativeBannerKey) }
    static let nativeBannerModeKey = "IslandNotifications.nativeBannerMode"
    enum NativeBannerMode: String, CaseIterable, Identifiable {
        case all, matched
        var id: String { rawValue }
        var title: String { self == .all ? "全部隱藏" : "比對後隱藏" }
    }
    static var nativeBannerMode: NativeBannerMode {
        NativeBannerMode(rawValue: UserDefaults.standard.string(forKey: nativeBannerModeKey) ?? "") ?? .all
    }
    static var hideAllNativeBanners: Bool { hideNativeBanner && nativeBannerMode == .all }
    static func canArmUnconditionalHiding(requested: Bool, monitoring: Bool, locked: Bool,
                                          islandVisible: Bool, sourceReadable: Bool) -> Bool {
        requested && monitoring && !locked && islandVisible && sourceReadable
    }
    static func watchdogInterval(watcherHealthy: Bool, nativeHiding: Bool) -> TimeInterval {
        nativeHiding ? 1 : (watcherHealthy ? 5 : 2)
    }
    static let sourceKey = "IslandNotifications.sourceScope"

    enum Source: String, CaseIterable, Identifiable {
        case all, local, remote
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return "本機與跨裝置"
            case .local: return "僅本機"
            case .remote: return "僅跨裝置"
            }
        }
    }

    static var capacity: Int {
        let value = UserDefaults.standard.integer(forKey: capacityKey)
        return [8, 16, 32, 64].contains(value) ? value : 32
    }

    static var maximumAge: TimeInterval {
        let value = UserDefaults.standard.integer(forKey: maximumAgeKey)
        return TimeInterval([30, 60, 120, 300].contains(value) ? value : 300)
    }

    private static func defaultTrue(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    static var duringMusic: Bool { defaultTrue(duringMusicKey) }
    static var agentEnabled: Bool { defaultTrue(agentEnabledKey) }
    static var duringGame: Bool { defaultTrue(duringGameKey) }
    static var newAppsEnabled: Bool { defaultTrue(newAppsEnabledKey) }
    static var source: Source {
        Source(rawValue: UserDefaults.standard.string(forKey: sourceKey) ?? "") ?? .all
    }

    static func allowsPlayback(music: Bool, game: Bool, duringMusic: Bool, duringGame: Bool) -> Bool {
        (!music || duringMusic) && (!game || duringGame)
    }

    static func allowsPlayback(music: Bool, game: Bool) -> Bool {
        allowsPlayback(music: music, game: game, duringMusic: duringMusic, duringGame: duringGame)
    }
}
