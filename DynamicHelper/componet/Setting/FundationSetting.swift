//
//  FundationSetting.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/9/24.
//

import SwiftUI
import LaunchAtLogin


struct FundationSetting: View {
    @AppStorage(IslandAppearance.storageKey) private var appearance = IslandAppearance.defaultStyle.rawValue
    @State private var homeViewType: IslandTypeManager.IslandType = IslandTypeManager.shared.defaultWindowType
    @State private var SelectWindowPos: Int = defaultWindowPos
    @State private var screens: [ScreenInfo] = getAllScreenInfo()
    var body: some View {
        VStack {
            HStack {
                Text("初始畫面")
                Spacer()
                Picker("", selection: $homeViewType) {
                    Text("上一次打開").tag(IslandTypeManager.IslandType.hide)
                    Text("預設").tag(IslandTypeManager.IslandType.exten)
                    Text("檔案").tag(IslandTypeManager.IslandType.Drop)
                    Text("硬體狀態").tag(IslandTypeManager.IslandType.Hardware)
                    Text("音樂播放器").tag(IslandTypeManager.IslandType.Music)
                    Text("時鐘與行事曆").tag(IslandTypeManager.IslandType.Clock)
                }.onAppear {
                    homeViewType = IslandTypeManager.shared.defaultWindowType
                }
                .onChange(of: homeViewType) { _, newValue in
                    IslandTypeManager.shared.defaultWindowType = newValue
                    if newValue != .hide {
                        IslandTypeManager.shared.lastWindowType = newValue
                    }
                    saveSettings()
                }
                .frame(width: 150)
            }
            HStack {
                Text("瀏海外觀")
                Spacer()
                Picker("", selection: $appearance) {
                    ForEach(IslandAppearance.allCases) { style in
                        Text(style.title).tag(style.rawValue)
                    }
                }
                .frame(width: 150)
                .onChange(of: appearance) { _, _ in
                    IslandTypeManager.shared.OutsideChangeIslandType(to: .hide, Animate: false, EnforceChange: true)
                }
            }
            HStack {
                Text("視窗位置")
                Spacer()
                Picker("", selection: $SelectWindowPos) {
                    ForEach(screens) { item in
                        if item.isBuiltin {
                            Text("內建顯示器 \(item.screen.localizedName)").tag(-1)
                        }
                    }
                    ForEach(screens) { item in
                        Text(item.name).tag(item.index)
                    }
                }.onAppear {
                    screens = getAllScreenInfo()
                    SelectWindowPos = defaultWindowPos
                    if SelectWindowPos >= screens.count {
                        SelectWindowPos = -1
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
                    screens = getAllScreenInfo()
                }
                .onChange(of: SelectWindowPos) { _, newValue in
                    defaultWindowPos = newValue
                    saveSettings()
                    IslandTypeManager.shared.OutsideChangeIslandType(to: .hide, EnforceChange: true)
                }
                .frame(width: 150)
            }
            Spacer()
            HStack {
                Text("登入時啟動")
                Spacer()
                LaunchAtLogin.Toggle("")
            }
            Spacer()
#if DEBUG
            Text("In Debug mode\nLaunch by Xcode")
#endif
        }
        .navigationTitle("基本設定")
    }
}
