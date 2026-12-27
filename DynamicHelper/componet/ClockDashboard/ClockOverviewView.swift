// Compact agenda and timer shortcuts for the clock dashboard's first page.
// Uses the existing EventKit snapshots and the single shared countdown store.
import SwiftUI
import EventKit

struct ClockOverviewView: View {
    @ObservedObject var agenda: ClockAgendaStore
    @ObservedObject private var countdown = ClockCountdownStore.shared
    let showCalendar: () -> Void
    let showReminders: () -> Void

    private let accent = Color(red: 0.72, green: 0.62, blue: 1.0)
    private let timerColor = Color.orange

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 8) {
                clockHeader
                    .layoutPriority(1)
                Spacer(minLength: 0)
                timerShortcut
            }
            Divider().overlay(Color.white.opacity(0.12))
            calendarRow
            reminderRow
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var clockHeader: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 2) {
                Button(action: openClockApp) {
                    HStack(spacing: 4) {
                        Text(context.date.formatted(.dateTime.hour().minute().second()))
                            .font(.system(size: 26, weight: .medium, design: .monospaced))
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .help("開啟系統時鐘")
                .accessibilityLabel("開啟系統時鐘，\(context.date.formatted(.dateTime.hour().minute().second()))")

                Text(context.date.formatted(.dateTime.year().month(.abbreviated).day().weekday(.abbreviated)))
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    @ViewBuilder private var timerShortcut: some View {
        if countdown.phase == .running {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                timerButton(seconds: countdown.remainingSeconds(at: context.date), title: "暫停",
                            icon: "pause.fill", action: countdown.pause)
            }
        } else if countdown.phase == .paused {
            timerButton(seconds: countdown.remainingSeconds(), title: "繼續",
                        icon: "play.fill", action: countdown.startOrResume)
        } else {
            timerButton(seconds: countdown.quickStartDurationSeconds,
                        title: countdown.lastStartedDurationSeconds == nil ? "開始計時" : "上次計時",
                        icon: "play.fill", action: countdown.startLastCountdown)
                .disabled(countdown.quickStartDurationSeconds == 0)
                .opacity(countdown.quickStartDurationSeconds == 0 ? 0.45 : 1)
        }
    }

    private func timerButton(seconds: Int, title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(timerColor.opacity(0.8))
                    Text(ClockCountdownStore.formatted(seconds))
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(timerColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(timerColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel("\(title)，\(ClockCountdownStore.formatted(seconds))")
    }

    private var calendarRow: some View {
        let event = agenda.eventAccess == .fullAccess ? agenda.events.first : nil
        return agendaRow(
            icon: "calendar",
            color: accent,
            title: event?.title ?? (agenda.eventAccess == .fullAccess ? "近期沒有行程" : "連接行事曆"),
            subtitle: event.flatMap { dateLabel($0, isReminder: false) },
            emphasized: event != nil,
            action: showCalendar
        )
    }

    private var reminderRow: some View {
        let reminder = agenda.reminderAccess == .fullAccess ? agenda.reminders.first : nil
        let fallback = agenda.reminderAccess != .fullAccess ? "連接提醒事項"
            : agenda.loadingReminders ? "讀取提醒事項…" : (agenda.reminderError ?? "沒有未完成的提醒事項")
        return agendaRow(
            icon: "checklist",
            color: accent,
            title: reminder?.title ?? fallback,
            subtitle: reminder.flatMap { dateLabel($0, isReminder: true) },
            emphasized: reminder != nil,
            action: showReminders
        )
    }

    private func agendaRow(icon: String, color: Color, title: String, subtitle: String?,
                           emphasized: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(color)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12, weight: emphasized ? .medium : .regular))
                    .foregroundStyle(.white.opacity(emphasized ? 0.95 : 0.55))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 2)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
            }
            .frame(height: 19)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
    }

    private func dateLabel(_ entry: ClockAgendaStore.Entry, isReminder: Bool) -> String? {
        guard let date = entry.date else { return nil }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            if entry.allDay { return "今天" }
            if date < .now { return isReminder ? "逾期" : "進行中" }
            return date.formatted(.dateTime.hour().minute())
        }
        if calendar.isDateInTomorrow(date) { return "明天" }
        if date < calendar.startOfDay(for: .now) { return isReminder ? "逾期" : "進行中" }
        return date.formatted(.dateTime.month(.twoDigits).day(.twoDigits))
    }
}
