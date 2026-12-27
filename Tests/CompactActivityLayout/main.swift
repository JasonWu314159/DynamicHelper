// Regression check for the pure compact layout policy; run from the project root:
// xcrun swiftc DynamicHelper/componet/CompactActivities/CompactActivityLayout.swift Tests/CompactActivityLayout/main.swift -o /tmp/dynamichelper-layout-check && /tmp/dynamichelper-layout-check
import Foundation

typealias K = CompactActivityKind
let all = K.defaultOrder
func baseWidth(_ kind: K?, gap: CGFloat) -> CGFloat {
    guard let kind else { return 0 }
    switch (kind, gap > 0) {
    case (.music, true): return 260
    case (.remote, true): return 400
    case (.game, true): return 490
    case (.countdown, true): return 346
    case (.music, false): return 210
    case (.remote, false): return 270
    case (.game, false): return 440
    case (.countdown, false): return 126
    }
}
func permutations<T>(_ items: [T]) -> [[T]] {
    if items.isEmpty { return [[]] }
    return items.indices.flatMap { i in
        var rest = items
        let item = rest.remove(at: i)
        return permutations(rest).map { [item] + $0 }
    }
}
var cases = 0
for screen: CGFloat in [800, 1024, 1280, 1470, 1920, 2560] {
    for gap: CGFloat in [0, 200] {
        for mask in 0..<16 {
            let active = Set(all.enumerated().compactMap { (mask & (1 << $0.offset)) != 0 ? $0.element : nil })
            for priority in permutations(all) {
                let primary = priority.first(where: { active.contains($0) })
                let base = baseWidth(primary, gap: gap)
                let layout = CompactActivityLayout.make(active: active, priority: priority, screenWidth: screen, notchGap: gap, baseHeight: gap > 0 ? 34 : 36, baseWidth: base)
                precondition(layout.isEmpty == active.isEmpty)
                precondition(layout.isCombined == (active.count > 1))
                if active.count == 1 {
                    precondition(layout.singleActivity == active.first)
                    precondition(layout.leading.isEmpty && layout.trailing.isEmpty)
                    precondition(layout.windowSize.width == 0 && layout.windowSize.height == 0) // legacy size, not the fusion window
                } else if active.count > 1 {
                    let shown = (layout.leading + layout.trailing).map(\.kind)
                    precondition(Set(shown) == active && shown.count == active.count)
                    precondition(layout.singleActivity == nil)
                    let expectedHeight: CGFloat = gap > 0 ? 34 : 36
                    if let combination = CompactMusicCombination.match(active) {
                        precondition(layout.musicCombination == combination)
                        precondition(layout.height == expectedHeight + (gap > 0 ? combination.progressGap : 0))
                        precondition(combination.progressGap == (active.contains(.countdown) ? 1 : 0))
                        precondition(combination.progressHeight == (active.contains(.countdown) ? 3 : 1))
                        precondition(layout.leading.map(\.kind) == [.music])
                        precondition(layout.trailing.map(\.kind) == combination.trailingKinds)
                        precondition(layout.leadingWidth == layout.trailingWidth && layout.leadingWidth == CompactActivityLayout.musicSideWidth)
                        precondition(layout.innerWidth == 2 * CompactActivityLayout.musicSideWidth + (gap > 0 ? gap : CompactActivityLayout.spacing))
                        precondition(combination.progressRowCount == (active.contains(.countdown) ? 2 : 1))
                    } else {
                        precondition(layout.musicCombination == nil)
                        precondition(layout.height == expectedHeight)
                        precondition(layout.windowSize.width <= CompactActivityLayout.widthLimit(screenWidth: screen, notchGap: gap, baseWidth: base, activeCount: active.count) + 0.1)
                        if gap > 0 {
                            precondition(layout.innerWidth == 2 * layout.sideWidth + gap)
                        }
                        precondition(layout.leading.first?.kind == priority.first(where: { active.contains($0) }))
                    }
                }
                cases += 1
            }
        }
    }
}
for priority in [all, [.game, .remote, .countdown, .music]] {
    let layout = CompactActivityLayout.make(active: Set(all), priority: priority, screenWidth: 1470, notchGap: 200, baseHeight: 34, baseWidth: baseWidth(priority.first, gap: 200))
    print("priority", priority.map(\.rawValue), "width", layout.windowSize.width, "left", layout.leading.map { "\($0.kind.rawValue):\($0.detail)" }, "right", layout.trailing.map { "\($0.kind.rawValue):\($0.detail)" })
    precondition(layout.leading.first?.kind == priority.first)
    precondition(layout.windowSize.width <= baseWidth(priority.first, gap: 200) + 3 * 44)
}
let allOnNotch = CompactActivityLayout.make(active: Set(all), priority: all, screenWidth: 1470, notchGap: 200, baseHeight: 34, baseWidth: 260)
precondition((allOnNotch.leading + allOnNotch.trailing).contains(where: { $0.detail == .iconOnly }))
let musicAndRemote = CompactActivityLayout.make(active: [.music, .remote], priority: all,
    screenWidth: 1470, notchGap: 200, baseHeight: 34, baseWidth: 260)
precondition(musicAndRemote.windowSize.width == 328)
precondition(musicAndRemote.leading.first?.detail == .minimal)
precondition(musicAndRemote.trailing.first?.detail == .iconOnly)
print("music + remote:", musicAndRemote.windowSize.width, "pt")
precondition(all.allSatisfy { $0.width(for: .iconOnly) == 28 })
precondition(CompactActivityLayout.contentInset == 6)
precondition(musicAndRemote.windowSize.width == musicAndRemote.innerWidth + 2 * CompactActivityLayout.outerPadding)
precondition(K.decode("game,game,unknown,music") == [.game,.music,.remote,.countdown])
print("PASS", cases, "layout combinations")
