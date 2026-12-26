//
//  BatteryView.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/4/13.
//

import IOKit.ps
import SwiftUI
import AppKit


struct BatteryView: View {
    
    @ObservedObject private var status: StatusModel = .shared
    @ObservedObject private var powerMonitor: PowerMonitor = .shared
    @State private var percentage: Int = PowerMonitor.shared.batteryInfo.percentage
    @State private var isCharging: Bool = PowerMonitor.shared.batteryInfo.isCharging
    @State private var isPluggedIn: Bool = PowerMonitor.shared.batteryInfo.isPluggedIn
    @State private var level: CGFloat = CGFloat(PowerMonitor.shared.batteryInfo.percentage) / 100.0
    @State private var isShowingChargingIcon: Bool = true
    @State private var showIconWorkItem: DispatchWorkItem?

    var body: some View {
        HStack(spacing: 0) {
            Text("\(percentage)%")
                .foregroundColor(.white)
                .font(.caption)
            CustomBatteryView(level: $level, isCharge: $isCharging)
            if !isCharging && isPluggedIn {
                Image(systemName: "powerplug.portrait.fill")
                    .foregroundStyle(.white)
                    .opacity(isShowingChargingIcon ? 1 : 0)
            } else if isCharging {
                Image(systemName: "bolt.fill")
                    .foregroundStyle(.green)
                    .opacity(isShowingChargingIcon ? 1 : 0)
            } else if IslandTypeManager.shared.checkNowIslandTypeIs(.onCharge) {
                Image(systemName: "bolt.fill")
                    .foregroundStyle(.black)
            }
        }
        .padding(10)
        .hoverPressEffect(HBG: 0.4, CR: 5, BGP: 5) {
            if NSEvent.modifierFlags.contains(.command) {
                PowerMonitor.openActivityMonitor()
                return
            } else {
                if IslandTypeManager.shared.checkNowIslandTypeIs(.Hardware) {
                    StatusModel.shared.setNowType(.home)
                } else {
                    IslandTypeManager.shared
                        .OutsideChangeIslandType(to: .Hardware, Animate: true)
                }
            }
        }
        .padding(.trailing, 10)
        .frame(height: IslandTypeManager.NotchHeight)
        .onAppear {
            powerMonitor.refreshNow()
            applyBatteryInfo(powerMonitor.batteryInfo)
            if IslandTypeManager.shared.checkNowIslandTypeIs(.onCharge) && isPluggedIn {
                isShowingChargingIcon = false
                showIconWorkItem?.cancel()
                let work = DispatchWorkItem {
                    isShowingChargingIcon = true
                }
                showIconWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
            }
        }
        .onChange(of: powerMonitor.batteryInfo) { _, newInfo in
            applyBatteryInfo(newInfo)
        }
        .onDisappear {
            showIconWorkItem?.cancel()
            showIconWorkItem = nil
        }
        .contextMenu {
            ForEach(StatusModel.statusType.allCases) { infoLabel in
                Button() {
                    if !IslandTypeManager.shared.checkNowIslandTypeIs(.Hardware) {
                        IslandTypeManager.shared.OutsideChangeIslandType(to: .Hardware)
                    }
                    withAnimation {
                        StatusModel.shared.setNowType(infoLabel)
                    }
                } label: {
                    Label(infoLabel.rawValue, systemImage: infoLabel.icon)
                }
            }
            id(status.nowType)
        }
    }

    private func applyBatteryInfo(_ info: PowerMonitor.BatteryInfo) {
        if percentage != info.percentage { percentage = info.percentage }
        if isCharging != info.isCharging { isCharging = info.isCharging }
        if isPluggedIn != info.isPluggedIn { isPluggedIn = info.isPluggedIn }
        let newLevel = CGFloat(info.percentage) / 100.0
        if level != newLevel { level = newLevel }
    }
}




