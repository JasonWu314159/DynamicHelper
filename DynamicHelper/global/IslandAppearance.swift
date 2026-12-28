// Presentation only: the floating capsule shares the existing island state machine.
import SwiftUI

enum IslandAppearance: String, CaseIterable, Identifiable {
    case attached, floating

    static let storageKey = "IslandAppearance.style"
    static let defaultStyle: Self = .attached
    var id: String { rawValue }
    var title: String {
        switch self {
        case .attached: return "頂部隱藏長條"
        case .floating: return "懸浮膠囊"
        }
    }

    // Preserve previous "automatic" users' behavior on non-notched displays.
    static func storedStyle(_ raw: String?) -> Self {
        if raw == "automatic" { return .floating }
        return raw.flatMap(Self.init(rawValue:)) ?? defaultStyle
    }

    static var selected: Self {
        storedStyle(UserDefaults.standard.string(forKey: storageKey))
    }

    // Physical notches always use the attached shape, regardless of preference.
    static func isFloating(hasNotch: Bool) -> Bool {
        isFloating(hasNotch: hasNotch, preference: selected)
    }

    static func isFloating(hasNotch: Bool, preference: Self) -> Bool {
        !hasNotch && preference == .floating
    }

    // Every compact state receives only the space its content needs; expanded
    // content keeps the prior layout width and height.
    static func floatingSize(for type: IslandTypeManager.IslandType) -> CGSize {
        switch type {
        case .compactActivities: return IslandTypeManager.shared.compactLayout.windowSize
        case .hide:
            let width = InteractionPreferences.capsuleWidth
            return CGSize(width: CGFloat(width), height: width == 56 ? 18 : width == 96 ? 26 : 22)
        case .onCountdown: return CGSize(width: 126, height: 30)
        case .onAgentActivity:
            return CGSize(width: IslandTypeManager.shared.agentActivityGeometry.width(notchGap: 0), height: 34)
        case .onNotification: return CGSize(width: 320, height: 78)
        case .onLogin: return CGSize(width: 100, height: 34)
        case .onMusicPlaying: return CGSize(width: 210, height: 36)
        case .onMusicChanging: return CGSize(width: 210, height: 56)
        case .onCharge: return CGSize(width: 225, height: 34)
        case .onCopy: return CGSize(width: CopyToastView.compactWidth, height: 34)
        case .onSystemAdjustment: return CGSize(width: 210, height: 44)
        case .onHeadphones: return CGSize(width: 150, height: 32)
        case .RemoteControl: return CGSize(width: 230, height: 34)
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
