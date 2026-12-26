// Expanded clock page. Independent from the main island and Smart Assistant.
import SwiftUI
import EventKit
import AppKit

struct ClockDashboardView: View {
    private enum Tab: String, CaseIterable, Identifiable {
        case clock, calendar, reminders, timer
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .clock: return "clock"
            case .calendar: return "calendar"
            case .reminders: return "checklist"
            case .timer: return "timer"
            }
        }
        var title: String {
            switch self {
            case .clock: return "時鐘"
            case .calendar: return "行事曆"
            case .reminders: return "提醒事項"
            case .timer: return "計時器"
            }
        }
    }

    @AppStorage(InteractionPreferences.clockDefaultTab) private var defaultTab = "last"
    @AppStorage(InteractionPreferences.agendaDays) private var agendaDays = 30
    @AppStorage("ClockDashboard.tab") private var selectedTab = Tab.calendar.rawValue
    @StateObject private var agenda = ClockAgendaStore()
    private let accent = Color(red: 0.72, green: 0.62, blue: 1.0)
    private var tab: Tab { Tab(rawValue: selectedTab) ?? .calendar }

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 12) {
                leftPanel
                    .frame(width: max(0, tab == .timer
                                      ? min(175, geometry.size.width * 0.33)
                                      : min(140, geometry.size.width * 0.28)))
                    .frame(maxHeight: .infinity)
                detailPanel
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                VStack(spacing: 4) {
                    ForEach(Tab.allCases) { choice in
                        Image(systemName: choice.icon)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(tab == choice ? accent : Color.white)
                            .frame(width: 28, height: 26)
                            .contentShape(Rectangle())
                            .hoverPressEffect(HS: 1.1, CR: 4) { selectedTab = choice.rawValue }
                            .accessibilityLabel(choice.title)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { selectedTab = choice.rawValue }
                            .help(choice.title)
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .onAppear {
            if Tab(rawValue: defaultTab) != nil { selectedTab = defaultTab }
            agenda.refresh()
        }
        .onChange(of: agendaDays) { _, _ in agenda.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
            agenda.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            agenda.refresh()
        }
    }

    @ViewBuilder private var leftPanel: some View {
        if tab == .clock {
            ClockView()
        } else if tab == .timer {
            ClockCountdownReadout()
        } else {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let date = context.date
                let calendar = Calendar.current
                let month = calendar.component(.month, from: date)
                let weekday = calendar.component(.weekday, from: date)
                let months = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十", "十一", "十二"]
                let weekdays = ["日", "一", "二", "三", "四", "五", "六"]
                VStack(spacing: 5) {
                    Text("\(calendar.component(.day, from: date))")
                        .font(.system(size: 46, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                    Text("\(months[max(0, min(11, month - 1))])月 · \(weekdays[max(0, min(6, weekday - 1))])")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white)
                    Text(date.formatted(.dateTime.year().month().day()))
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
        }
    }

    @ViewBuilder private var detailPanel: some View {
        switch tab {
        case .clock:
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 8) {
                    Text(context.date.formatted(.dateTime.hour().minute().second()))
                        .font(.system(size: 30, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(context.date.formatted(.dateTime.year().month(.wide).day().weekday(.wide)))
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.65))
                    Button("開啟系統時鐘", action: openClockApp)
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(accent)
                }
            }
        case .calendar: calendarPanel
        case .reminders: remindersPanel
        case .timer: ClockCountdownView()
        }
    }

    private var calendarPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            panelTitle("即將到來", icon: "calendar")
            if agenda.eventAccess == .fullAccess {
                if let event = agenda.events.first {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(accent).frame(width: 3, height: 34)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(event.title)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(dateSubtitle(event))
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.6))
                                .lineLimit(1)
                        }
                    }
                } else {
                    secondaryText("未來 \(InteractionPreferences.calendarDays) 天沒有行程")
                }
            } else {
                permissionRow(title: "行事曆", status: agenda.eventAccess,
                              busy: agenda.requestingEvents, error: agenda.eventError) {
                    Task { await agenda.requestEvents() }
                }
            }
            Divider().overlay(Color.white.opacity(0.12))
            if agenda.reminderAccess == .fullAccess {
                if let reminder = agenda.reminders.first {
                    reminderRow(reminder, showDate: false)
                } else {
                    secondaryText(agenda.loadingReminders ? "正在讀取提醒事項…" : (agenda.reminderError ?? "沒有未完成的提醒事項"))
                }
            } else {
                permissionRow(title: "提醒事項", status: agenda.reminderAccess,
                              busy: agenda.requestingReminders, error: agenda.reminderError) {
                    Task { await agenda.requestReminders() }
                }
            }
        }
    }

    private var remindersPanel: some View {
        VStack(alignment: .leading, spacing: 7) {
            panelTitle("提醒事項", icon: "checklist")
            if agenda.reminderAccess != .fullAccess {
                permissionRow(title: "提醒事項", status: agenda.reminderAccess,
                              busy: agenda.requestingReminders, error: agenda.reminderError) {
                    Task { await agenda.requestReminders() }
                }
            } else if agenda.reminders.isEmpty {
                secondaryText(agenda.loadingReminders ? "正在讀取…" : (agenda.reminderError ?? "沒有未完成的提醒事項"))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(agenda.reminders) { item in
                            reminderRow(item, showDate: true)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .frame(maxHeight: 88)
            }
        }
    }

    private func panelTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(accent)
            Text(title).foregroundStyle(.white)
        }
        .font(.system(size: 14, weight: .semibold))
    }

    private func secondaryText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.white.opacity(0.6))
            .lineLimit(2)
    }

    private func reminderRow(_ entry: ClockAgendaStore.Entry, showDate: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "circle")
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.45))
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if showDate, entry.date != nil {
                    Text(dateSubtitle(entry))
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func permissionRow(title: String, status: EKAuthorizationStatus, busy: Bool,
                               error: String?, request: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            if status == .denied || status == .restricted {
                secondaryText(error ?? "\(title)未授權")
                Spacer(minLength: 0)
                Button("系統設定") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(accent)
            } else {
                secondaryText(error ?? "尚未連接\(title)")
                Spacer(minLength: 0)
                Button(busy ? "等待授權…" : "連接") { request() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
                    .disabled(busy)
            }
        }
    }

    private func dateSubtitle(_ entry: ClockAgendaStore.Entry) -> String {
        guard let date = entry.date else { return "" }
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: .now),
                                           to: calendar.startOfDay(for: date)).day ?? 0
        let dateText = date.formatted(.dateTime.month(.twoDigits).day(.twoDigits))
        let relative = days == 0 ? (entry.allDay ? "今天" : date.formatted(.dateTime.hour().minute()))
            : days > 0 ? "剩餘 \(days) 天" : "已過 \(-days) 天"
        return "\(dateText) · \(relative)"
    }
}
