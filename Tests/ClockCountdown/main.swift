// Regression tests for the clock overview's previous-timer shortcut.
// Run with swiftc -parse-as-library ClockCountdownStore.swift main.swift -o ...
import Foundation

@main
struct CountdownTests {
    @MainActor
    static func main() async {
        let suite = "DynamicHelper.CountdownTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ClockCountdownStore(defaults: defaults)
        precondition(store.lastStartedDurationSeconds == nil)
        precondition(store.quickStartDurationSeconds == store.durationSeconds)

        store.setDuration(hours: 0, minutes: 3, seconds: 12)
        store.startOrResume()
        precondition(store.phase == .running && store.lastStartedDurationSeconds == 192)
        store.pause()
        precondition(store.phase == .paused)
        store.startLastCountdown()
        precondition(store.phase == .paused, "Quick-start must not overwrite an active paused timer")
        store.startOrResume()
        precondition(store.phase == .running && store.lastStartedDurationSeconds == 192)
        store.reset()

        // Changing the wheels without starting must not erase the preceding timer.
        store.setDuration(hours: 0, minutes: 7, seconds: 45)
        precondition(store.quickStartDurationSeconds == 192)
        let restored = ClockCountdownStore(defaults: defaults)
        precondition(restored.durationSeconds == 465 && restored.quickStartDurationSeconds == 192)
        restored.startLastCountdown()
        precondition(restored.phase == .running && restored.durationSeconds == 192)
        restored.reset()
        restored.setDuration(hours: 0, minutes: 0, seconds: 15)
        restored.startOrResume()
        precondition(restored.quickStartDurationSeconds == 15)
        restored.reset()
        // Launch with a deadline that elapsed while the app was closed.
        defaults.set(1, forKey: "ClockDashboard.timer.durationSeconds")
        defaults.set(Date().addingTimeInterval(-2).timeIntervalSince1970, forKey: "ClockDashboard.timer.deadline")
        let expired = ClockCountdownStore(defaults: defaults)
        precondition(expired.phase == .finished && expired.pendingCompletions.count == 1)
        let alert = expired.pendingCompletions[0]
        expired.reconcileDeadline()
        precondition(expired.pendingCompletions == [alert])
        let relaunched = ClockCountdownStore(defaults: defaults)
        precondition(relaunched.pendingCompletions == [alert])
        relaunched.reset()
        precondition(relaunched.pendingCompletions == [alert])
        relaunched.acknowledgeCompletion(id: alert.id)
        precondition(ClockCountdownStore(defaults: defaults).pendingCompletions.isEmpty)
        let live = ClockCountdownStore(defaults: defaults)
        live.setDuration(hours: 0, minutes: 0, seconds: 1)
        live.startOrResume()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        precondition(live.phase == .finished && live.pendingCompletions.count == 1,
                     "Live countdown must emit completion without opening any clock view")
        live.reconcileDeadline()
        precondition(live.pendingCompletions.count == 1)
        live.acknowledgeCompletion(id: live.pendingCompletions[0].id)
        print("PASS: last timer, persistence, live completion, quick restart, durable completion, acknowledgement and deduplication.")
    }
}
