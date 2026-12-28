// Regression check for the pure compact layout policy; run from the project root:
// xcrun swiftc DynamicHelper/componet/CompactActivities/CompactActivityLayout.swift DynamicHelper/componet/AgentActivity/{AgentActivityEvent,AgentActivityPresentation}.swift Tests/CompactActivityLayout/main.swift -o /tmp/dynamichelper-layout-check && /tmp/dynamichelper-layout-check
import Foundation

typealias K = CompactActivityKind
let all = K.defaultOrder
func agentGeometry(source: String, summary: String? = nil) -> AgentActivityGeometry {
    let event = AgentActivityEvent(task: .init(source: source, session: "session", turn: "turn"),
                                   state: .running, summary: summary)
    return AgentActivityGeometry(presentation: AgentActivityPresentation(events: [event]))
}
let compactAgent = agentGeometry(source: "Codex")
let longerAgent = agentGeometry(source: "Long Agent Name", summary: "檢查任務摘要與瀏海位置")
let longSummary = agentGeometry(source: "Codex", summary: String(repeating: "摘要", count: 50))
precondition(compactAgent.width(notchGap: 190) < longerAgent.width(notchGap: 190))
precondition(compactAgent.width(notchGap: 0) < longerAgent.width(notchGap: 0))
precondition(longSummary.leading == compactAgent.leading && longSummary.trailing > compactAgent.trailing)
precondition(longSummary.trailing <= 140)
for geometry in [compactAgent, longerAgent, longSummary] {
    let gap: CGFloat = 190
    let leftEdge = geometry.centerOffset(notchGap: gap) - geometry.width(notchGap: gap) / 2
    precondition(leftEdge + CompactActivityLayout.outerPadding + geometry.leading == -gap / 2)
    precondition(geometry.centerOffset(notchGap: 0) == 0)
}
// In multi-activity combined mode, Agent always uses the compact icon-with-status-ring badge.
let agentAndCountdown = CompactActivityLayout.make(
    active: [.agent, .countdown], priority: [.agent, .countdown], screenWidth: 1470, notchGap: 190,
    baseHeight: 34, baseWidth: compactAgent.width(notchGap: 190),
    agentSlotWidth: { compactAgent.slotWidth(for: $0) })
let agentSlot = (agentAndCountdown.leading + agentAndCountdown.trailing).first(where: { $0.kind == .agent })
precondition(agentSlot?.detail == .iconOnly && agentSlot?.width == 28)
let musicAndAgent = CompactActivityLayout.make(
    active: [.music, .agent], priority: all, screenWidth: 1470, notchGap: 200, baseHeight: 34, baseWidth: 260)
precondition(musicAndAgent.musicCombination == .agent && musicAndAgent.windowSize.width == 328)
print("PASS: standalone Agent wings adapt to content; combined mode uses icon-ring badge and preserves notch alignment.")

// State-machine checks for running <-> waiting (command approval) and terminal precedence.
let t0 = Date(timeIntervalSince1970: 1_000)
let t1 = t0.addingTimeInterval(1)
let t2 = t0.addingTimeInterval(2)
let t3 = t0.addingTimeInterval(3)
let t5 = t0.addingTimeInterval(5)
let taskA = AgentActivityEvent.TaskID(source: "Codex", session: "s1", turn: "t1")
let taskB = AgentActivityEvent.TaskID(source: "Claude", session: "s2", turn: "t1")
let taskC = AgentActivityEvent.TaskID(source: "Gemini", session: "s3", turn: "t1")

let runToWait = AgentActivityEvent.currentEvents([
    AgentActivityEvent(task: taskA, state: .running, recordedAt: t0),
    AgentActivityEvent(task: taskA, state: .waiting, recordedAt: t1, summary: "git push")
], at: t2)
precondition(runToWait.count == 1 && runToWait[0].state == .waiting && runToWait[0].summary == "git push")

let waitToRun = AgentActivityEvent.currentEvents([
    AgentActivityEvent(task: taskA, state: .running, recordedAt: t0),
    AgentActivityEvent(task: taskA, state: .waiting, recordedAt: t1),
    AgentActivityEvent(task: taskA, state: .running, recordedAt: t2)
], at: t3)
precondition(waitToRun.count == 1 && waitToRun[0].state == .running)

let staleRunningIgnored = AgentActivityEvent.currentEvents([
    AgentActivityEvent(task: taskA, state: .waiting, recordedAt: t1),
    AgentActivityEvent(task: taskA, state: .running, recordedAt: t0)
], at: t2)
precondition(staleRunningIgnored.count == 1 && staleRunningIgnored[0].state == .waiting)

let staleWaitingCannotReviveEnded = AgentActivityEvent.currentEvents([
    AgentActivityEvent(task: taskA, state: .ended, recordedAt: t3),
    AgentActivityEvent(task: taskA, state: .waiting, recordedAt: t5)
], at: t5)
precondition(staleWaitingCannotReviveEnded.count == 1 && staleWaitingCannotReviveEnded[0].state == .ended)

let waitingPriority = AgentActivityPresentation(events: [
    AgentActivityEvent(task: taskA, state: .running, recordedAt: t3),
    AgentActivityEvent(task: taskB, state: .ended, recordedAt: t2),
    AgentActivityEvent(task: taskC, state: .waiting, recordedAt: t1, summary: "npm publish")
])
precondition(waitingPriority?.event.task == taskC && waitingPriority?.status == "待核准")

let multipleWaiting = AgentActivityPresentation(events: [
    AgentActivityEvent(task: taskA, state: .waiting, recordedAt: t2),
    AgentActivityEvent(task: taskB, state: .waiting, recordedAt: t1)
])
precondition(multipleWaiting?.status == "2 項待核准")
// Ensure running VS Code ("Code") never fuzzy-matches "Codex".
precondition(!AgentActivityIconResolver.appNameMatches("Code", normalized: "codex", exactOnly: false))
precondition(!AgentActivityIconResolver.appNameMatches("Visual Studio Code", normalized: "codex", exactOnly: false))
precondition(AgentActivityIconResolver.appNameMatches("Antigravity IDE", normalized: "antigravity", exactOnly: false))
precondition(AgentActivityIconResolver.appNameMatches("Codex", normalized: "codex", exactOnly: true))
print("PASS: Agent waiting/approval state transitions, presentation priority, and icon matching.")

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
    case (.agent, _): return longerAgent.width(notchGap: gap)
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
        for mask in 0..<(1 << all.count) {
            let active = Set(all.enumerated().compactMap { (mask & (1 << $0.offset)) != 0 ? $0.element : nil })
            for priority in permutations(all.filter { active.contains($0) }) {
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
    precondition(layout.windowSize.width <= baseWidth(priority.first, gap: 200) + CGFloat(all.count - 1) * 44)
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
precondition(K.decode("game,game,unknown,music") == [.game,.music,.remote,.countdown,.agent])
print("PASS", cases, "layout combinations")
