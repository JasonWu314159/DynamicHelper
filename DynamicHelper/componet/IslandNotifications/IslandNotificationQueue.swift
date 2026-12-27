// In-memory FIFO and short-lived delivery deduplication. No notification history is persisted.
import Foundation

struct IslandNotificationQueue {
    private struct Entry {
        let notification: IslandNotification
        let queuedAt: Date
    }

    // Bound the waiting time and memory use during very large bursts.
    private var capacity = 32
    private var maximumAge: TimeInterval = 300
    private var pending: [Entry] = []

    mutating func configure(capacity: Int, maximumAge: TimeInterval, now: Date = Date()) {
        self.capacity = max(1, capacity)
        self.maximumAge = max(1, maximumAge)
        prune(now: now)
        if pending.count > self.capacity { pending.removeLast(pending.count - self.capacity) }
    }

    mutating func transform(_ transform: (IslandNotification) -> IslandNotification) {
        pending = pending.map { Entry(notification: transform($0.notification), queuedAt: $0.queuedAt) }
    }

    mutating func enqueue(_ notifications: [IslandNotification], now: Date = Date()) {
        prune(now: now)
        var ids = Set(pending.map { $0.notification.id })
        for notification in notifications {
            guard pending.count < capacity else { break }
            guard ids.insert(notification.id).inserted else { continue }
            pending.append(Entry(notification: notification, queuedAt: now))
        }
    }

    // Arbitration can compare arrival order without consuming the notification.
    mutating func nextQueuedAt(now: Date = Date()) -> Date? {
        prune(now: now)
        return pending.first?.queuedAt
    }

    mutating func dequeue(now: Date = Date()) -> IslandNotification? {
        prune(now: now)
        guard !pending.isEmpty else { return nil }
        return pending.removeFirst().notification
    }

    mutating func clear() {
        pending.removeAll()
    }

    mutating func remove(where predicate: (IslandNotification) -> Bool) {
        pending.removeAll { predicate($0.notification) }
    }

    private mutating func prune(now: Date) {
        pending.removeAll { now.timeIntervalSince($0.queuedAt) > maximumAge }
    }
}

// A row/identifier deduplicates repeated polls. Cross-source matching is
// one-to-one, so separate notifications from the same app are not merged
// merely because they arrived within the same second.
struct IslandNotificationDeduplicator {
    private struct Candidate {
        let date: Date
        let app: String
        let fromDatabase: Bool
        let contentFingerprint: Int
    }
    private var seen: [String: Date] = [:]
    private var unmatched: [Candidate] = []

    mutating func reset() {
        seen.removeAll()
        unmatched.removeAll()
    }

    mutating func newDeliveries(_ notifications: [IslandNotification], since cutoff: Date) -> [IslandNotification] {
        seen = seen.filter { $0.value >= cutoff }
        unmatched.removeAll { $0.date < cutoff }
        var deliveries: [IslandNotification] = []
        // Stable order for equal timestamps, preserving the order supplied by each reader.
        let ordered = notifications.enumerated().sorted {
            if $0.element.date == $1.element.date { return $0.offset < $1.offset }
            return $0.element.date < $1.element.date
        }
        for (_, notification) in ordered {
            guard notification.date >= cutoff, seen[notification.id] == nil else { continue }
            seen[notification.id] = notification.date
            var hasher = Hasher()
            hasher.combine(notification.title)
            hasher.combine(notification.body)
            let fingerprint = hasher.finalize()
            let fromDatabase = notification.id.hasPrefix("db-")
            let app = notification.appIdentifier
            if let match = unmatched.firstIndex(where: {
                $0.fromDatabase != fromDatabase && $0.app == app &&
                $0.contentFingerprint == fingerprint &&
                abs($0.date.timeIntervalSince(notification.date)) <= 0.5
            }) {
                unmatched.remove(at: match)
                continue
            }
            unmatched.append(Candidate(date: notification.date, app: app,
                fromDatabase: fromDatabase, contentFingerprint: fingerprint))
            deliveries.append(notification)
        }
        return deliveries
    }
}
