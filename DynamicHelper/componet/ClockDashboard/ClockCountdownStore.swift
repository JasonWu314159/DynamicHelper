// Deadline-based countdown shared by the expanded and compact clock views.
// Only one non-repeating completion timer runs when a countdown is active.
import Foundation
import Combine

@MainActor
final class ClockCountdownStore: ObservableObject {
    static let shared = ClockCountdownStore()

    enum Phase: Equatable { case ready, running, paused, finished }
    @Published private(set) var phase: Phase = .ready
    @Published private(set) var durationSeconds: Int
    private var deadline: Date?
    private var pausedSeconds: Int?
    private var completionTimer: Timer?
    private let defaults = UserDefaults.standard

    private enum Key {
        static let duration = "ClockDashboard.timer.durationSeconds"
        static let legacyMinutes = "ClockDashboard.timer.minutes"
        static let deadline = "ClockDashboard.timer.deadline"
        static let paused = "ClockDashboard.timer.pausedSeconds"
    }

    private init() {
        let defaults = UserDefaults.standard
        let oldMinutes = defaults.object(forKey: Key.legacyMinutes) as? Int ?? 25
        let saved = defaults.object(forKey: Key.duration) as? Int ?? oldMinutes * 60
        durationSeconds = min(max(0, saved), 86_399)
        let end = defaults.double(forKey: Key.deadline)
        let paused = defaults.object(forKey: Key.paused) as? Int ?? -1
        if end > 0 {
            deadline = Date(timeIntervalSince1970: end)
            phase = end > Date().timeIntervalSince1970 ? .running : .finished
        } else if paused >= 0 {
            pausedSeconds = paused
            phase = paused > 0 ? .paused : .finished
        }
        if phase == .running { scheduleCompletion() }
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

    func startOrResume() {
        guard phase != .running else { return }
        let seconds = phase == .paused ? (pausedSeconds ?? 0) : durationSeconds
        guard seconds > 0 else { return }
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

    private func finish() {
        completionTimer?.invalidate()
        completionTimer = nil
        deadline = nil
        pausedSeconds = 0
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
