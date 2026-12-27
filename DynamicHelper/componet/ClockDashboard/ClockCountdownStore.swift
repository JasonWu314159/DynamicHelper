// Deadline-based countdown shared by the expanded and compact clock views.
// Only one non-repeating completion timer runs when a countdown is active.
import Foundation
import Combine

@MainActor
final class ClockCountdownStore: ObservableObject {
    static let shared = ClockCountdownStore()

    enum Phase: Equatable { case ready, running, paused, finished }
    struct Completion: Codable, Equatable, Identifiable {
        let id: String
        let date: Date
        let durationSeconds: Int
    }
    @Published private(set) var pendingCompletions: [Completion] = []
    @Published private(set) var phase: Phase = .ready
    @Published private(set) var durationSeconds: Int
    @Published private(set) var lastStartedDurationSeconds: Int?
    private var deadline: Date?
    private var pausedSeconds: Int?
    private var completionTimer: Timer?
    private let defaults: UserDefaults

    private enum Key {
        static let duration = "ClockDashboard.timer.durationSeconds"
        static let legacyMinutes = "ClockDashboard.timer.minutes"
        static let completions = "ClockDashboard.timer.pendingCompletions"
        static let lastStarted = "ClockDashboard.timer.lastStartedDurationSeconds"
        static let deadline = "ClockDashboard.timer.deadline"
        static let paused = "ClockDashboard.timer.pausedSeconds"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let oldMinutes = defaults.object(forKey: Key.legacyMinutes) as? Int ?? 25
        let saved = defaults.object(forKey: Key.duration) as? Int ?? oldMinutes * 60
        durationSeconds = min(max(0, saved), 86_399)
        if let last = defaults.object(forKey: Key.lastStarted) as? Int, (1...86_399).contains(last) {
            lastStartedDurationSeconds = last
        }
        if let data = defaults.data(forKey: Key.completions),
           let savedCompletions = try? JSONDecoder().decode([Completion].self, from: data) {
            pendingCompletions = savedCompletions
        }
        let end = defaults.double(forKey: Key.deadline)
        let paused = defaults.object(forKey: Key.paused) as? Int ?? -1
        if end > 0 {
            deadline = Date(timeIntervalSince1970: end)
            phase = end > Date().timeIntervalSince1970 ? .running : .finished
        } else if paused >= 0 {
            pausedSeconds = paused
            phase = paused > 0 ? .paused : .finished
        }
        // Migrate an active or completed timer from builds that did not
        // explicitly save the last started duration.
        if lastStartedDurationSeconds == nil, phase != .ready, durationSeconds > 0 {
            lastStartedDurationSeconds = durationSeconds
            defaults.set(durationSeconds, forKey: Key.lastStarted)
        }
        if phase == .finished, deadline != nil {
            // A timer may finish while the app is closed. Persist the alert
            // once, then clear the expired deadline to prevent duplicates.
            finish()
        } else if phase == .running { scheduleCompletion() }
    }

    var isRunning: Bool {
        phase == .running && (deadline ?? .distantPast) > Date()
    }

    func remainingSeconds(at date: Date = .now) -> Int {
        switch phase {
        case .ready: return durationSeconds
        case .paused: return pausedSeconds ?? 0
        case .finished: return 0
        case .running: return max(0, Int(ceil((deadline ?? date).timeIntervalSince(date))))
        }
    }

    var canEditDuration: Bool { phase == .ready || phase == .finished }

    func setDuration(hours: Int, minutes: Int, seconds: Int) {
        guard canEditDuration else { return }
        let value = min(max(0, hours * 3600 + minutes * 60 + seconds), 86_399)
        guard value != durationSeconds else { return }
        durationSeconds = value
        defaults.set(value, forKey: Key.duration)
        if phase == .finished { reset() }
    }

    var quickStartDurationSeconds: Int { lastStartedDurationSeconds ?? durationSeconds }

    func startLastCountdown() {
        guard canEditDuration, quickStartDurationSeconds > 0 else { return }
        let seconds = quickStartDurationSeconds
        setDuration(hours: seconds / 3600, minutes: (seconds / 60) % 60, seconds: seconds % 60)
        startOrResume()
    }

    func startOrResume() {
        guard phase != .running else { return }
        let seconds = phase == .paused ? (pausedSeconds ?? 0) : durationSeconds
        guard seconds > 0 else { return }
        if phase != .paused || lastStartedDurationSeconds == nil {
            lastStartedDurationSeconds = durationSeconds
            defaults.set(durationSeconds, forKey: Key.lastStarted)
        }
        deadline = Date().addingTimeInterval(TimeInterval(seconds))
        pausedSeconds = nil
        persist()
        phase = .running
        scheduleCompletion()
    }

    func pause() {
        guard phase == .running else { return }
        let remaining = remainingSeconds()
        completionTimer?.invalidate()
        completionTimer = nil
        if remaining == 0 { finish(); return }
        deadline = nil
        pausedSeconds = remaining
        persist()
        phase = .paused
    }

    func reset() {
        completionTimer?.invalidate()
        completionTimer = nil
        deadline = nil
        pausedSeconds = nil
        persist()
        phase = .ready
    }

    private func persist() {
        defaults.set(durationSeconds, forKey: Key.duration)
        defaults.set(deadline?.timeIntervalSince1970 ?? 0, forKey: Key.deadline)
        defaults.set(pausedSeconds ?? -1, forKey: Key.paused)
    }

    private func scheduleCompletion() {
        completionTimer?.invalidate()
        guard phase == .running, let deadline else { return }
        let timer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.phase == .running, self.deadline == deadline else { return }
                if self.remainingSeconds() == 0 { self.finish() }
                else { self.scheduleCompletion() }
            }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        completionTimer = timer
    }

    func reconcileDeadline() {
        guard phase == .running else { return }
        if remainingSeconds() == 0 { finish() }
        else { scheduleCompletion() }
    }

    func acknowledgeCompletion(id: String) {
        guard pendingCompletions.contains(where: { $0.id == id }) else { return }
        pendingCompletions.removeAll { $0.id == id }
        persistCompletions()
    }

    private func persistCompletions() {
        defaults.set(try? JSONEncoder().encode(pendingCompletions), forKey: Key.completions)
    }

    private func finish() {
        // The deadline is the identity of this run. Publish only once even
        // if the sleep/wake reconciliation and timer callback race.
        guard let completedDeadline = deadline else { return }
        completionTimer?.invalidate()
        completionTimer = nil
        deadline = nil
        pausedSeconds = 0
        let id = "countdown-\(completedDeadline.timeIntervalSinceReferenceDate)"
        if !pendingCompletions.contains(where: { $0.id == id }) {
            pendingCompletions.append(Completion(id: id, date: completedDeadline, durationSeconds: durationSeconds))
            persistCompletions()
        }
        persist()
        phase = .finished
    }

    static func formatted(_ seconds: Int, alwaysShowHours: Bool = false) -> String {
        let hours = seconds / 3600
        let minutes = (seconds / 60) % 60
        if alwaysShowHours || hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, seconds % 60)
        }
        return String(format: "%02d:%02d", minutes, seconds % 60)
    }
}
