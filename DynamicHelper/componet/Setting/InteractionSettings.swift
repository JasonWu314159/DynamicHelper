// Settings pages for the main island, compact activities and clock.
import SwiftUI

struct IslandInteractionSettings: View {
    @AppStorage(InteractionPreferences.animation) private var animation = 0.5
    @AppStorage(InteractionPreferences.idleCapsule) private var capsuleWidth = 72
    @AppStorage(InteractionPreferences.floatingGap) private var gap = 4
    @AppStorage(InteractionPreferences.volumeButton) private var volume = true
    @AppStorage(InteractionPreferences.remoteButton) private var remote = true
    @AppStorage(InteractionPreferences.batteryIndicator) private var battery = true
    @State private var displayHasNotch = IslandTypeManager.hasNotch

    var body: some View {
        Form {
            Section("動畫") {
                Picker("展開與收合速度", selection: $animation) {
                    Text("關閉動畫").tag(0.0)
                    Text("快速").tag(0.3)
                    Text("標準").tag(0.5)
                    Text("平緩").tag(0.7)
                }
            }
            Section("懸浮膠囊") {
                Picker("待機大小", selection: $capsuleWidth) {
                    Text("精簡").tag(56)
                    Text("標準").tag(72)
                    Text("寬鬆").tag(96)
                }
                Picker("上方間距", selection: $gap) {
                    ForEach([2, 4, 8, 12], id: \.self) { Text("\($0) pt").tag($0) }
                }
                Text(displayHasNotch ? "目前顯示器有實體瀏海，使用固定的貼合樣式。" : "僅在使用懸浮膠囊外觀時生效。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .disabled(displayHasNotch)
            Section("頂部工具列") {
                Toggle("顯示音量控制", isOn: $volume)
                Toggle("顯示遠端控制", isOn: $remote)
                Toggle("顯示電池狀態", isOn: $battery)
                Text("設定、首頁與鎖定按鈕固定保留。").font(.caption).foregroundStyle(.secondary)
            }
            Button("恢復此頁預設值") {
                animation = 0.5; capsuleWidth = 72; gap = 4
                volume = true; remote = true; battery = true
            }
        }
        .formStyle(.grouped)
        .navigationTitle("外觀與操作")
        .onAppear { displayHasNotch = IslandTypeManager.hasNotch }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            ScreenMonitor.invalidateCache()
            displayHasNotch = IslandTypeManager.hasNotch
        }
        .onChange(of: capsuleWidth) { _, _ in refreshFloating() }
        .onChange(of: gap) { _, _ in refreshFloating() }
    }

    private func refreshFloating() {
        guard IslandTypeManager.usesFloatingCapsule else { return }
        IslandTypeManager.shared.refreshIsland(Animate: false)
    }
}

struct IslandActivitySettings: View {
    @AppStorage(InteractionPreferences.activityPriority) private var priority = CompactActivityKind.defaultOrderString

    private var activityOrder: [CompactActivityKind] { CompactActivityKind.decode(priority) }

    private func move(_ kind: CompactActivityKind, by offset: Int) {
        var order = activityOrder
        guard let from = order.firstIndex(of: kind), order.indices.contains(from + offset) else { return }
        order.swapAt(from, from + offset)
        priority = CompactActivityKind.encode(order)
    }
    @AppStorage(InteractionPreferences.musicCompact) private var music = true
    @AppStorage(InteractionPreferences.gameCompact) private var game = true
    @AppStorage(InteractionPreferences.countdownCompact) private var countdown = true
    @AppStorage(InteractionPreferences.trackBanner) private var banner = 7
    @AppStorage(InteractionPreferences.gameInterval) private var interval = 1.0

    var body: some View {
        Form {
            Section("收合時自動顯示") {
                Toggle("音樂播放狀態", isOn: $music)
                Toggle("遊戲效能監控", isOn: $game)
                Toggle("倒數計時", isOn: $countdown)
                Text("關閉只會隱藏對應的小窗，仍可手動開啟各功能。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("持續活動顯示優先度") {
                ForEach(activityOrder) { kind in
                    HStack(spacing: 10) {
                        Label(kind.title, systemImage: kind.icon)
                        Spacer()
                        Button { move(kind, by: -1) } label: {
                            Image(systemName: "chevron.up")
                        }
                        .buttonStyle(.borderless)
                        .disabled(activityOrder.first == kind)
                        .accessibilityLabel("提高\(kind.title)優先度")
                        Button { move(kind, by: 1) } label: {
                            Image(systemName: "chevron.down")
                        }
                        .buttonStyle(.borderless)
                        .disabled(activityOrder.last == kind)
                        .accessibilityLabel("降低\(kind.title)優先度")
                    }
                }
                Text("單一活動沿用原本的小窗。音樂與遠端、倒數的組合採固定左右對稱設計；其他組合依排序優先保留詳細資訊。短提示仍具有最高優先級。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("音樂") {
                Picker("切歌時顯示歌名", selection: $banner) {
                    Text("關閉").tag(0)
                    ForEach([3, 7, 12], id: \.self) { Text("\($0) 秒").tag($0) }
                }
                Text("實體瀏海切歌時，小窗會保留目前活動，向下展開歌名。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("遊戲效能監控") {
                Picker("更新頻率", selection: $interval) {
                    Text("0.5 秒 · 即時").tag(0.5)
                    Text("1 秒 · 標準").tag(1.0)
                    Text("2 秒 · 省資源").tag(2.0)
                    Text("3 秒 · 省資源").tag(3.0)
                }
                Text("延長間隔可減少遊戲模式中的硬體感測讀取次數。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("恢復此頁預設值") {
                music = true; game = true; countdown = true; banner = 7; interval = 1.0
                priority = CompactActivityKind.defaultOrderString
            }
        }
        .formStyle(.grouped)
        .navigationTitle("小窗活動")
    }
}

struct ClockPreferenceSettings: View {
    @AppStorage(InteractionPreferences.clockSeconds) private var seconds = true
    @AppStorage(InteractionPreferences.clockSmooth) private var smooth = true
    @AppStorage(InteractionPreferences.clockShichen) private var shichen = true
    @AppStorage(InteractionPreferences.clockDate) private var date = true
    @AppStorage(InteractionPreferences.clockDefaultTab) private var defaultTab = "last"
    @AppStorage(InteractionPreferences.agendaDays) private var agendaDays = 30
    @AppStorage(AgendaReminderPreferences.enabledKey) private var agendaEnabled = false
    @AppStorage(AgendaReminderPreferences.dailyKey) private var agendaDaily = true
    @AppStorage(AgendaReminderPreferences.upcomingKey) private var agendaUpcoming = true
    @AppStorage(AgendaReminderPreferences.adaptiveKey) private var agendaAdaptive = true

    var body: some View {
        Form {
            Section("指針時鐘") {
                Toggle("顯示秒針", isOn: $seconds)
                Toggle("平滑秒針", isOn: $smooth).disabled(!seconds)
                Toggle("顯示傳統時辰", isOn: $shichen)
                Toggle("顯示日期與星期", isOn: $date)
            }
            Section("時鐘分頁") {
                Picker("開啟時的預設分頁", selection: $defaultTab) {
                    Text("記住上次分頁").tag("last")
                    Text("時鐘").tag("clock")
                    Text("行事曆").tag("calendar")
                    Text("提醒事項").tag("reminders")
                    Text("倒數計時").tag("timer")
                }
                Picker("搜尋未來行程的天數", selection: $agendaDays) {
                    ForEach([7, 14, 30, 60], id: \.self) { Text("\($0) 天").tag($0) }
                }
            }
            Section("行程智慧提醒") {
                Toggle("啟用行程智慧提醒", isOn: $agendaEnabled)
                Toggle("每天休息後首次使用時顯示今日行程", isOn: $agendaDaily).disabled(!agendaEnabled)
                Toggle("提醒即將開始的行程", isOn: $agendaUpcoming).disabled(!agendaEnabled)
                Toggle("使用 Apple Intelligence 智慧調整提醒時間", isOn: $agendaAdaptive)
                    .disabled(!agendaEnabled || !agendaUpcoming)
                Text("每日摘要依據至少 3 小時的鎖定、睡眠或未使用時間判斷新的一天，不會在午夜自動跳出。需在權限管理中允許行事曆完整取用。此功能會直接在瀏海顯示行程名稱，不受系統通知預覽開關限制。預設提前 60 分鐘提醒；本機 AI 可以依行程性質提早至 90 或 120 分鐘。無法使用 AI 時仍會正常提醒。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("恢復此頁預設值") {
                agendaEnabled = false; agendaDaily = true; agendaUpcoming = true; agendaAdaptive = true
                seconds = true; smooth = true; shichen = true; date = true
                defaultTab = "last"; agendaDays = 30
            }
        }
        .formStyle(.grouped)
        .navigationTitle("時鐘與行事曆")
    }
}
