// One shared, deadline-based cleanup timer. No periodic work when both
// retention settings are disabled or no expirable items remain.
import AppKit
import Combine
import Foundation

final class StorageRetentionCoordinator {
    static let shared = StorageRetentionCoordinator()
    private var timer: Timer?
    private var subscriptions = Set<AnyCancellable>()

    private init() {}

    func start() {
        guard subscriptions.isEmpty else { return }
        ClipboardManager.shared.$entries
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &subscriptions)
        fileStorage.$Files
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &subscriptions)
        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        subscriptions.removeAll()
    }

    func refresh(now: Date = Date()) {
        timer?.invalidate()
        timer = nil
        let clipboard = ClipboardManager.shared
        let clipboardHours = StorageRetentionPolicy.hours(for: StorageRetentionPolicy.clipboardKey)
        let shelfHours = StorageRetentionPolicy.hours(for: StorageRetentionPolicy.shelfKey)
        guard clipboardHours > 0 || shelfHours > 0 else { return }

        if clipboardHours > 0 {
            clipboard.expireHistory(hours: clipboardHours, now: now)
        }
        if shelfHours > 0 {
            fileStorage.expireShelf(hours: shelfHours, now: now)
        }

        let clipboardDates = clipboard.entries.filter { !$0.isPinned }.compactMap {
            StorageRetentionPolicy.deadline(for: $0.createdAt, hours: clipboardHours)
        }
        let shelfDates = fileStorage.Files.compactMap {
            StorageRetentionPolicy.deadline(for: $0.addedAt, hours: shelfHours)
        }
        guard let next = (clipboardDates + shelfDates).min() else { return }

        // A shelf item may be overdue but temporarily in use by a drag or a
        // remote transfer. Retry with a bounded delay rather than busy-loop.
        let fireDate = max(next, now.addingTimeInterval(30))
        let scheduled = Timer(fire: fireDate, interval: 0, repeats: false) { [weak self] _ in
            self?.refresh()
        }
        scheduled.tolerance = 5
        RunLoop.main.add(scheduled, forMode: .common)
        timer = scheduled
    }
}
