// Pure layout policy for persistent activities. No window, monitor or SwiftUI dependencies.
import Foundation

enum CompactActivityKind: String, CaseIterable, Identifiable {
    case music, remote, game, countdown, agent

    var id: String { rawValue }
    var title: String {
        switch self {
        case .music: return "音樂播放"
        case .remote: return "通用控制"
        case .game: return "遊戲效能監控"
        case .countdown: return "倒數計時"
        case .agent: return "Agent 任務"
        }
    }
    var icon: String {
        switch self {
        case .music: return "music.note"
        case .remote: return "desktopcomputer"
        case .game: return "gamecontroller"
        case .countdown: return "timer"
        case .agent: return "bolt.horizontal.circle"
        }
    }

    static let defaultOrder: [Self] = [.music, .remote, .game, .countdown, .agent]
    static var defaultOrderString: String { encode(defaultOrder) }

    static func decode(_ raw: String) -> [Self] {
        var result: [Self] = []
        for value in raw.split(separator: ",").compactMap({ Self(rawValue: String($0)) }) + defaultOrder {
            if !result.contains(value) { result.append(value) }
        }
        return result
    }
    static func encode(_ order: [Self]) -> String {
        order.map(\.rawValue).joined(separator: ",")
    }

    func width(for detail: CompactActivityDetail) -> CGFloat {
        switch (self, detail) {
        case (_, .iconOnly): return 28
        case (.music, .full): return 148
        case (.music, .balanced): return 96
        case (.music, .minimal): return 44
        case (.remote, .full): return 140
        case (.remote, .balanced): return 100
        case (.remote, .minimal): return 66
        case (.game, .full): return 168
        case (.game, .balanced): return 132
        case (.game, .minimal): return 64
        case (.countdown, .full): return 94
        case (.countdown, .balanced): return 78
        case (.countdown, .minimal): return 64
        case (.agent, .full): return 134
        case (.agent, .balanced): return 114
        case (.agent, .minimal): return 74
        }
    }
}

enum CompactActivityDetail: Int, CaseIterable {
    case iconOnly = 0, minimal = 1, balanced = 2, full = 3
}

struct CompactActivitySlot: Equatable, Identifiable {
    let kind: CompactActivityKind
    let detail: CompactActivityDetail
    let width: CGFloat
    var id: CompactActivityKind { kind }

    init(kind: CompactActivityKind, detail: CompactActivityDetail, width: CGFloat? = nil) {
        self.kind = kind
        self.detail = detail
        self.width = width ?? kind.width(for: detail)
    }
}

// Shared geometry for a centered notch. Used by both the width-budget
// planner and SwiftUI's intrinsic Layout, so the window and content agree.
enum NotchLayoutGeometry {
    static func totalWidth(leading: CGFloat, trailing: CGFloat, notch: CGFloat) -> CGFloat {
        max(leading, trailing) * 2 + notch
    }
}

// Explicit music arrangements requested for the two side regions. The
// artwork and spectrum define the width; the other side never expands it.
enum CompactMusicCombination: Equatable {
    case remote
    case countdown
    case agent
    case remoteAndCountdown
    case remoteAndAgent
    case countdownAndAgent

    var hasCountdown: Bool { self == .countdown || self == .remoteAndCountdown || self == .countdownAndAgent }
    var progressRowCount: Int { hasCountdown ? 2 : 1 }
    var progressGap: CGFloat { hasCountdown ? 1 : 0 }
    var progressHeight: CGFloat { CGFloat(progressRowCount) + progressGap }
    var trailingKinds: [CompactActivityKind] {
        switch self {
        case .remote: return [.remote]
        case .countdown: return [.countdown]
        case .agent: return [.agent]
        case .remoteAndCountdown: return [.remote, .countdown]
        case .remoteAndAgent: return [.remote, .agent]
        case .countdownAndAgent: return [.countdown, .agent]
        }
    }

    static func match(_ active: Set<CompactActivityKind>) -> Self? {
        if active == [.music, .remote] { return .remote }
        if active == [.music, .countdown] { return .countdown }
        if active == [.music, .agent] { return .agent }
        if active == [.music, .remote, .countdown] { return .remoteAndCountdown }
        if active == [.music, .remote, .agent] { return .remoteAndAgent }
        if active == [.music, .countdown, .agent] { return .countdownAndAgent }
        return nil
    }
}

struct CompactActivityLayout: Equatable {
    static let spacing: CGFloat = 8
    static let shapeInset: CGFloat = 8
    static let outerPadding: CGFloat = 14
    static let musicArtworkWidth: CGFloat = 24
    static let musicSpectrumWidth: CGFloat = 22
    static let musicIconSpacing: CGFloat = 4
    static var musicSideWidth: CGFloat { musicArtworkWidth + musicIconSpacing + musicSpectrumWidth }
    static var contentInset: CGFloat { outerPadding - shapeInset }
    var leading: [CompactActivitySlot] = []
    var trailing: [CompactActivitySlot] = []
    var notchGap: CGFloat = 0
    // A single activity uses its original island type and geometry instead.
    var singleActivity: CompactActivityKind? = nil
    var height: CGFloat = 34
    var musicCombination: CompactMusicCombination? = nil

    static let empty = Self()
    var isEmpty: Bool { leading.isEmpty && trailing.isEmpty && singleActivity == nil }
    var isCombined: Bool { leading.count + trailing.count > 1 }

    static func groupWidth(_ slots: [CompactActivitySlot]) -> CGFloat {
        slots.reduce(0) { $0 + $1.width } + CGFloat(max(0, slots.count - 1)) * spacing
    }
    var leadingWidth: CGFloat { musicCombination != nil ? Self.musicSideWidth : Self.groupWidth(leading) }
    var trailingWidth: CGFloat { musicCombination != nil ? Self.musicSideWidth : Self.groupWidth(trailing) }
    var musicCenterGap: CGFloat { notchGap > 0 ? notchGap : Self.spacing }
    var sideWidth: CGFloat { max(leadingWidth, trailingWidth) }
    var innerWidth: CGFloat {
        if musicCombination != nil {
            return NotchLayoutGeometry.totalWidth(leading: leadingWidth, trailing: trailingWidth, notch: musicCenterGap)
        }
        if notchGap > 0 {
            return NotchLayoutGeometry.totalWidth(leading: leadingWidth, trailing: trailingWidth, notch: notchGap)
        }
        return leadingWidth + trailingWidth + (leading.isEmpty || trailing.isEmpty ? 0 : Self.spacing)
    }
    // Only combined activities use this geometry; single activities retain
    // their original IslandTypeManager.WindowSize / floatingSize.
    var windowSize: CGSize {
        isCombined ? CGSize(width: innerWidth + Self.outerPadding * 2, height: height) : CGSize(width: 0, height: 0)
    }

    static func widthLimit(screenWidth: CGFloat, notchGap: CGFloat,
                           baseWidth: CGFloat, activeCount: Int) -> CGFloat {
        // Grow conservatively from the highest-priority activity's original
        // footprint. Use icon slots before spending more menu-bar space.
        let growth = CGFloat(max(0, activeCount - 1)) * 44
        let cap: CGFloat = notchGap > 0 ? 520 : 420
        let desired = baseWidth + growth
        // Preserve a little usable space on each side of a physical notch,
        // even when its real width exceeds the legacy 190pt estimate.
        let sideCount = max(1, (activeCount + 1) / 2)
        let iconWidth = CGFloat(sideCount) * 28 + CGFloat(sideCount - 1) * spacing
        // Reserve enough room for every activity, even at icon-only density.
        let minimum = notchGap > 0
            ? notchGap + 2 * (max(44, iconWidth) + outerPadding)
            : CGFloat(activeCount) * 28 + CGFloat(max(0, activeCount - 1)) * spacing + 2 * outerPadding
        return min(screenWidth, min(cap, max(minimum, desired)))
    }

    // Enumerating variant and side assignments for the supported activities makes
    // the choice deterministic, keeps all active kinds, and honors the user order
    // lexicographically (never sacrifice a higher-ranked detail for a lower one).
    static func make(active: Set<CompactActivityKind>, priority: [CompactActivityKind],
                     screenWidth: CGFloat, notchGap: CGFloat, baseHeight: CGFloat,
                     baseWidth: CGFloat,
                     agentSlotWidth: ((CompactActivityDetail) -> CGFloat)? = nil) -> Self {
        let order = CompactActivityKind.decode(CompactActivityKind.encode(priority)).filter { active.contains($0) }
        guard !order.isEmpty else { return .empty }
        if order.count == 1 { return Self(singleActivity: order[0]) }
        let gap = max(0, notchGap)
        // These three compositions are fixed by design; other combinations
        // still use the configurable activity priority and adaptive planner.
        if let combination = CompactMusicCombination.match(active) {
            return Self(leading: [.init(kind: .music, detail: .minimal)],
                        trailing: combination.trailingKinds.map { .init(kind: $0, detail: .iconOnly) },
                        notchGap: gap, height: baseHeight + (gap > 0 ? combination.progressGap : 0),
                        musicCombination: combination)
        }
        let limit = widthLimit(screenWidth: screenWidth, notchGap: gap,
                               baseWidth: baseWidth, activeCount: order.count)
        let height = baseHeight

        var best: Self?
        var bestScore = -1
        var smallest: Self?
        func consider(_ leading: [CompactActivitySlot], _ trailing: [CompactActivitySlot], _ score: Int) {
            let candidate = Self(leading: leading, trailing: trailing, notchGap: gap, height: height)
            let width = candidate.windowSize.width
            if smallest == nil || width < smallest!.windowSize.width { smallest = candidate }
            guard width <= limit else { return }
            let balance = abs(candidate.leadingWidth - candidate.trailingWidth)
            let oldBalance = best.map { abs($0.leadingWidth - $0.trailingWidth) } ?? .infinity
            if score > bestScore || (score == bestScore &&
                (width < (best?.windowSize.width ?? .infinity) ||
                 (width == best?.windowSize.width && balance < oldBalance))) {
                best = candidate
                bestScore = score
            }
        }
        func search(_ index: Int, _ left: [CompactActivitySlot], _ right: [CompactActivitySlot], _ score: Int) {
            if index == order.count { consider(left, right, score); return }
            let kind = order[index]
            // In multi-activity combined mode, Agent always presents as its own icon + colored status ring.
            let details: [CompactActivityDetail] = kind == .agent ? [.iconOnly] : [.full, .balanced, .minimal, .iconOnly]
            for detail in details {
                let customWidth = kind == .agent ? agentSlotWidth?(detail) : nil
                let slot = CompactActivitySlot(kind: kind, detail: detail, width: customWidth)
                let value = score * 4 + detail.rawValue
                search(index + 1, left + [slot], right, value)
                // Highest-priority activity anchors the leading region.
                if index > 0 { search(index + 1, left, right + [slot], value) }
            }
        }
        search(0, [], [], 0)
        return best ?? smallest ?? .empty
    }
}
