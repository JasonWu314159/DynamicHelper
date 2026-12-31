// A compact notification preview that avoids the physical camera cutout.
import SwiftUI
import AppKit

private struct PhoneNotificationBadge: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "iphone")
            .font(.system(size: size * 2 / 3, weight: .semibold))
            .foregroundStyle(.black)
            .frame(width: size, height: size)
            .background(.gray, in: Circle())
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct IslandNotificationView: View {
    let notification: IslandNotification
    @ObservedObject private var remoteIcons = IslandRemoteIconStore.shared
    var onConfirm: (() -> Void)? = nil
    var onOpen: ((URL) -> Void)? = nil
    var isScrollEnabled = true

    private var isPhoneNotification: Bool {
        !notification.requiresAcknowledgement && (notification.verificationCodeSourceID ?? notification.id).hasPrefix("remote-")
    }

    private func symbol(for url: URL?) -> some View {
        Group {
            if notification.requiresAcknowledgement {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.orange.opacity(0.15))
                    .overlay {
                        Image(systemName: "timer")
                            .font(.system(size: 30, weight: .medium))
                            .foregroundStyle(.orange)
                    }
            } else if notification.isAgendaReminder {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.purple.opacity(0.15))
                    .overlay { Image(systemName: "calendar").font(.system(size: 30, weight: .medium)).foregroundStyle(.purple) }
            } else if notification.isAgentNotification {
                if let agentIcon = AgentActivityIconResolver.icon(for: notification.sourceDisplayName ?? "") {
                    Image(nsImage: agentIcon)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                } else {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color.blue.opacity(0.18))
                        .overlay {
                            Image(systemName: "bolt.horizontal.circle.fill")
                                .font(.system(size: 30, weight: .medium))
                                .foregroundStyle(Color(red: 0.24, green: 0.62, blue: 1.0))
                        }
                }
            } else if isPhoneNotification || url == nil,
                      let icon = remoteIcons.image(for: IslandNotificationAppIdentity.identifiers(for: notification)) {
                Image(nsImage: icon).resizable().scaledToFit()
            } else if let url {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .scaledToFit()
            } else {
                // A remote-only app may have no local bundle/icon.
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.white.opacity(0.13))
                    .overlay {
                        Image(systemName: "bell.fill")
                            .font(.system(size: 25, weight: .medium))
                            .foregroundStyle(.white)
                    }
            }
        }
        .frame(width: 60, height: 60)
        .overlay(alignment: .bottomTrailing) {
            if isPhoneNotification {
                PhoneNotificationBadge(size: 21)
                    .padding(.trailing, 1)
                    .padding(.bottom, 1)
            }
        }
        .accessibilityHidden(true)
    }

    private func source(for identity: IslandNotificationAppIdentity) -> some View {
        VStack(spacing: 0) {
            symbol(for: identity.url)
            Text(notification.requiresAcknowledgement ? "計時器" : (notification.isAgendaReminder ? "行程提醒" : identity.name))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.70))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityLabel(isPhoneNotification ? "\(identity.name)，來自 iPhone" :
                                    (notification.requiresAcknowledgement ? "計時器" : (notification.isAgendaReminder ? "行程提醒" : identity.name)))
        }
        .frame(width: 80)
    }

    private var preview: some View {
        let compactText = notification.id.hasPrefix("agenda-daily-") || notification.isAgentNotification
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                MarqueeText(text: notification.title ?? "新通知", speed: 44, delay: 1.5,
                            font: .system(size: compactText ? 16 : 18), fontWeight: .semibold,
                            alignment: .leading, isScrollEnabled: isScrollEnabled, mode: .once)
                if let body = notification.body {
                    MarqueeText(text: body, speed: 50, delay: 1.5, TextColor: .white.opacity(0.78),
                                font: .system(size: compactText ? 13 : 15),
                                alignment: .leading, isScrollEnabled: isScrollEnabled, mode: .once)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if notification.requiresAcknowledgement {
                Button(action: { onConfirm?() }) {
                    Text("確認")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("確認計時完成")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        let identity = IslandNotificationAppIdentity.resolve(notification)
        if !notification.requiresAcknowledgement, let url = identity.url, let onOpen {
            Button(action: { onOpen(url) }) { content(identity: identity) }
                .buttonStyle(.plain)
                .help("開啟 \(identity.name)")
        } else if notification.isAgentNotification {
            content(identity: identity)
                .help([notification.title, notification.body].compactMap { $0 }.joined(separator: "\n"))
        } else {
            content(identity: identity)
        }
    }

    private func content(identity: IslandNotificationAppIdentity) -> some View {
        let obstructed = IslandTypeManager.hasObstructedCenter
        let notchHeight = IslandTypeManager.NotchHeight
        let previewTopInset: CGFloat = obstructed ? notchHeight : (notification.showsVerificationCodeBadge ? 18 : 0)
        return HStack(alignment: obstructed ? .top : .center, spacing: 11) {
            // The icon is always in the unobstructed left wing, so it can
            // extend upward while the text begins underneath the camera.
            source(for: identity)
                .padding(.top, obstructed ? max(0, notchHeight - 25) : 0)
            preview
                .frame(maxHeight: .infinity, alignment: .leading)
                .padding(.top, previewTopInset)
                .padding(.bottom, 5)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, obstructed ? 0 : 5)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: obstructed ? .topLeading : .leading)
        .overlay(alignment: .topTrailing) {
            if notification.showsVerificationCodeBadge {
                Label("已複製驗證碼", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.green.opacity(0.16), in: Capsule())
                    .padding(.top, 5)
                    .padding(.trailing, 12)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
    }
}

struct IslandNotificationSettings: View {
    @ObservedObject private var monitor = IslandNotificationMonitor.shared
    @ObservedObject private var remoteIcons = IslandRemoteIconStore.shared
    @AppStorage(IslandNotificationMonitor.enabledKey) private var enabled = false
    @AppStorage(IslandNotificationMonitor.previewKey) private var preview = false
    @AppStorage(IslandNotificationPreferences.copyVerificationCodesKey) private var copyVerificationCodes = false
    @AppStorage(IslandNotificationPreferences.hideNativeBannerKey) private var hideNativeBanner = false
    @AppStorage(IslandNotificationPreferences.nativeBannerModeKey) private var nativeBannerMode = IslandNotificationPreferences.NativeBannerMode.all.rawValue
    @AppStorage(IslandNotificationMonitor.durationKey) private var duration = 4
    @AppStorage(IslandNotificationPreferences.capacityKey) private var capacity = 32
    @AppStorage(IslandNotificationPreferences.maximumAgeKey) private var maximumAge = 300
    @AppStorage(IslandNotificationPreferences.duringMusicKey) private var duringMusic = true
    @AppStorage(IslandNotificationPreferences.duringGameKey) private var duringGame = true
    @AppStorage(IslandNotificationPreferences.newAppsEnabledKey) private var newAppsEnabled = true
    @AppStorage(IslandNotificationPreferences.sourceKey) private var source = IslandNotificationPreferences.Source.all.rawValue
    @State private var appSearch = ""

    private var visibleApps: [IslandNotificationApp] {
        monitor.knownApps.filter {
            appSearch.isEmpty || $0.name.localizedCaseInsensitiveContains(appSearch)
                || $0.id.localizedCaseInsensitiveContains(appSearch)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func appIcon(_ app: IslandNotificationApp, url: URL?, isPhone: Bool) -> some View {
        Group {
            if isPhone, let icon = remoteIcons.image(for: app.identifiers) {
                Image(nsImage: icon).resizable().scaledToFit()
            } else if let url {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit()
            } else if let icon = remoteIcons.image(for: app.identifiers) {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Image(systemName: "bell.fill").foregroundStyle(.secondary)
            }
        }
        .frame(width: 28, height: 28)
        .overlay(alignment: .bottomTrailing) {
            if isPhone { PhoneNotificationBadge(size: 12) }
        }
        .accessibilityHidden(true)
    }

    var body: some View {
        Form {
            Section("通知") {
                Toggle("在動態島顯示系統通知", isOn: $enabled)
                Toggle("顯示系統通知的標題與訊息", isOn: $preview)
                    .disabled(!enabled)
                Picker("顯示時間", selection: $duration) {
                    ForEach([3, 4, 5, 7, 10], id: \.self) { seconds in
                        Text("\(seconds) 秒").tag(seconds)
                    }
                }
                Picker("通知來源", selection: $source) {
                    ForEach(IslandNotificationPreferences.Source.allCases) { item in
                        Text(item.title).tag(item.rawValue)
                    }
                }
                Toggle("取代系統通知橫幅", isOn: $hideNativeBanner)
                    .disabled(!enabled)
                if hideNativeBanner {
                    Picker("屏蔽方式", selection: $nativeBannerMode) {
                        ForEach(IslandNotificationPreferences.NativeBannerMode.allCases) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                    LabeledContent("原生橫幅診斷", value: monitor.nativeBannerStatus)
                    if nativeBannerMode == IslandNotificationPreferences.NativeBannerMode.all.rawValue {
                        Text("隱藏可確認為獨立橫幅的通知，不比對來源或內文。移到選單列右上角或開啟通知中心時會暫停屏蔽。需輔助使用權限。")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("只隱藏已加入小窗佇列且來源與內容相符的獨立橫幅。移到選單列右上角或開啟通知中心時會暫停屏蔽。需輔助使用權限與通知內文。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button("開啟輔助使用設定") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                LabeledContent("狀態", value: monitor.status)
                LabeledContent("iPhone 圖示", value: remoteIcons.status)
                Button("重新檢查本機 iPhone 圖示快取") {
                    remoteIcons.request(monitor.knownApps.flatMap(\.identifiers), force: true)
                }.disabled(remoteIcons.isScanning)
            }
            Section("一次性驗證碼") {
                Toggle("辨識通知並自動複製驗證碼", isOn: $copyVerificationCodes)
                    .disabled(!enabled)
                Text("使用本機 Apple Intelligence 分析已允許且未個別隱藏內文的 App 通知。瀏海只提示已複製，驗證碼不會加入剪貼簿歷史或由通用控制傳送。")
                    .font(.caption).foregroundStyle(.secondary)
                if copyVerificationCodes, case .unavailable(let reason) = SmartAssistantLocalModel.availability {
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("播放與優先級") {
                Toggle("播放音樂時顯示通知", isOn: $duringMusic)
                Toggle("遊戲模式時顯示通知", isOn: $duringGame)
                Text("關閉後，後續通知會等待該情境結束；已展開的主畫面與通用控制仍優先。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("通知佇列") {
                Picker("最大等待數量", selection: $capacity) {
                    ForEach([8, 16, 32, 64], id: \.self) { count in
                        Text("\(count) 則").tag(count)
                    }
                }
                Picker("等待超時", selection: $maximumAge) {
                    Text("30 秒").tag(30)
                    Text("1 分鐘").tag(60)
                    Text("2 分鐘").tag(120)
                    Text("5 分鐘").tag(300)
                }
                Button("清除等待中的通知") { monitor.clearQueueRequested.send(()) }
                Button("測試通知佇列（3 則）") { monitor.testQueue() }
                Button("測試單則通知") { monitor.test() }
            }
            Section("個別 App 通知") {
                Toggle("新 App 預設允許通知", isOn: $newAppsEnabled)
                if monitor.knownApps.isEmpty {
                    Text("收到來自 App 的通知後，會自動加入這個列表。")
                        .foregroundStyle(.secondary)
                } else {
                    if monitor.knownApps.count > 6 {
                        TextField("搜尋 App", text: $appSearch)
                    }
                    ForEach(visibleApps) { app in
                        VStack(alignment: .leading, spacing: 6) {
                        Toggle(isOn: Binding(
                            get: { monitor.knownApps.first(where: { $0.id == app.id })?.enabled ?? app.enabled },
                            set: { monitor.setAppEnabled($0, id: app.id) }
                        )) {
                            HStack(spacing: 10) {
                                let url = IslandNotificationAppIdentity.applicationURL(for: app.identifiers)
                                // Older catalogues lack source metadata. A registered
                                // remote placeholder provides positive evidence.
                                let isPhone = app.receivedRemoteNotification == true ||
                                    remoteIcons.hasRemoteIdentity(for: app.identifiers)
                                appIcon(app, url: url, isPhone: isPhone)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name)
                                        .accessibilityLabel(isPhone ? "\(app.name)，來自 iPhone" : app.name)
                                    Text(app.id)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        Toggle("隱藏標題與訊息內容", isOn: Binding(
                            get: { monitor.knownApps.first(where: { $0.id == app.id })?.hidesPreview ?? app.hidesPreview },
                            set: { monitor.setAppPreviewHidden($0, id: app.id) }
                        ))
                        .font(.caption)
                        .disabled(!app.enabled)
                        .padding(.leading, 38)
                        }
                    }
                    if visibleApps.isEmpty {
                        Text("找不到符合的 App").foregroundStyle(.secondary)
                    }
                }
                Text("僅控制動態島通知，不會修改 macOS 系統通知設定。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("權限與隱私") {
                Text("系統通知預設隱藏內文，擷取的標題與內文只在記憶體中處理。本機 Agent 通知會短暫存放在收件匣，供動態島接收。讀取系統通知可能需要完整磁碟取用，系統更新可能影響相容性。")
                    .font(.callout).foregroundStyle(.secondary)
                Button("開啟完整磁碟取用設定") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { remoteIcons.request(monitor.knownApps.flatMap(\.identifiers)) }
        .onChange(of: monitor.knownApps.flatMap(\.identifiers)) { _, ids in
            remoteIcons.request(ids)
        }
        .onChange(of: enabled) { _, _ in monitor.reload() }
        .onChange(of: hideNativeBanner) { _, enabled in monitor.nativeBannerPreferenceChanged(enabled) }
        .onChange(of: nativeBannerMode) { _, _ in monitor.nativeBannerPreferenceChanged(hideNativeBanner) }
        .onChange(of: preview) { _, _ in monitor.reload() }
        .onChange(of: copyVerificationCodes) { _, _ in monitor.reload() }
        .onChange(of: source) { _, _ in monitor.reload() }
        .onChange(of: capacity) { _, _ in monitor.playbackSettingsChanged.send(()) }
        .onChange(of: maximumAge) { _, _ in monitor.playbackSettingsChanged.send(()) }
        .onChange(of: duringMusic) { _, _ in monitor.playbackSettingsChanged.send(()) }
        .onChange(of: duringGame) { _, _ in monitor.playbackSettingsChanged.send(()) }
    }
}
