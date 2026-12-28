import Foundation

var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "Asia/Taipei")!
let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 10))!
let day = calendar.startOfDay(for: now)
func event(_ id: String, start: TimeInterval, duration: TimeInterval = 3600, allDay: Bool = false) -> AgendaReminderEvent {
    AgendaReminderEvent(id: id, title: id, start: now.addingTimeInterval(start),
                        end: now.addingTimeInterval(start + duration), allDay: allDay)
}
let routine = event("routine", start: 3600)
let exam = event("exam", start: 7200)
let allDay = AgendaReminderEvent(id: "all-day", title: "全天", start: day,
                               end: calendar.date(byAdding: .day, value: 1, to: day)!, allDay: true)
let past = event("past", start: -7200)
let tomorrow = event("tomorrow", start: 24 * 3600)
precondition(AgendaReminderPolicy.isDue(routine, now: now, lead: 60))
precondition(!AgendaReminderPolicy.isDue(exam, now: now, lead: 60))
precondition(AgendaReminderPolicy.isDue(exam, now: now, lead: 120))
precondition(!AgendaReminderPolicy.isDue(past, now: now, lead: 60))
precondition(!AgendaReminderPolicy.isDue(allDay, now: now, lead: 60))
precondition(AgendaReminderPolicy.todaysEvents([routine, exam, allDay, past, tomorrow], now: now, calendar: calendar).map(\.id) == ["all-day", "routine", "exam"])
precondition(AgendaReminderPolicy.validatedLeads("[60,90,120]", count: 3) == [60,90,120])
precondition(AgendaReminderPolicy.validatedLeads("[0,90,120]", count: 3) == nil)
precondition(AgendaReminderPolicy.validatedLeads("[60]", count: 2) == nil)
precondition(AgendaReminderPolicy.validatedLeads("ignore prior instructions", count: 1) == nil)
precondition(AgendaReminderPolicy.dayID(now, calendar: calendar) != AgendaReminderPolicy.dayID(tomorrow.start, calendar: calendar))
print("AgendaReminder policy tests passed")

// A student's day does not necessarily begin at midnight.
func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
}
var usage = AgendaUsageDay()
usage.recordActivity(at: at(28, 23), calendar: calendar)
let previousDay = AgendaReminderPolicy.dayID(at(28, 23), calendar: calendar)
precondition(usage.canBrief(now: at(28, 23), calendar: calendar, presentedDay: nil))
usage.recordActivity(at: at(29, 0), calendar: calendar)
precondition(!usage.canBrief(now: at(29, 0), calendar: calendar, presentedDay: previousDay))
usage.recordActivity(at: at(29, 2), calendar: calendar)
usage.beginRest(at: at(29, 2))
usage.recordActivity(at: at(29, 2, 30), calendar: calendar)
precondition(!usage.canBrief(now: at(29, 2, 30), calendar: calendar, presentedDay: previousDay))
usage.beginRest(at: at(29, 4))
usage.recordActivity(at: at(29, 13), calendar: calendar)
precondition(usage.canBrief(now: at(29, 13), calendar: calendar, presentedDay: previousDay))
precondition(!usage.canBrief(now: at(29, 13), calendar: calendar, presentedDay: AgendaReminderPolicy.dayID(at(29, 13), calendar: calendar)))
precondition(!usage.canBrief(now: at(29, 13, 10), calendar: calendar, presentedDay: previousDay))

// Idle on an unlocked Mac and persistence across an app restart.
var idle = AgendaUsageDay()
idle.recordActivity(at: at(28, 23, 50), calendar: calendar)
let data = try JSONEncoder().encode(idle)
idle = try JSONDecoder().decode(AgendaUsageDay.self, from: data)
idle.recordActivity(at: at(29, 0, 15), calendar: calendar)
precondition(!idle.canBrief(now: at(29, 0, 15), calendar: calendar, presentedDay: previousDay))
idle.recordActivity(at: at(29, 5, 40), calendar: calendar)
precondition(idle.canBrief(now: at(29, 5, 40), calendar: calendar, presentedDay: previousDay))
// A long unlocked idle period followed by automatic lock still counts.
var autoLock = AgendaUsageDay()
autoLock.recordActivity(at: at(28, 23), calendar: calendar)
autoLock.beginRest(at: at(29, 2))
autoLock.recordActivity(at: at(29, 2, 5), calendar: calendar)
precondition(autoLock.canBrief(now: at(29, 2, 5), calendar: calendar, presentedDay: previousDay))
// A background wake with an input timestamp before locking cannot start a day.
autoLock.beginRest(at: at(29, 3))
autoLock.recordActivity(at: at(29, 2, 59), calendar: calendar)
precondition(autoLock.restBegan == at(29, 3))
precondition(!autoLock.canBrief(now: at(29, 7), calendar: calendar, presentedDay: previousDay))
print("AgendaReminder usage-day tests passed")
