// Shared preference keys and validated values for island presentation.
import Foundation

enum InteractionPreferences {
    static let unlockAnimation = "Island.event.unlockAnimation"
    static let powerToast = "Island.event.powerToast"
    static let volumeHUD = "Island.event.volumeHUD"
    static let brightnessHUD = "Island.event.brightnessHUD"
    static let headphoneToast = "Island.event.headphoneToast"
    static let animation = "Island.animation"
    static let idleCapsule = "Island.idleCapsule"
    static let floatingGap = "Island.floatingGap"
    static let volumeButton = "Island.menu.volume"
    static let remoteButton = "Island.menu.remote"
    static let batteryIndicator = "Island.menu.battery"
    static let activityPriority = "Island.compact.activityPriority"
    static let musicCompact = "Island.compact.music"
    static let gameCompact = "Island.compact.game"
    static let countdownCompact = "Island.compact.countdown"
    static let agentCompact = "Island.compact.agent"
    static let trackBanner = "Music.trackBannerSeconds"
    static let gameInterval = "Game.refreshInterval"
    static let clockSeconds = "Clock.showSeconds"
    static let clockSmooth = "Clock.smoothSeconds"
    static let clockShichen = "Clock.showShichen"
    static let clockDate = "Clock.showDate"
    static let clockDefaultTab = "Clock.defaultTab"
    static let agendaDays = "Clock.agendaDays"

    static func enabled(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil || UserDefaults.standard.bool(forKey: key)
    }

    static func choice<T: Equatable>(_ key: String, options: [T], fallback: T) -> T {
        guard let value = UserDefaults.standard.object(forKey: key) as? T,
              options.contains(value) else { return fallback }
        return value
    }

    static var animationSeconds: Double {
        choice(animation, options: [0.0, 0.3, 0.5, 0.7], fallback: 0.5)
    }
    static var capsuleWidth: Int {
        choice(idleCapsule, options: [56, 72, 96], fallback: 72)
    }
    static var gap: Int {
        choice(floatingGap, options: [2, 4, 8, 12], fallback: 4)
    }
    static var trackBannerSeconds: Int {
        choice(trackBanner, options: [0, 3, 7, 12], fallback: 7)
    }
    static var refreshInterval: Double {
        choice(gameInterval, options: [0.5, 1.0, 2.0, 3.0], fallback: 1.0)
    }
    static var calendarDays: Int {
        choice(agendaDays, options: [7, 14, 30, 60], fallback: 30)
    }
}
