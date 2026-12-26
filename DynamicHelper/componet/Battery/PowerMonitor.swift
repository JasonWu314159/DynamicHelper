//
//  PowerMonitor.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/9/28.
//

import IOKit.ps
import SwiftUI
import AppKit

final class PowerMonitor: ObservableObject {
    static let shared = PowerMonitor()
    
    struct BatteryInfo: Equatable {
        let isPluggedIn: Bool       // 是否插著電
        let isCharging: Bool        // 是否正在充電（即實際充電行為）
        let percentage: Int         // 電量百分比
    }
    
    @Published private(set) var batteryInfo: BatteryInfo
    
    private var runLoopSource: CFRunLoopSource?
    private var attachedRunLoop: CFRunLoop?
    private var lastPluggedInState: Bool
    private var hideChargeWorkItem: DispatchWorkItem?
    
    init() {
        let initial = PowerMonitor.getBatteryInfo() ?? BatteryInfo(isPluggedIn: false, isCharging: false, percentage: 0)
        self.batteryInfo = initial
        self.lastPluggedInState = initial.isPluggedIn
        
        let loop = CFRunLoopGetMain()
        let context = Unmanaged.passUnretained(self).toOpaque()
        
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context = context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            
            DispatchQueue.main.async {
                monitor.handlePluggedInEvent()
            }
            
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(loop, source, .defaultMode)
            self.runLoopSource = source
            self.attachedRunLoop = loop
        }
    }
    
    deinit {
        hideChargeWorkItem?.cancel()
        if let source = runLoopSource, let loop = attachedRunLoop {
            CFRunLoopRemoveSource(loop, source, .defaultMode)
        }
    }
    
    func refreshNow() {
        guard let info = PowerMonitor.getBatteryInfo() else { return }
        if batteryInfo != info {
            batteryInfo = info
        }
    }
    
    func handlePluggedInEvent() {
        guard let info = PowerMonitor.getBatteryInfo() else { return }
        if batteryInfo != info {
            batteryInfo = info
        }
        if info.isPluggedIn != lastPluggedInState {
            monitorChargeEvent()
        }
        lastPluggedInState = info.isPluggedIn
    }
    
    func monitorChargeEvent() {
        guard InteractionPreferences.enabled(InteractionPreferences.powerToast) else { return }
        let showTime = 3.0
        hideChargeWorkItem?.cancel()
        if IslandTypeManager.shared.getNowIslandType().level < IslandTypeManager.StandardSizeLevel {
            IslandTypeManager.shared.OutsideChangeIslandType(to: .onCharge)
        }
        let work = DispatchWorkItem {
            if IslandTypeManager.shared.checkNowIslandTypeIs(.onCharge) {
                IslandTypeManager.shared.OutsideChangeIslandType(to: .hide)
            }
        }
        hideChargeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + showTime, execute: work)
    }
    
    
    static func getBatteryInfo() -> BatteryInfo? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef],
              let source = sources.first,
              let description = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any]
        else {
            return nil
        }

        guard let currentCapacity = description[kIOPSCurrentCapacityKey as String] as? Int,
              let maxCapacity = description[kIOPSMaxCapacityKey as String] as? Int,
              maxCapacity > 0,
              let isCharging = description[kIOPSIsChargingKey as String] as? Bool,
              let powerSourceState = description[kIOPSPowerSourceStateKey as String] as? String
        else {
            return nil
        }

        let isPluggedIn = (powerSourceState == kIOPSACPowerValue)
        let percentage = Int((Double(currentCapacity) / Double(maxCapacity)) * 100)

        return BatteryInfo(isPluggedIn: isPluggedIn, isCharging: isCharging, percentage: percentage)
    }
    
    
    static func openActivityMonitor() {
        // 先啟動並置前
        let path = "/System/Applications/Utilities/Activity Monitor.app"
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.open(url)
    }

}
