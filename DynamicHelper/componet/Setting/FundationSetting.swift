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
                Text("只控制動態島上的提示，不影響系統原有的電源與鎖定功能。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("其他") {
                LabeledContent("版本") {
                    Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                        .foregroundStyle(.secondary)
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
            homeViewType = IslandTypeManager.shared.defaultWindowType
            selectedScreenPosition = defaultWindowPos
            screens = getAllScreenInfo()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            ScreenMonitor.invalidateCache()
            screens = getAllScreenInfo()
        }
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
    }
}
