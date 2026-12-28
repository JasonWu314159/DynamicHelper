// Pure schedule rules, independent of EventKit, SwiftUI and the language model.
import Foundation

struct AgendaReminderEvent: Sendable, Equatable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
}

struct AgendaReminderPreferences: Equatable {
    static let enabledKey = "AgendaReminder.enabled"
    static let dailyKey = "AgendaReminder.daily"
    static let upcomingKey = "AgendaReminder.upcoming"
    static let adaptiveKey = "AgendaReminder.adaptive"

    let enabled: Bool
    let daily: Bool
    let upcoming: Bool
    let adaptive: Bool

    static var current: Self {
        let defaults = UserDefaults.standard
        return Self(enabled: defaults.bool(forKey: enabledKey),
                    daily: defaults.object(forKey: dailyKey) as? Bool ?? true,
                    upcoming: defaults.object(forKey: upcomingKey) as? Bool ?? true,
                    adaptive: defaults.object(forKey: adaptiveKey) as? Bool ?? true)
    }
}

enum AgendaReminderPolicy {
    static let defaultLead = 60
    static let allowedLeads = [60, 90, 120]

    static func dayID(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.era, .year, .month, .day], from: date)
        return [parts.era, parts.year, parts.month, parts.day].map { String($0 ?? 0) }.joined(separator: "-")
    }

    static func todaysEvents(_ events: [AgendaReminderEvent], now: Date, calendar: Calendar) -> [AgendaReminderEvent] {
        guard let day = calendar.dateInterval(of: .day, for: now) else { return [] }
        return events.filter { $0.start < day.end && $0.end > now }
            .sorted { lhs, rhs in
                if lhs.allDay != rhs.allDay { return lhs.allDay }
                return lhs.start < rhs.start
            }
    }

    static func dueDate(for event: AgendaReminderEvent, lead: Int) -> Date {
        event.start.addingTimeInterval(-Double(allowedLeads.contains(lead) ? lead : defaultLead) * 60)
    }

    static func isDue(_ event: AgendaReminderEvent, now: Date, lead: Int) -> Bool {
        !event.allDay && event.start > now && dueDate(for: event, lead: lead) <= now
    }

    // A malformed or partial response never changes the standard schedule.
    static func validatedLeads(_ text: String, count: Int) -> [Int]? {
        guard let values = try? JSONDecoder().decode([Int].self, from: Data(text.utf8)),
              values.count == count, values.allSatisfy(allowedLeads.contains) else { return nil }
        return values
    }
}

// The briefing day begins with a return to use, not a midnight timer.
// Only aggregate activity timestamps are stored; there is no input-event log.
struct AgendaUsageDay: Codable, Equatable {
    static let minimumRest: TimeInterval = 3 * 3600
    static let recentInputWindow: TimeInterval = 5 * 60

    var lastActivity: Date?
    var restBegan: Date?
    var eligibleDay: String?

    mutating func beginRest(at date: Date) {
        restBegan = min(restBegan ?? date, date)
    }

    // Call on an actual unlock, or using the most recent system input timestamp.
    // A wake alone is not proof that the user has returned.
    mutating func recordActivity(at date: Date, calendar: Calendar) {
        if let rest = restBegan, date < rest { return }
        if let previous = lastActivity, date < previous { return }
        let previous = lastActivity
        // An unlocked idle period can precede an automatic screen lock.
        let restStart = [restBegan, previous].compactMap { $0 }.min()
        if previous == nil || restStart.map({ date.timeIntervalSince($0) >= Self.minimumRest }) == true {
            eligibleDay = AgendaReminderPolicy.dayID(date, calendar: calendar)
        }
        lastActivity = date
        restBegan = nil
    }

    func canBrief(now: Date, calendar: Calendar, presentedDay: String?) -> Bool {
        let day = AgendaReminderPolicy.dayID(now, calendar: calendar)
        guard let lastActivity else { return false }
        let idle = now.timeIntervalSince(lastActivity)
        return eligibleDay == day && presentedDay != day && restBegan == nil &&
            idle >= 0 && idle <= Self.recentInputWindow
    }
}
