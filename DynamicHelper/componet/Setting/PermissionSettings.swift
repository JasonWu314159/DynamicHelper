// Unified, feature-oriented macOS permission settings.
// Checks never request consent or activate a protected feature on their own.
import SwiftUI
import AppKit
import ApplicationServices
import CoreGraphics
import CoreServices
import EventKit
import Darwin

private enum ManagedPermission: String, CaseIterable, Identifiable {
    case inputControl, inputMonitoring, accessibility, notificationFiles
    case calendar, reminders, systemAudio, musicAutomation, localNetwork

    var id: Self { self }

    var title: String {
        switch self {
        case .inputControl: return "全域輸入控制"
        case .inputMonitoring: return "輸入監控"
        case .accessibility: return "輔助使用"
        case .notificationFiles: return "完整磁碟取用"
        case .calendar: return "行事曆"
        case .reminders: return "提醒事項"
        case .systemAudio: return "系統音訊錄製"
        case .musicAutomation: return "自動化（音樂）"
        case .localNetwork: return "區域網路"
        }
    }

    var icon: String {
        switch self {
        case .inputControl: return "cursorarrow.rays"
        case .inputMonitoring: return "keyboard"
        case .accessibility: return "accessibility"
        case .notificationFiles: return "externaldrive"
        case .calendar: return "calendar"
        case .reminders: return "checklist"
        case .systemAudio: return "waveform"
        case .musicAutomation: return "music.note"
        case .localNetwork: return "network"
        }
    }

    var features: String {
        switch self {
        case .inputControl: return "Windows 遠端控制、音量與亮度提示"
        case .inputMonitoring: return "遠端鍵鼠監聽、音量與亮度提示"
        case .accessibility: return "隱藏原生通知橫幅、加速通知偵測"
        case .notificationFiles: return "Mac 與 iPhone 通知讀取"
        case .calendar: return "首頁近期行程、行事曆分頁、行程智慧提醒"
        case .reminders: return "首頁待辦事項、提醒事項分頁"
        case .systemAudio: return "音樂即時音訊頻譜"
        case .musicAutomation: return "Apple Music 播放資訊、播放與切歌控制"
        case .localNetwork: return "Windows 裝置探索、遠端鍵鼠、跨裝置剪貼簿與檔案同步"
        }
    }

    var explanation: String {
        switch self {
        case .inputControl:
            if RemoteControlPermissions.usesNewPrivacyModel {
                return "允許全域鍵鼠攔截，而非僅控制特定 App。此權限範圍較廣，請僅在信任目前版本且需要相關功能時授權。"
            }
            return "讓 App 能攔截或送出全域鍵鼠事件。未授權時仍可使用其他小窗功能。"
        case .inputMonitoring:
            return "監聽系統輸入事件，供遠端控制及自訂音量、亮度提示使用。"
        case .accessibility:
            return "允許通知橫幅管理器與通知中心互動；不授權時仍可保留原生通知。"
        case .notificationFiles:
            return "讀取系統通知資料來源。此權限範圍較廣，只有需要通知功能時才授權。"
        case .calendar:
            return "讀取即將到來的行程。EventKit 需要完整取用才能讀取；DynamicHelper 不修改行事曆。"
        case .reminders:
            return "讀取未完成的提醒事項；DynamicHelper 不修改提醒事項。"
        case .systemAudio:
            return "分析正在播放的系統音訊，不需麥克風或螢幕畫面。首次使用即時頻譜時由系統提示；未授權則使用模擬波形。"
        case .musicAutomation:
            return "透過 Apple Events 與「音樂」App 互動；請先開啟音樂 App，才能檢查或申請此權限。"
        case .localNetwork:
            return "與同一區域網路內的 Windows 裝置通訊。首次使用遠端連線時可能出現系統授權提示。"
        }
    }

    var systemLocation: String {
        switch self {
        case .inputControl: return RemoteControlPermissions.controlPermissionName
        case .inputMonitoring: return "輸入監控"
        case .accessibility: return "輔助使用"
        case .notificationFiles: return "完整磁碟取用"
        case .calendar: return "行事曆"
        case .reminders: return "提醒事項"
        case .systemAudio: return "螢幕與系統音訊錄製（僅系統音訊）"
        case .musicAutomation: return "自動化 → 音樂"
        case .localNetwork: return "區域網路"
        }
    }

    var settingsAnchor: String {
        switch self {
        case .inputControl, .accessibility: return "Privacy_Accessibility"
        case .inputMonitoring: return "Privacy_ListenEvent"
        case .notificationFiles: return "Privacy_AllFiles"
        case .calendar: return "Privacy_Calendars"
        case .reminders: return "Privacy_Reminders"
        case .systemAudio: return "Privacy_ScreenCapture"
        case .musicAutomation: return "Privacy_Automation"
        case .localNetwork: return "Privacy_LocalNetwork"
        }
    }

    func openSystemSettings() -> Bool {
        if self == .inputControl && RemoteControlPermissions.usesNewPrivacyModel {
            return RemoteControlPermissions.openSystemSettings()
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(settingsAnchor)"),
           NSWorkspace.shared.open(url) { return true }
        return RemoteControlPermissions.openSystemSettings()
    }
}

private enum ManagedPermissionStatus: Equatable {
    case checking, granted, denied, notDetermined, restricted, writeOnly
    case readable, partiallyReadable, unreadable, manual, targetNotRunning

    var title: String {
        switch self {
        case .checking: return "檢查中"
        case .granted: return "已授權"
        case .denied: return "尚未授權"
        case .notDetermined: return "尚未申請"
        case .restricted: return "受系統限制"
        case .writeOnly: return "僅寫入權限"
        case .readable: return "通知來源可開啟"
        case .partiallyReadable: return "部分來源可開啟"
        case .unreadable: return "通知來源無法開啟"
        case .manual: return "請至系統確認"
        case .targetNotRunning: return "音樂 App 未開啟"
        }
    }

    var icon: String {
        switch self {
        case .granted, .readable: return "checkmark.circle.fill"
        case .checking, .manual, .targetNotRunning: return "questionmark.circle"
        default: return "exclamationmark.circle"
        }
    }

    var color: Color {
        switch self {
        case .granted, .readable: return .green
        case .checking, .manual, .targetNotRunning: return .secondary
        default: return .orange
        }
    }

    func canRequest(_ permission: ManagedPermission) -> Bool {
        switch permission {
        case .inputControl, .inputMonitoring, .accessibility:
            return self == .denied
        case .calendar, .reminders:
            return self == .notDetermined || self == .writeOnly
        case .musicAutomation:
            return self == .notDetermined
        case .notificationFiles, .systemAudio, .localNetwork:
            return false
        }
    }
}

// These probes report only capability/status, not the contents of personal data.
// The file and Apple Events checks run off the main thread; no permission prompts
// are requested unless the user presses the corresponding button.
private enum PermissionProbes {
    static func eventKit(_ kind: EKEntityType) -> ManagedPermissionStatus {
        switch EKEventStore.authorizationStatus(for: kind) {
        case .fullAccess: return .granted
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        case .writeOnly: return .writeOnly
        @unknown default: return .manual
        }
    }

    private enum FileResult { case readable, denied, unknown }

    private static func probe(_ url: URL, directory: Bool) -> FileResult {
        // Open the existing notification source without reading any file bytes.
        let flags = O_RDONLY | O_CLOEXEC | (directory ? O_DIRECTORY : 0)
        let descriptor = url.path.withCString { Darwin.open($0, flags) }
        if descriptor >= 0 {
            Darwin.close(descriptor)
            return .readable
        }
        return errno == EACCES || errno == EPERM ? .denied : .unknown
    }

    static func notificationFiles() -> ManagedPermissionStatus {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let local = probe(home.appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2/db"), directory: false)
        let remote = probe(home.appendingPathComponent("Library/Group Containers/group.com.apple.UserNotifications/Library/UserNotifications"), directory: true)
        if local == .readable && remote == .readable { return .readable }
        if local == .readable || remote == .readable { return .partiallyReadable }
        if local == .denied || remote == .denied { return .unreadable }
        return .manual
    }

    static func musicAutomation(prompt: Bool) -> ManagedPermissionStatus {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty else {
            return .targetNotRunning
        }
        let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.Music")
        guard let descriptor = target.aeDesc else { return .manual }
        let result = withExtendedLifetime(target) {
            AEDeterminePermissionToAutomateTarget(descriptor, typeWildCard, typeWildCard, prompt)
        }
        switch result {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .notDetermined
        case OSStatus(procNotFound): return .targetNotRunning
        default: return .manual
        }
    }
}

@MainActor
private final class PermissionSettingsModel: ObservableObject {
    @Published private(set) var statuses: [ManagedPermission: ManagedPermissionStatus] = [:]
    @Published private(set) var requesting: ManagedPermission?
    @Published private(set) var isRefreshing = false
    @Published var message: String?
    private var refreshAgain = false
    private lazy var eventStore = EKEventStore()

    func status(_ permission: ManagedPermission) -> ManagedPermissionStatus {
        statuses[permission] ?? .checking
    }

    func refresh() {
        // No timer: refresh only while the page is shown, on app activation,
        // after explicit requests, or when the user presses refresh.
        let input = RemoteControlPermissions.current()
        statuses[.inputControl] = input.canPost ? .granted : .denied
        statuses[.inputMonitoring] = input.canListen ? .granted : .denied
        statuses[.accessibility] = AXIsProcessTrusted() ? .granted : .denied
        statuses[.calendar] = PermissionProbes.eventKit(.event)
        statuses[.reminders] = PermissionProbes.eventKit(.reminder)
        // No public, passive status API for these two capabilities.
        statuses[.systemAudio] = .manual
        statuses[.localNetwork] = .manual

        guard !isRefreshing, requesting == nil else { refreshAgain = true; return }
        isRefreshing = true
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                (PermissionProbes.notificationFiles(), PermissionProbes.musicAutomation(prompt: false))
            }.value
            guard let self else { return }
            self.statuses[.notificationFiles] = result.0
            self.statuses[.musicAutomation] = result.1
            self.isRefreshing = false
            if self.refreshAgain {
                self.refreshAgain = false
                self.refresh()
            }
        }
    }

    func request(_ permission: ManagedPermission) {
        guard requesting == nil, !isRefreshing, status(permission).canRequest(permission) else { return }
        requesting = permission
        message = nil
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.requesting = nil
                self.refresh()
            }
            do {
                switch permission {
                case .inputControl: RemoteControlPermissions.requestControl()
                case .inputMonitoring: RemoteControlPermissions.requestMonitoring()
                case .accessibility:
                    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
                    _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
                case .calendar: _ = try await self.eventStore.requestFullAccessToEvents()
                case .reminders: _ = try await self.eventStore.requestFullAccessToReminders()
                case .musicAutomation:
                    let status = await Task.detached(priority: .userInitiated) {
                        PermissionProbes.musicAutomation(prompt: true)
                    }.value
                    self.statuses[.musicAutomation] = status
                case .notificationFiles, .systemAudio, .localNetwork: break
                }
            } catch {
                self.message = "無法申請\(permission.title)，請在系統設定中確認。"
            }
        }
    }

    func openMusic() {
        message = nil
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Music"),
              NSWorkspace.shared.open(url) else {
            message = "無法開啟音樂 App，請手動開啟後重新檢查。"
            return
        }
    }

    func openSettings(_ permission: ManagedPermission) {
        message = nil
        if !permission.openSystemSettings() {
            message = "無法開啟系統設定，請手動前往「隱私權與安全性 → \(permission.systemLocation)」。"
        }
    }
}

struct PermissionSettings: View {
    @StateObject private var model = PermissionSettingsModel()

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("依需要授權，不必開啟所有權限。")
                        .font(.headline)
                    Spacer()
                    if model.isRefreshing { ProgressView().controlSize(.small) }
                    Button {
                        model.refresh()
                    } label: {
                        Label("重新檢查", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.isRefreshing || model.requesting != nil)
                }
                Text("授權與撤銷由 macOS 管理。從系統設定返回時會自動更新狀態；若功能尚未恢復，請重新啟動 DynamicHelper。")
                    .font(.caption).foregroundStyle(.secondary)
                if let message = model.message {
                    Text(message).font(.caption).foregroundStyle(.orange)
                }
            }
            Section("系統與輸入") {
                permissionRow(.inputControl)
                permissionRow(.inputMonitoring)
                permissionRow(.accessibility)
            }
            Section("通知與個人資料") {
                permissionRow(.notificationFiles)
                permissionRow(.calendar)
                permissionRow(.reminders)
            }
            Section("音樂與跨裝置") {
                permissionRow(.systemAudio)
                permissionRow(.musicAutomation)
                permissionRow(.localNetwork)
            }
            Section {
                Text("完整磁碟取用以通知來源能否開啟作為參考，不讀取通知內容，也不代表所有磁碟資料均可存取。系統音訊與區域網路沒有可靠的被動授權查詢方式，請在系統設定確認。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("權限管理")
        .onAppear { model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }

    private func permissionRow(_ permission: ManagedPermission) -> some View {
        let status = model.status(permission)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Label(permission.title, systemImage: permission.icon)
                    .font(.headline)
                Spacer(minLength: 8)
                Label(status.title, systemImage: status.icon)
                    .font(.caption)
                    .foregroundStyle(status.color)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("使用功能").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(permission.features).font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(permission.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("系統設定 → 隱私權與安全性 → \(permission.systemLocation)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                if model.requesting == permission {
                    ProgressView().controlSize(.small)
                }
                if status == .targetNotRunning && permission == .musicAutomation {
                    Button("開啟音樂") { model.openMusic() }
                        .disabled(model.requesting != nil)
                }
                if status.canRequest(permission) {
                    Button("申請權限") { model.request(permission) }
                        .disabled(model.requesting != nil || model.isRefreshing)
                }
                Button("開啟系統設定") { model.openSettings(permission) }
                    .disabled(model.requesting != nil)
            }
        }
        .padding(.vertical, 4)
    }
}
