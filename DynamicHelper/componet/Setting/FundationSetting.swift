//
//  FundationSetting.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/9/24.
//

import SwiftUI
import LaunchAtLogin

/// General preferences; startup, display selection and system-event feedback.
struct FundationSetting: View {
    @AppStorage(IslandAppearance.storageKey) private var appearance = IslandAppearance.defaultStyle.rawValue
    @AppStorage(InteractionPreferences.unlockAnimation) private var unlockAnimation = true
    @AppStorage(InteractionPreferences.powerToast) private var powerToast = true
    @AppStorage(InteractionPreferences.headphoneToast) private var headphoneToast = true

    @AppStorage(InteractionPreferences.volumeHUD) private var volumeHUD = true
    @AppStorage(InteractionPreferences.brightnessHUD) private var brightnessHUD = true
    @ObservedObject private var systemAdjustment = SystemAdjustmentController.shared

    @ObservedObject private var updates = AppUpdateController.shared

    @State private var homeViewType = IslandTypeManager.shared.defaultWindowType
    @State private var selectedScreenPosition = defaultWindowPos
    @State private var screens = getAllScreenInfo()

    private var selectedAppearance: IslandAppearance {
        IslandAppearance.storedStyle(appearance)
    }

    private var appearanceBinding: Binding<IslandAppearance> {
        Binding(get: { selectedAppearance }, set: { value in
            appearance = value.rawValue
        })
    }

    private var appearanceDescription: String {
        switch selectedAppearance {
        case .attached: return "收合時隱藏成貼在螢幕最上方的細長條，滑鼠移入即可展開。"
        case .floating: return "收合時保留螢幕上方的小型懸浮膠囊。"
        }
    }

    private var defaultPageBinding: Binding<IslandTypeManager.IslandType> {
        Binding(get: { homeViewType }, set: { value in
            homeViewType = value
            let island = IslandTypeManager.shared
            island.defaultWindowType = value
            if value != .hide { island.lastWindowType = value }
            saveBasicSettings()
        })
    }

    private var screenBinding: Binding<Int> {
        Binding(get: { selectedScreenPosition }, set: { value in
            selectedScreenPosition = value
            defaultWindowPos = value
            saveBasicSettings()
            ScreenMonitor.invalidateCache()
            IslandTypeManager.shared.OutsideChangeIslandType(to: .hide, Animate: false, EnforceChange: true)
        })
    }

    var body: some View {
        Form {
            Section("啟動與預設畫面") {
                LaunchAtLogin.Toggle("登入時自動啟動")
                Picker("展開時的預設畫面", selection: defaultPageBinding) {
                    Text("記住上次畫面").tag(IslandTypeManager.IslandType.hide)
                    Text("主畫面").tag(IslandTypeManager.IslandType.exten)
                    Text("檔案管理").tag(IslandTypeManager.IslandType.Drop)
                    Text("硬體狀態").tag(IslandTypeManager.IslandType.Hardware)
                    Text("音樂播放器").tag(IslandTypeManager.IslandType.Music)
                    Text("時鐘與行事曆").tag(IslandTypeManager.IslandType.Clock)
                }
                Text("選擇每次展開動態島時要開啟的功能。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("動態島與顯示器") {
                Picker("顯示位置", selection: screenBinding) {
                    Text("主要顯示器").tag(0)
                    Text("內建顯示器（優先）").tag(-1)
                    ForEach(screens.filter { $0.index != 0 }) { item in
                        Text(item.name).tag(item.index)
                    }
                    if selectedScreenPosition != -1 && selectedScreenPosition != 0 &&
                        !screens.contains(where: { $0.index == selectedScreenPosition }) {
                        Text("原先選擇的顯示器（未連接）").tag(selectedScreenPosition)
                    }
                }
                LabeledContent("目前使用") {
                    Text(ScreenMonitor.getNowScreen().localizedName)
                        .foregroundStyle(.secondary)
                }
                if IslandTypeManager.hasNotch {
                    LabeledContent("瀏海外觀") {
                        Text("貼合實體瀏海")
                            .foregroundStyle(.secondary)
                    }
                    Text("目前顯示器具有實體瀏海，固定使用貼合樣式。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Picker("瀏海外觀", selection: appearanceBinding) {
                        ForEach(IslandAppearance.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    Text(appearanceDescription)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("系統事件") {
                Toggle("解鎖時顯示動畫", isOn: $unlockAnimation)
                Toggle("電源接上或拔除時顯示提示", isOn: $powerToast)
                Toggle("耳機連線時顯示提示", isOn: $headphoneToast)
                Text("只控制動態島上的提示，不影響系統原有的電源與鎖定功能。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("音量與亮度提示") {
                Toggle("以動態島取代系統音量提示", isOn: $volumeHUD)
                Toggle("以動態島取代系統亮度提示", isOn: $brightnessHUD)
                Text(systemAdjustment.status)
                    .font(.caption).foregroundStyle(.secondary)
                if volumeHUD || brightnessHUD {
                    Button("授權／重新連接按鍵攔截") { systemAdjustment.requestPermissions() }
                    Text("遠端控制期間不會顯示本機動態島提示。未支援的硬體、展開中的大窗和等待確認的計時通知保留系統原生操作。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("軟體更新") {
                LabeledContent("目前版本") {
                    Text("\(updates.currentVersion) (\(updates.currentBuild))")
                        .foregroundStyle(.secondary)
                }
                if updates.installationAvailable {
                    Toggle("自動檢查更新", isOn: Binding(
                        get: { updates.automaticallyChecks },
                        set: { updates.setAutomaticChecks($0) }
                    ))
                    Text("啟動時及每小時背景檢查，有新版時會先詢問，確認後才下載與安裝。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("檢查更新…") { updates.checkForUpdates() }
                    .disabled(!updates.canCheckForUpdates)
                if !updates.status.isEmpty {
                    Text(updates.status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                #if canImport(Sparkle)
                if let release = updates.availableRelease {
                    DisclosureGroup("更新至 \(release.tagName) 的累積更新說明") {
                        ScrollView {
                            GitHubReleaseHistoryView(history: updates.availableHistory ??
                                .init(releases: [release], targetVersion: release.tagName, isComplete: false))
                        }
                        .frame(maxHeight: 240)
                        Link("查看完整發布說明", destination: release.releasePage)
                    }
                }
                #endif
                Link("GitHub Releases", destination: GitHubReleaseLookup.releasesURL)
            }

            Section("其他") {
                LabeledContent("耳機 3D 模型") {
                    VStack(alignment: .trailing, spacing: 3) {
                        Link("Taohid Animation", destination: URL(string: "https://sketchfab.com/3d-models/apple-airpods-realistic-3d-model-df042b48654d4deebe120f4527c2d2cc")!)
                        Link("CC BY 4.0 · 已移除充電盒", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                            .font(.caption)
                    }
                }
#if DEBUG
                LabeledContent("建置模式") {
                    Text("Debug").foregroundStyle(.secondary)
                }
#endif
                Button("恢復此頁預設值") { restoreDefaults() }
                Text("登入時自動啟動不會被重設。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("基本設定")
        .onAppear {
            updates.start()
            homeViewType = IslandTypeManager.shared.defaultWindowType
            selectedScreenPosition = defaultWindowPos
            screens = getAllScreenInfo()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            ScreenMonitor.invalidateCache()
            screens = getAllScreenInfo()
        }
        .onChange(of: volumeHUD) { _, _ in systemAdjustment.refresh() }
        .onChange(of: brightnessHUD) { _, _ in systemAdjustment.refresh() }
        .onChange(of: appearance) { _, _ in
            guard !IslandTypeManager.hasNotch else { return }
            IslandTypeManager.shared.OutsideChangeIslandType(to: .hide, Animate: false, EnforceChange: true)
        }
    }

    private func restoreDefaults() {
        defaultPageBinding.wrappedValue = .exten
        screenBinding.wrappedValue = 0
        appearance = IslandAppearance.defaultStyle.rawValue
        unlockAnimation = true
        powerToast = true
        headphoneToast = true
        volumeHUD = true
        brightnessHUD = true
    }
}
