// In-memory FIFO and short-lived delivery deduplication. No notification history is persisted.
import Foundation

struct IslandNotificationQueue {
    private struct Entry {
        let notification: IslandNotification
        let queuedAt: Date
        var retainedUntilPresented: Bool
    }

    // Bound the waiting time and memory use during very large bursts.
    private var capacity = 32
    private var maximumAge: TimeInterval = 300
    private var pending: [Entry] = []

    @discardableResult
    mutating func configure(capacity: Int, maximumAge: TimeInterval, now: Date = Date()) -> [IslandNotification] {
        let before = pending.map(\.notification)
        self.capacity = max(1, capacity)
        self.maximumAge = max(1, maximumAge)
        prune(now: now)
        var ordinary = 0
        let limit = self.capacity
        pending.removeAll { entry in
            guard !entry.retainedUntilPresented, !entry.notification.isVerificationCodeConfirmation else { return false }
            ordinary += 1
            return ordinary > limit
        }
        let retained = Set(pending.map { $0.notification.id })
        return before.filter { !retained.contains($0.id) }
    }

    mutating func transform(_ transform: (IslandNotification) -> IslandNotification) {
        pending = pending.map { Entry(notification: transform($0.notification), queuedAt: $0.queuedAt, retainedUntilPresented: $0.retainedUntilPresented) }
    }

    // Only these newly admitted entries may request early native-banner hiding.
    @discardableResult
    mutating func enqueue(_ notifications: [IslandNotification], now: Date = Date(),
                          awaitingAcknowledgement: Bool = false) -> [IslandNotification] {
        // A manual acknowledgement may last much longer than the configured
        // maximum age. Preserve the FIFO backlog until it can be played.
        var retain = awaitingAcknowledgement || containsAcknowledgement ||
            notifications.contains(where: { $0.requiresAcknowledgement })
        if retain {
            for index in pending.indices { pending[index].retainedUntilPresented = true }
        } else {
            prune(now: now)
        }
        var admitted: [IslandNotification] = []
        var ids = Set(pending.map { $0.notification.id })
        for notification in notifications {
            guard ids.insert(notification.id).inserted else { continue }
            retain = retain || notification.requiresAcknowledgement
            guard retain || pending.filter({
                !$0.retainedUntilPresented && !$0.notification.isVerificationCodeConfirmation
            }).count < capacity else { continue }
            pending.append(Entry(notification: notification, queuedAt: now, retainedUntilPresented: retain))
            admitted.append(notification)
        }
        return admitted
    }

    mutating func prioritizeVerificationCodeConfirmation(_ confirmation: IslandNotification, now: Date = Date()) {
        guard let sourceID = confirmation.verificationCodeSourceID else { return }
        remove { $0.id == sourceID || $0.isVerificationCodeConfirmation }
        pending.insert(Entry(notification: confirmation, queuedAt: now, retainedUntilPresented: false), at: 0)
    }

    mutating func dequeueVerificationCodeConfirmation(now: Date = Date()) -> IslandNotification? {
        prune(now: now)
        guard pending.first?.notification.isVerificationCodeConfirmation == true else { return nil }
        return pending.removeFirst().notification
    }

    // Arbitration can compare arrival order without consuming the notification.
    mutating func nextQueuedAt(now: Date = Date()) -> Date? {
        prune(now: now)
        return pending.first?.queuedAt
    }

    mutating func dequeue(now: Date = Date(), acknowledgementOnly: Bool = false) -> IslandNotification? {
        prune(now: now)
        if acknowledgementOnly {
            guard let index = pending.firstIndex(where: { $0.notification.requiresAcknowledgement }) else { return nil }
            return pending.remove(at: index).notification
        }
        guard !pending.isEmpty else { return nil }
        return pending.removeFirst().notification
    }

    var containsAcknowledgement: Bool { pending.contains { $0.notification.requiresAcknowledgement } }

    @discardableResult
    mutating func clear(keepingAcknowledgements: Bool = false) -> [IslandNotification] {
        remove { !keepingAcknowledgements || !$0.requiresAcknowledgement }
    }

    @discardableResult
    mutating func remove(where predicate: (IslandNotification) -> Bool) -> [IslandNotification] {
        var removed: [IslandNotification] = []
        pending.removeAll {
            guard predicate($0.notification) else { return false }
            removed.append($0.notification)
            return true
        }
        return removed
    }

    var notifications: [IslandNotification] { pending.map(\.notification) }

    private mutating func prune(now: Date) {
        pending.removeAll { !$0.retainedUntilPresented && now.timeIntervalSince($0.queuedAt) > maximumAge }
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
