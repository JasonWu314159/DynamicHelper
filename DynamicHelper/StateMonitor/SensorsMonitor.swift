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
    private var powers: (CPU: Double, GPU: Double, ANE: Double, RAM: Double, PCI: Double) = (0.0, 0.0, 0.0, 0.0, 0.0)
    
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
        if self.channels != nil {
            var dict: Unmanaged<CFMutableDictionary>?
            self.subscription = IOReportCreateSubscription(nil, self.channels, &dict, 0, nil)
            dict?.release()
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
        
        if let (cpu, gpu, ane, ram, pci) = self.IOSensors() {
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
        guard let (cpu, gpu, ane, ram, pci) = self.IOSensors() else { return [] }
        return [
            Sensor(key: "CPU Power", name: "CPU Power", value: cpu, group: .CPU, type: .power, platforms: Platform.apple, isComputed: true),
            Sensor(key: "GPU Power", name: "GPU Power", value: gpu, group: .GPU, type: .power, platforms: Platform.apple, isComputed: true),
            Sensor(key: "ANE Power", name: "ANE Power", value: ane, group: .system, type: .power, platforms: Platform.apple, isComputed: true),
            Sensor(key: "RAM Power", name: "RAM Power", value: ram, group: .system, type: .power, platforms: Platform.apple, isComputed: true),
            Sensor(key: "PCI Power", name: "PCI Power", value: pci, group: .system, type: .power, platforms: Platform.apple, isComputed: true)
        ]
    }
    
    private func IOSensors() -> (Double, Double, Double, Double, Double)? {
        guard let subscription = self.subscription,
              let channels = self.channels,
              let sample = IOReportCreateSamples(subscription, channels, nil)?.takeRetainedValue(),
              let dict = sample as? [String: Any],
              let rawItems = dict["IOReportChannels"] else {
            return nil
        }
        let items = rawItems as! CFArray
        
        let prevCPU = self.powers.CPU
        let prevGPU = self.powers.GPU
        let prevANE = self.powers.ANE
        let prevRAM = self.powers.RAM
        let prevPCI = self.powers.PCI
        
        for i in 0..<CFArrayGetCount(items) {
            let dict = CFArrayGetValueAtIndex(items, i)
            let item = unsafeBitCast(dict, to: CFDictionary.self)
            
            guard let group = IOReportChannelGetGroup(item)?.takeUnretainedValue() as? String,
                  group == "Energy Model",
                  let channel = IOReportChannelGetChannelName(item)?.takeUnretainedValue() as? String,
                  let unit = IOReportChannelGetUnitLabel(item)?.takeUnretainedValue() as? String else { continue }
            
            let value = Double(IOReportSimpleGetIntegerValue(item, 0))
            
            if channel.hasSuffix("CPU Energy") {
                self.powers.CPU = value.power(unit)
            } else if channel.hasSuffix("GPU Energy") {
                self.powers.GPU = value.power(unit)
            } else if channel.starts(with: "ANE") {
                self.powers.ANE = value.power(unit)
            } else if channel.starts(with: "DRAM") {
                self.powers.RAM = value.power(unit)
            } else if channel.starts(with: "PCI") && channel.hasSuffix("Energy") {
                self.powers.PCI = value.power(unit)
            }
        }
        
        guard prevCPU != 0 else { return (0, 0, 0, 0, 0) } // omit first read
        
        return (
            self.powers.CPU - prevCPU,
            self.powers.GPU - prevGPU,
            self.powers.ANE - prevANE,
            self.powers.RAM - prevRAM,
            self.powers.PCI - prevPCI
        )
    }
}
