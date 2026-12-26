//
//  readers.swift
//  Sensors
//
//  Created by Serhiy Mytrovtsiy on 17/06/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa


class SensorsReader{
    static let shared: SensorsReader = SensorsReader()
    
    static let HIDtypes: [SensorType] = [.temperature, .voltage]
    
    internal var list: Sensors_List = Sensors_List()
    
    private var lastRead: Date = Date()
    private let firstRead: Date = Date()
    
    private var HIDState: Bool {
//        Store.shared.bool(key: "Sensors_hid", defaultValue: false)
        false
    }
    private var unknownSensorsState: Bool
    
    private var channels: CFMutableDictionary? = nil
    private var subscription: IOReportSubscriptionRef? = nil
    private var prevEnergySample: (samples: CFDictionary, time: TimeInterval)? = nil
    private var lastIOPowers: (CPU: Double, GPU: Double, ANE: Double, RAM: Double, PCI: Double) = (0.0, 0.0, 0.0, 0.0, 0.0)
    private var cpuZeroStreak: Int = 0
    private var cpuLiveStreak: Int = 0
    private var isCPUEnergyGated: Bool = false
    private var ramZeroStreak: Int = 0
    private var ramLiveStreak: Int = 0
    private var isRAMEnergyGated: Bool = false
    
    private let lock = NSLock()
    private var sensorIndexByKey: [String: Int] = [:]
    private var smcReadableIndices: [Int] = []
    private var cpuAvgIndices: [Int] = []
    private var gpuAvgIndices: [Int] = []
    
    init() {
        self.unknownSensorsState = false
//        self.unknownSensorsState = Store.shared.bool(key: "Sensors_unknown", defaultValue: false)
//        super.init(.sensors, callback: callback)
        
        self.channels = self.getChannels()
        if let ch = self.channels {
            var dict: Unmanaged<CFMutableDictionary>?
            self.subscription = IOReportCreateSubscription(nil, ch, &dict, 0, nil)
            if let retained = dict?.takeRetainedValue() {
                self.channels = retained
            }
        }
        
        let initialSensors = self.sensors()
        self.list.sensors = initialSensors
        self.rebuildIndexCache(from: initialSensors)
    }
    
    private func rebuildIndexCache(from sensors: [Sensor_p]) {
        var indexByKey: [String: Int] = Dictionary(minimumCapacity: sensors.count)
        var readable: [Int] = []
        var cpuAvg: [Int] = []
        var gpuAvg: [Int] = []
        
        for (i, s) in sensors.enumerated() {
            if indexByKey[s.key] == nil {
                indexByKey[s.key] = i
            }
            if s.group != .hid && !s.isComputed && (self.unknownSensorsState || s.group != .unknown) {
                readable.append(i)
            }
            if s.type == .temperature && s.average {
                if s.group == .CPU { cpuAvg.append(i) }
                else if s.group == .GPU { gpuAvg.append(i) }
            }
        }
        
        self.sensorIndexByKey = indexByKey
        self.smcReadableIndices = readable
        self.cpuAvgIndices = cpuAvg
        self.gpuAvgIndices = gpuAvg
    }
    
    private func sensors() -> [Sensor_p] {
        var availableSet = Set(SMC.shared.getAllKeys().filter { key in
            switch key.first {
            case "T", "V", "P", "I": return true
            default: return false
            }
        })
        var list: [Sensor_p] = []
        var sensorsList = SensorsList
        
        if let platform = SystemKit.shared.device.platform {
            sensorsList = sensorsList.filter({ $0.platforms.contains(platform) })
        }
        
        for s in sensorsList where !s.key.contains("%") {
            if availableSet.remove(s.key) != nil {
                list.append(s)
            }
        }
        for s in sensorsList where s.key.contains("%") {
            var index = 1
            for i in 0..<10 {
                let key = s.key.replacingOccurrences(of: "%", with: "\(i)")
                if availableSet.remove(key) != nil {
                    var sensor = s.copy()
                    sensor.key = key
                    sensor.name = s.name.replacingOccurrences(of: "%", with: "\(index)")
                    
                    list.append(sensor)
                    index += 1
                }
            }
        }
        if self.unknownSensorsState {
            for key in availableSet {
                var type: SensorType? = nil
                switch key.first {
                case "T": type = .temperature
                case "V": type = .voltage
                case "P": type = .power
                case "I": type = .current
                default: type = nil
                }
                if let t = type {
                    list.append(Sensor(key: key, name: key, group: .unknown, type: t, platforms: []))
                }
            }
        }
        
        for idx in list.indices {
            if let newValue = SMC.shared.getValue(list[idx].key) {
                list[idx].value = newValue
            }
        }
        
        var results: [Sensor_p] = []
        results += list.filter({ (s: Sensor_p) -> Bool in
            if s.type == .temperature && (s.value == 0 || s.value > 110) {
                return false
            } else if s.type == .current && s.value > 100 {
                return false
            }
            return true
        })
        
        #if arch(arm64)
        if self.HIDState {
            results += self.initHIDSensors()
        }
        results += self.initIOSensors()
        #endif
        results += self.initCalculatedSensors(results)
        
        return results
    }
    
    public func read() -> [Sensor_p] {
        lock.lock()
        defer { lock.unlock() }
        
        var sensors = self.list.sensors
        
        for i in self.smcReadableIndices where i < sensors.count {
            var newValue = SMC.shared.getValue(sensors[i].key) ?? 0
            if sensors[i].type == .temperature && sensors[i].group == .CPU &&
                (newValue < 10 || newValue > 120) { // fix for m2 broken sensors
                newValue = sensors[i].value
            }
            sensors[i].value = newValue
        }
        
        var cpuSum: Double = 0
        var cpuMax: Double = -.greatestFiniteMagnitude
        var cpuCount: Int = 0
        for i in self.cpuAvgIndices where i < sensors.count {
            let v = sensors[i].value
            cpuSum += v
            if v > cpuMax { cpuMax = v }
            cpuCount += 1
        }
        
        var gpuSum: Double = 0
        var gpuMax: Double = -.greatestFiniteMagnitude
        var gpuCount: Int = 0
        for i in self.gpuAvgIndices where i < sensors.count {
            let v = sensors[i].value
            gpuSum += v
            if v > gpuMax { gpuMax = v }
            gpuCount += 1
        }
        
        #if arch(arm64)
        if self.HIDState {
            for typ in SensorsReader.HIDtypes {
                let (page, usage, type) = self.m1Preset(type: typ)
                if let hidValues = AppleSiliconSensors(page, usage, type) {
                    hidValues.forEach { (key, value) in
                        guard let key = key as? String, let value = value as? Double, value < 300 && value >= 0 else {
                            return
                        }
                        if let idx = self.sensorIndexByKey[key], idx < sensors.count, sensors[idx].group == .hid {
                            sensors[idx].value = value
                        }
                    }
                }
            }
            
            var socSum: Double = 0
            var socMax: Double = -.greatestFiniteMagnitude
            var socCount: Int = 0
            for s in sensors {
                if s.key.hasPrefix("pACC MTR Temp") || s.key.hasPrefix("eACC MTR Temp") {
                    cpuSum += s.value
                    if s.value > cpuMax { cpuMax = s.value }
                    cpuCount += 1
                } else if s.key.hasPrefix("GPU MTR Temp") {
                    gpuSum += s.value
                    if s.value > gpuMax { gpuMax = s.value }
                    gpuCount += 1
                } else if s.key.hasPrefix("SOC MTR Temp") {
                    socSum += s.value
                    if s.value > socMax { socMax = s.value }
                    socCount += 1
                }
            }
            if socCount > 0 {
                if let idx = self.sensorIndexByKey["Average SOC"], idx < sensors.count {
                    sensors[idx].value = socSum / Double(socCount)
                }
                if let idx = self.sensorIndexByKey["Hottest SOC"], idx < sensors.count {
                    sensors[idx].value = socMax
                }
            }
        }
        
        if let (cpu, gpu, ane, ram, pci) = self.IOSensors(allowShortSample: !Thread.isMainThread) {
            if let idx = self.sensorIndexByKey["CPU Power"], idx < sensors.count { sensors[idx].value = cpu }
            if let idx = self.sensorIndexByKey["GPU Power"], idx < sensors.count { sensors[idx].value = gpu }
            if let idx = self.sensorIndexByKey["ANE Power"], idx < sensors.count { sensors[idx].value = ane }
            if let idx = self.sensorIndexByKey["RAM Power"], idx < sensors.count { sensors[idx].value = ram }
            if let idx = self.sensorIndexByKey["PCI Power"], idx < sensors.count { sensors[idx].value = pci }
        }
        #endif
        
        if cpuCount > 0 {
            if let idx = self.sensorIndexByKey["Average CPU"], idx < sensors.count {
                sensors[idx].value = cpuSum / Double(cpuCount)
            }
            if let idx = self.sensorIndexByKey["Hottest CPU"], idx < sensors.count {
                sensors[idx].value = cpuMax
            }
        }
        if gpuCount > 0 {
            if let idx = self.sensorIndexByKey["Average GPU"], idx < sensors.count {
                sensors[idx].value = gpuSum / Double(gpuCount)
            }
            if let idx = self.sensorIndexByKey["Hottest GPU"], idx < sensors.count {
                sensors[idx].value = gpuMax
            }
        }
        
        if let pstrIdx = self.sensorIndexByKey["PSTR"], pstrIdx < sensors.count, sensors[pstrIdx].value > 0 {
            let now = Date()
            let sinceLastRead = now.timeIntervalSince(self.lastRead)
            let sinceFirstRead = now.timeIntervalSince(self.firstRead)
            
            if let totalIdx = self.sensorIndexByKey["Total System Consumption"], totalIdx < sensors.count, sinceLastRead > 0 {
                sensors[totalIdx].value += sensors[pstrIdx].value * sinceLastRead / 3600
                if let avgIdx = self.sensorIndexByKey["Average System Total"], avgIdx < sensors.count, sinceFirstRead > 0 {
                    sensors[avgIdx].value = sensors[totalIdx].value * 3600 / sinceFirstRead
                }
            }
            
            self.lastRead = now
        }
        
        // cut off low dc in voltage
        if let idx = self.sensorIndexByKey["VD0R"], idx < sensors.count, sensors[idx].value < 0.4 {
            sensors[idx].value = 0
        }
        // cut off low dc in current
        if let idx = self.sensorIndexByKey["ID0R"], idx < sensors.count, sensors[idx].value < 0.05 {
            sensors[idx].value = 0
        }
        
        self.list.sensors = sensors
        return sensors
    }
    
    private func initCalculatedSensors(_ sensors: [Sensor_p]) -> [Sensor_p] {
        var list: [Sensor_p] = []
        
        var cpuSensors = sensors.filter({ $0.group == .CPU && $0.type == .temperature && $0.average }).map{ $0.value }
        var gpuSensors = sensors.filter({ $0.group == .GPU && $0.type == .temperature && $0.average }).map{ $0.value }
        
        #if arch(arm64)
        if self.HIDState {
            cpuSensors += sensors.filter({ $0.key.hasPrefix("pACC MTR Temp") || $0.key.hasPrefix("eACC MTR Temp") }).map{ $0.value }
            gpuSensors += sensors.filter({ $0.key.hasPrefix("GPU MTR Temp") }).map{ $0.value }
        }
        #endif
        
        
        if !cpuSensors.isEmpty {
            let value = cpuSensors.reduce(0, +) / Double(cpuSensors.count)
            list.append(Sensor(key: "Average CPU", name: "Average CPU", value: value, group: .CPU, type: .temperature, platforms: Platform.all, isComputed: true))
            if let max = cpuSensors.max() {
                list.append(Sensor(key: "Hottest CPU", name: "Hottest CPU", value: max, group: .CPU, type: .temperature, platforms: Platform.all, isComputed: true))
            }
        }
        if !gpuSensors.isEmpty {
            let value = gpuSensors.reduce(0, +) / Double(gpuSensors.count)
            list.append(Sensor(key: "Average GPU", name: "Average GPU", value: value, group: .GPU, type: .temperature, platforms: Platform.all, isComputed: true))
            if let max = gpuSensors.max() {
                list.append(Sensor(key: "Hottest GPU", name: "Hottest GPU", value: max, group: .GPU, type: .temperature, platforms: Platform.all, isComputed: true))
            }
        }
        
        // Init total power since launched, only if Total Power sensor is available
        if sensors.contains(where: { $0.key == "PSTR"}) {
            list.append(Sensor(key: "Total System Consumption", name: "Total System Consumption", value: 0, group: .sensor, type: .energy, platforms: Platform.all, isComputed: true))
            list.append(Sensor(key: "Average System Total", name: "Average System Total", value: 0, group: .sensor, type: .power, platforms: Platform.all, isComputed: true))
        }
        
        return list.filter({ (s: Sensor_p) -> Bool in
            switch s.type {
            case .temperature:
                return s.value < 110 && s.value >= 0
            case .voltage:
                return s.value < 300 && s.value >= 0
            case .current:
                return s.value < 100 && s.value >= 0
            default: return true
            }
        }).sorted { $0.key.lowercased() < $1.key.lowercased() }
    }
    
    public func unknownCallback() {
        self.unknownSensorsState = false
//        self.unknownSensorsState = Store.shared.bool(key: "Sensors_unknown", defaultValue: false)
    }
}

// MARK: - Fans


// MARK: - HID sensors

extension SensorsReader {
    private func m1Preset(type: SensorType) -> (Int32, Int32, Int32) {
        var page: Int32 = 0
        var usage: Int32 = 0
        var eventType: Int32 = kIOHIDEventTypeTemperature
        
        //  usagePage:
        //    kHIDPage_AppleVendor                        = 0xff00,
        //    kHIDPage_AppleVendorTemperatureSensor       = 0xff05,
        //    kHIDPage_AppleVendorPowerSensor             = 0xff08,
        //    kHIDPage_GenericDesktop
        //
        //  usage:
        //    kHIDUsage_AppleVendor_TemperatureSensor     = 0x0005,
        //    kHIDUsage_AppleVendorPowerSensor_Current    = 0x0002,
        //    kHIDUsage_AppleVendorPowerSensor_Voltage    = 0x0003,
        //    kHIDUsage_GD_Keyboard
        //
        
        switch type {
        case .temperature:
            page = 0xff00
            usage = 0x0005
            eventType = kIOHIDEventTypeTemperature
        case .current:
            page = 0xff08
            usage = 0x0002
            eventType = kIOHIDEventTypePower
        case .voltage:
            page = 0xff08
            usage = 0x0003
            eventType = kIOHIDEventTypePower
        case .power, .energy, .fan: break
        }
        
        return (page, usage, eventType)
    }
    
    private func initHIDSensors() -> [Sensor] {
        var list: [Sensor] = []
        
        for typ in SensorsReader.HIDtypes {
            let (page, usage, type) = self.m1Preset(type: typ)
            if let sensors = AppleSiliconSensors(page, usage, type) {
                sensors.forEach { (key, value) in
                    guard let key = key as? String, let value = value as? Double else {
                        return
                    }
                    var name: String = key
                    
                    HIDSensorsList.forEach { (s: Sensor) in
                        if s.key.contains("%") {
                            var index = 1
                            for i in 0..<64 {
                                if s.key.replacingOccurrences(of: "%", with: "\(i)") == key {
                                    name = s.name.replacingOccurrences(of: "%", with: "\(index)")
                                }
                                index += 1
                            }
                        } else if s.key == key {
                            name = s.name
                        }
                    }
                    
                    list.append(Sensor(
                        key: key,
                        name: name,
                        value: value,
                        group: .hid,
                        type: typ,
                        platforms: Platform.all
                    ))
                }
            }
        }
        
        let socSensors = list.filter({ $0.key.hasPrefix("SOC MTR Temp") }).map{ $0.value }
        if !socSensors.isEmpty {
            let value = socSensors.reduce(0, +) / Double(socSensors.count)
            list.append(Sensor(key: "Average SOC", name: "Average SOC", value: value, group: .hid, type: .temperature, platforms: Platform.all))
            if let max = socSensors.max() {
                list.append(Sensor(key: "Hottest SOC", name: "Hottest SOC", value: max, group: .hid, type: .temperature, platforms: Platform.all))
            }
        }
        
        return list.filter({ (s: Sensor_p) -> Bool in
            switch s.type {
            case .temperature:
                return s.value < 110 && s.value >= 0
            case .voltage:
                return s.value < 300 && s.value >= 0
            case .current:
                return s.value < 100 && s.value >= 0
            default: return true
            }
        }).sorted { $0.key.lowercased() < $1.key.lowercased() }
    }
    
    public func HIDCallback() {
        lock.lock()
        defer { lock.unlock() }
        var updated = self.list.sensors
        if self.HIDState {
            updated += self.initHIDSensors()
        } else {
            updated = updated.filter({ $0.group != .hid })
        }
        self.list.sensors = updated
        self.rebuildIndexCache(from: updated)
    }
}

// MARK: - Apple Silicon power sensors

extension SensorsReader {
    private func getChannels() -> CFMutableDictionary? {
        let channelNames: [(String, String?)] = [("Energy Model", nil)]
        
        var channels: [CFDictionary] = []
        for (gname, sname) in channelNames {
            let channel = IOReportCopyChannelsInGroup(gname as CFString?, sname as CFString?, 0, 0, 0)
            guard let channel = channel?.takeRetainedValue() else { continue }
            channels.append(channel)
        }
        
        guard let chan = channels.first else { return nil }
        for i in 1..<channels.count {
            IOReportMergeChannels(chan, channels[i], nil)
        }
        
        let size = CFDictionaryGetCount(chan)
        guard let channel = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, size, chan),
              let chan = channel as? [String: Any], chan["IOReportChannels"] != nil else {
            return nil
        }
        
        return channel
    }
    
    private func initIOSensors() -> [Sensor] {
        let initial = self.IOSensors(allowShortSample: false) ?? (0, 0, 0, 0, 0)
        return [
            Sensor(key: "CPU Power", name: "CPU Power", value: initial.0, group: .CPU, type: .power, platforms: Platform.apple, isComputed: true),
            Sensor(key: "GPU Power", name: "GPU Power", value: initial.1, group: .GPU, type: .power, platforms: Platform.apple, isComputed: true),
            Sensor(key: "ANE Power", name: "ANE Power", value: initial.2, group: .system, type: .power, platforms: Platform.apple, isComputed: true),
            Sensor(key: "RAM Power", name: "RAM Power", value: initial.3, group: .system, type: .power, platforms: Platform.apple, isComputed: true),
            Sensor(key: "PCI Power", name: "PCI Power", value: initial.4, group: .system, type: .power, platforms: Platform.apple, isComputed: true)
        ]
    }
    
    private func energyToJoules(_ value: Double, unit: String) -> Double {
        switch unit.trimmingCharacters(in: .whitespaces) {
        case "J": return value
        case "mJ": return value / 1e3
        case "uJ": return value / 1e6
        case "nJ": return value / 1e9
        default: return value.power(unit)
        }
    }
    
    private func readSMCPower(keys: [String]) -> Double? {
        for key in keys {
            if let v = SMC.shared.getValue(key), v.isFinite, v > 0.01, v < 300 {
                return v
            }
        }
        return nil
    }
    
    private func takeEnergySample() -> (samples: CFDictionary, time: TimeInterval)? {
        guard let subscription = self.subscription,
              let channels = self.channels,
              let sample = IOReportCreateSamples(subscription, channels, nil)?.takeRetainedValue() else {
            return nil
        }
        return (sample, ProcessInfo.processInfo.systemUptime)
    }
    
    private func IOSensors(allowShortSample: Bool = true) -> (Double, Double, Double, Double, Double)? {
        var cpuWatts: Double? = nil
        var gpuWatts: Double? = nil
        var aneWatts: Double? = nil
        var ramWatts: Double? = nil
        var pciWatts: Double? = nil
        
        if let first = self.takeEnergySample() {
            var baseline: (samples: CFDictionary, time: TimeInterval)? = nil
            var current: (samples: CFDictionary, time: TimeInterval) = first
            
            if let existing = self.prevEnergySample,
               first.time - existing.time >= 0.12,
               first.time - existing.time <= 4.0 {
                baseline = existing
                current = first
            } else if allowShortSample {
                baseline = first
                Thread.sleep(forTimeInterval: 0.15)
                current = self.takeEnergySample() ?? first
            }
            
            self.prevEnergySample = current
            
            if let baseline {
                let elapsed = current.time - baseline.time
                if elapsed > 0.02,
                   let diffCF = IOReportCreateSamplesDelta(baseline.samples, current.samples, nil),
                   let dict = diffCF.takeRetainedValue() as? [String: Any],
                   let rawItems = dict["IOReportChannels"] {
                    let items = rawItems as! CFArray
                    var cpuJ: Double = 0, gpuJ: Double = 0, aneJ: Double = 0, ramJ: Double = 0, pciJ: Double = 0
                    var hasCPU = false, hasGPU = false, hasANE = false, hasRAM = false, hasPCI = false
                    
                    for i in 0..<CFArrayGetCount(items) {
                        let ptr = CFArrayGetValueAtIndex(items, i)
                        let item = unsafeBitCast(ptr, to: CFDictionary.self)
                        
                        guard let group = IOReportChannelGetGroup(item)?.takeUnretainedValue() as? String,
                              group == "Energy Model",
                              let channel = IOReportChannelGetChannelName(item)?.takeUnretainedValue() as? String,
                              let unit = IOReportChannelGetUnitLabel(item)?.takeUnretainedValue() as? String else { continue }
                        
                        let raw = Double(IOReportSimpleGetIntegerValue(item, 0))
                        let j = self.energyToJoules(raw, unit: unit)
                        guard j >= 0 else { continue }
                        
                        if channel.hasSuffix("CPU Energy") {
                            cpuJ += j; hasCPU = true
                        } else if channel.hasSuffix("GPU Energy") {
                            gpuJ += j; hasGPU = true
                        } else if channel.hasPrefix("ANE") {
                            aneJ += j; hasANE = true
                        } else if channel.hasPrefix("DRAM") {
                            ramJ += j; hasRAM = true
                        } else if (channel.hasPrefix("PCI") || channel.hasPrefix("apcie")) && channel.hasSuffix("Energy") {
                            pciJ += j; hasPCI = true
                        }
                    }
                    
                    if hasCPU {
                        let w = cpuJ / elapsed
                        if w.isFinite && w > 0.01 && w < 300 {
                            self.cpuZeroStreak = 0
                            self.cpuLiveStreak += 1
                            if !self.isCPUEnergyGated || self.cpuLiveStreak >= 2 {
                                self.isCPUEnergyGated = false
                                cpuWatts = w
                            }
                        } else if cpuJ == 0 {
                            self.cpuLiveStreak = 0
                            self.cpuZeroStreak += 1
                            if self.cpuZeroStreak >= 2 { self.isCPUEnergyGated = true }
                        }
                    }
                    
                    if hasGPU {
                        let w = gpuJ / elapsed
                        if w.isFinite && w >= 0 && w < 300 { gpuWatts = w }
                    }
                    
                    if hasANE {
                        let w = aneJ / elapsed
                        if w.isFinite && w >= 0 && w < 100 { aneWatts = w }
                    }
                    
                    if hasRAM {
                        let w = ramJ / elapsed
                        if w.isFinite && w > 0.01 && w < 100 {
                            self.ramZeroStreak = 0
                            self.ramLiveStreak += 1
                            if !self.isRAMEnergyGated || self.ramLiveStreak >= 2 {
                                self.isRAMEnergyGated = false
                                ramWatts = w
                            }
                        } else if ramJ == 0 {
                            self.ramLiveStreak = 0
                            self.ramZeroStreak += 1
                            if self.ramZeroStreak >= 2 { self.isRAMEnergyGated = true }
                        }
                    }
                    
                    if hasPCI {
                        let w = pciJ / elapsed
                        if w.isFinite && w >= 0 && w < 100 { pciWatts = w }
                    }
                }
            }
        }
        
        // SMC fallbacks when macOS gates IOReport Energy Model counters (e.g. CPU / RAM on macOS 27)
        if cpuWatts == nil {
            cpuWatts = self.readSMCPower(keys: ["PHPC", "PZC0", "PHPS", "PMVC", "PCPC", "PCPT", "PCPR", "PCTR", "PC0C", "PC0R"])
        }
        if ramWatts == nil {
            ramWatts = self.readSMCPower(keys: ["PZD1", "PMTR", "PC3C"])
        }
        if gpuWatts == nil {
            gpuWatts = self.readSMCPower(keys: ["PG0C", "PG0R", "PG1R", "PCPG", "PCGC", "PCGM"])
        }
        
        let resolved = (
            CPU: cpuWatts ?? self.lastIOPowers.CPU,
            GPU: gpuWatts ?? self.lastIOPowers.GPU,
            ANE: aneWatts ?? self.lastIOPowers.ANE,
            RAM: ramWatts ?? self.lastIOPowers.RAM,
            PCI: pciWatts ?? self.lastIOPowers.PCI
        )
        self.lastIOPowers = resolved
        return (resolved.CPU, resolved.GPU, resolved.ANE, resolved.RAM, resolved.PCI)
    }
}
