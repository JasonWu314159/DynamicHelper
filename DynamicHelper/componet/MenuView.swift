//
//  MenuView.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 4/23/25.
//

import SwiftUI

struct MenuView: View {
    @ObservedObject private var island = IslandTypeManager.shared
    
    @AppStorage(InteractionPreferences.volumeButton) private var showVolume = true
    @AppStorage(InteractionPreferences.remoteButton) private var showRemote = true
    @AppStorage(InteractionPreferences.batteryIndicator) private var showBattery = true

    var appDelegate: AppDelegate
    
    var body: some View {
        VStack{
            HStack(spacing: 0){
                MenuItemButton(systemName: "gearshape.fill",onTap: {appDelegate.showSettingsWindow()})
                    .frame(width: IslandTypeManager.NotchHeight , height: IslandTypeManager.NotchHeight)
                    .padding(.leading)
                MenuItemButton(
                    systemName: island.checkNowIslandTypeIs(.exten) ? "folder.fill" : "house.fill",
                    onTap: {FolderItemButtonAction()}
                )
                .frame(width: IslandTypeManager.NotchHeight , height: IslandTypeManager.NotchHeight)
                if showVolume {
                    SoundController()
                        .frame(minWidth: IslandTypeManager.NotchHeight, maxHeight: IslandTypeManager.NotchHeight)
                }
                
                Spacer()
                if showRemote {
                    MenuItemButton(systemName: "desktopcomputer.and.macbook",onTap: {appDelegate.showRemoteControlChooseWindow()}, width: 35)
                        .frame(width: IslandTypeManager.NotchHeight*1.1, height: IslandTypeManager.NotchHeight)
                        .help(CompactActivityKind.remote.title)
                        .accessibilityLabel(CompactActivityKind.remote.title)
                }
                
                MenuItemButton(
                    systemName: island.isLock ? "lock.fill" : "lock.open.fill",
                    onTap: {island.isLock = !island.isLock}
                )
                .frame(width: IslandTypeManager.NotchHeight , height: IslandTypeManager.NotchHeight)
                if showBattery { BatteryView() }
                    
            }.frame(height: IslandTypeManager.NotchHeight*1.2,alignment: .center)

        }
    }
    
    func FolderItemButtonAction(){
        island
            .OutsideChangeIslandType(
                to: island.getNowIslandType() == .exten ? .Drop : .exten,
                Animate: true
            )
    }
}
