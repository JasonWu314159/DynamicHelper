// Presentation only: the floating capsule shares the existing island state machine.
import SwiftUI

enum IslandAppearance: String, CaseIterable, Identifiable {
    case attached, floating, automatic

    static let storageKey = "IslandAppearance.style"
    static let defaultStyle: Self = .attached
    var id: String { rawValue }
    var title: String {
        switch self {
        case .attached: return "原本瀏海"
        case .floating: return "懸浮膠囊"
        case .automatic: return "自動"
        }
    }

    static var selected: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? defaultStyle
    }

    static func isFloating(hasNotch: Bool) -> Bool {
        switch selected {
        case .attached: return false
        case .floating: return true
        case .automatic: return !hasNotch
        }
    }

    // Every compact state receives only the space its content needs; expanded
    // content keeps the prior layout width and height.
    static func floatingSize(for type: IslandTypeManager.IslandType) -> CGSize {
        switch type {
        case .hide: return CGSize(width: 72, height: 22)
        case .onCountdown: return CGSize(width: 126, height: 30)
        case .onLogin: return CGSize(width: 100, height: 34)
        case .onMusicPlaying: return CGSize(width: 210, height: 36)
        case .onMusicChanging: return CGSize(width: 210, height: 56)
        case .onCharge: return CGSize(width: 225, height: 34)
        case .onCopy: return CGSize(width: 210, height: 34)
        case .RemoteControl: return CGSize(width: 270, height: 34)
        case .gameMode: return CGSize(width: 440, height: 34)
        case .exten, .Drop, .Clock, .Hardware, .Music: return CGSize(width: 600, height: 200)
        case .ForceFocus: return CGSize(width: 1470, height: 960)
        }
    }
}

// The existing attached shape and the new free-standing surface are animated
// using the same radius parameters; the compact surface is fully rounded.
struct IslandSurfaceShape: Shape {
    var downRadius: CGFloat
    var upRadius: CGFloat
    var floating: Bool

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(downRadius, upRadius) }
        set { downRadius = newValue.first; upRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        if floating {
            let radius = max(0, min(downRadius, rect.height / 2, rect.width / 2))
            return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
        }
        return TopRounded(Radius: (down: downRadius, up: upRadius)).path(in: rect)
    }
}
