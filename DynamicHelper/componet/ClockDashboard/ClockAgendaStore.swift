// Read-only EventKit adapter. Permission is requested only by an explicit UI action.
// This store is owned by the clock dashboard; no global calendar polling is needed.
import Foundation
import Combine
import EventKit

@MainActor
final class ClockAgendaStore: ObservableObject {
    struct Entry: Identifiable, Equatable {
        let id: String
        let title: String
        let date: Date?
        let allDay: Bool
    }

    @Published private(set) var eventAccess = EKEventStore.authorizationStatus(for: .event)
    @Published private(set) var reminderAccess = EKEventStore.authorizationStatus(for: .reminder)
    @Published private(set) var events: [Entry] = []
    @Published private(set) var reminders: [Entry] = []
    @Published private(set) var loadingReminders = false
    @Published private(set) var requestingEvents = false
    @Published private(set) var requestingReminders = false
    @Published private(set) var eventError: String?
    @Published private(set) var reminderError: String?

    private lazy var store = EKEventStore()
    private var reminderGeneration = 0

    func refresh() {
        eventAccess = EKEventStore.authorizationStatus(for: .event)
        reminderAccess = EKEventStore.authorizationStatus(for: .reminder)
        refreshEvents()
        refreshReminders()
    }

    func requestEvents() async {
        guard !requestingEvents else { return }
        requestingEvents = true
        defer { requestingEvents = false }
        eventError = nil
        do {
            _ = try await store.requestFullAccessToEvents()
        } catch {
            eventError = "無法取得行事曆授權"
        }
        refresh()
    }

    func requestReminders() async {
        guard !requestingReminders else { return }
        requestingReminders = true
        defer { requestingReminders = false }
        reminderError = nil
        do {
            _ = try await store.requestFullAccessToReminders()
        } catch {
            reminderError = "無法取得提醒事項授權"
        }
        refresh()
    }

    private func refreshEvents() {
        guard eventAccess == .fullAccess else {
            events = []
            return
        }
        let now = Date()
        let end = Calendar.current.date(byAdding: .day, value: InteractionPreferences.calendarDays, to: now) ?? now
        let predicate = store.predicateForEvents(withStart: now, end: end, calendars: nil)
        events = store.events(matching: predicate)
            .filter { $0.endDate > now }
            .sorted { $0.startDate < $1.startDate }
            .prefix(30)
            .map { event in
                Entry(id: "\(event.eventIdentifier ?? event.calendarItemIdentifier)-\(event.startDate.timeIntervalSince1970)",
                      title: event.title ?? "未命名行程",
                      date: event.startDate, allDay: event.isAllDay)
            }
    }

    private func refreshReminders() {
        reminderGeneration += 1
        let generation = reminderGeneration
        guard reminderAccess == .fullAccess else {
            reminders = []
            loadingReminders = false
            return
        }
        loadingReminders = true
        reminderError = nil
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        store.fetchReminders(matching: predicate) { [weak self] result in
            // Convert EventKit objects to value snapshots before returning to the UI.
            let entries = result?.map { reminder in
                let components = reminder.dueDateComponents
                let date = components.flatMap { ($0.calendar ?? Calendar.current).date(from: $0) }
                return Entry(id: reminder.calendarItemIdentifier,
                             title: reminder.title ?? "未命名提醒事項",
                             date: date, allDay: components?.hour == nil)
            }.sorted {
                if $0.date == $1.date { return $0.title < $1.title }
                return ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture)
            }
            Task { @MainActor [weak self] in
                guard let self, self.reminderGeneration == generation else { return }
                self.reminders = Array((entries ?? []).prefix(30))
                self.reminderError = entries == nil ? "無法讀取提醒事項" : nil
                self.loadingReminders = false
            }
        }
    }
}
