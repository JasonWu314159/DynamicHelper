//
//  GPUUsageReader.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/6/7.
//

import Foundation
import AppKit
import IOKit
import IOKit.graphics
import Metal

public struct device {
    public let vendor: String?
    public let model: String
    public let pci: String
    public var used: Bool
}

let vendors: [Data: String] = [
    Data.init([0x86, 0x80, 0x00, 0x00]): "Intel",
    Data.init([0x02, 0x10, 0x00, 0x00]): "AMD"
]

public typealias GPU_type = String
public enum GPU_types: GPU_type {
    case unknown = ""
    
    case integrated = "i"
    case external = "e"
    case discrete = "d"
}

public struct GPU_Info: Codable {
    public let id: String
    public let type: GPU_type
    
    public let IOClass: String
    public var vendor: String? = nil
    public let model: String
    public var cores: Int? = nil
    
    public var state: Bool = true
    
    public var fanSpeed: Int? = nil
    public var coreClock: Int? = nil
    public var memoryClock: Int? = nil
    public var temperature: Double? = nil
    public var utilization: Double? = nil
    public var renderUtilization: Double? = nil
    public var tilerUtilization: Double? = nil
    public var inUseMemory: UInt64? = nil
    public var allocMemory: UInt64? = nil
    public var maxWorkingSetSize: UInt64? = nil
    
    init(id: String, type: GPU_type, IOClass: String, vendor: String? = nil, model: String, cores: Int?, utilization: Double? = nil, render: Double? = nil, tiler: Double? = nil) {
        self.id = id
        self.type = type
        self.IOClass = IOClass
        self.vendor = vendor
        self.model = model
        self.cores = cores
        self.utilization = utilization
        self.renderUtilization = render
        self.tilerUtilization = tiler
    }
    
    public func remote() -> String {
        var id = self.id
        if self.id.isEmpty {
            id = "0"
        }
        return "\(id),1,\(self.utilization ?? 0),\(self.renderUtilization ?? 0),\(self.tilerUtilization ?? 0),,"
    }
}

public class GPUs: Codable {
    private var queue: DispatchQueue = DispatchQueue(label: "eu.exelban.Stats.GPU.SynchronizedArray")
    
    private var _list: [GPU_Info] = []
    public var list: [GPU_Info] {
        get { self.queue.sync { self._list } }
        set { self.queue.sync { self._list = newValue } }
    }
    
    enum CodingKeys: String, CodingKey {
        case list
    }
    
    required public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.list = try container.decode(Array<GPU_Info>.self, forKey: CodingKeys.list)
    }
    
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(list, forKey: .list)
    }
    
    init() {}
    
    internal func active() -> [GPU_Info] {
        return self.list.filter{ $0.state && $0.utilization != nil }.sorted{ $0.utilization ?? 0 > $1.utilization ?? 0 }
    }
    
    public func remote() -> Data? {
        var string = "\(self.list.count),"
        for (i, v) in self.list.enumerated() {
            string += v.remote()
            if i != self.list.count {
                string += ","
            }
        }
        string += "$"
        return string.data(using: .utf8)
    }
}


class GPUsInfoReader{
    static let shared = GPUsInfoReader()
    
    private var gpus: GPUs = GPUs()
    private var displays: [gpu_s] = []
    private var devices: [device] = []
    private var gpuTempSMCKeys: [String] = []
    private var cachedMaxWorkingSetSize: UInt64? = nil
    
    init(){
        setup()
    }
    
    public func setup() {
        if let list = SystemKit.shared.device.info.gpu {
            self.displays = list
        }
        self.gpuTempSMCKeys = Self.resolveAppleSiliconGPUTempKeys()
        if let mtlDevice = MTLCreateSystemDefaultDevice() {
            let maxBytes = mtlDevice.recommendedMaxWorkingSetSize
            if maxBytes > 0 {
                self.cachedMaxWorkingSetSize = maxBytes
            }
        }
        
        guard let PCIdevices = fetchIOService("IOPCIDevice") else {
            return
        }
        let devices = PCIdevices.filter{ $0.object(forKey: "IOName") as? String == "display" }
        
        devices.forEach { (dict: NSDictionary) in
            guard let deviceID = dict["device-id"] as? Data, deviceID.count >= 2,
                  let vendorID = dict["vendor-id"] as? Data, vendorID.count >= 2 else {
                return
            }
            let pci = "0x" + Data([deviceID[1], deviceID[0], vendorID[1], vendorID[0]]).map { String(format: "%02hhX", $0) }.joined().lowercased()
            
            guard let modelData = dict["model"] as? Data, let modelName = String(data: modelData, encoding: .ascii) else {
//                error("GPU model not found", log: self.log)
                print("GPU model not found")
                return
            }
            let model = modelName.replacingOccurrences(of: "\0", with: "")
            
            var vendor: String? = nil
            if let v = vendors.first(where: { $0.key == vendorID }) {
                vendor = v.value
            }
            
            self.devices.append(device(
                vendor: vendor,
                model: model,
                pci: pci,
                used: false
            ))
        }
    }
    
    private func fetchAcceleratorSnapshots() -> [[String: Any]]? {
        var iterator: io_iterator_t = 0
        let result = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOAcceleratorClassName), &iterator)
        guard result == kIOReturnSuccess else { return nil }
        defer { IOObjectRelease(iterator) }
        
        var snapshots: [[String: Any]] = []
        let keys: [CFString] = [
            "IOClass" as CFString,
            "PerformanceStatistics" as CFString,
            "IOPCIMatch" as CFString,
            "IOPCIPrimaryMatch" as CFString,
            "AGCInfo" as CFString
        ]
        
        while case let obj = IOIteratorNext(iterator), obj != 0 {
            defer { IOObjectRelease(obj) }
            var dict: [String: Any] = Dictionary(minimumCapacity: keys.count)
            for key in keys {
                if let prop = IORegistryEntryCreateCFProperty(obj, key, kCFAllocatorDefault, 0) {
                    dict[key as String] = prop.takeRetainedValue()
                }
            }
            if !dict.isEmpty {
                snapshots.append(dict)
            }
        }
        return snapshots.isEmpty ? nil : snapshots
    }
    
    public func read() -> [GPU_Info]? {
        guard let accelerators = fetchAcceleratorSnapshots() else {
            return nil
        }
        
        var devices = self.devices
        var list = self.gpus.list
        
        for (index, accelerator) in accelerators.enumerated() {
            guard let IOClass = accelerator["IOClass"] as? String else {
                error("IOClass not found")
                return nil
            }
            
            guard let stats = accelerator["PerformanceStatistics"] as? [String: Any] else {
                error("PerformanceStatistics not found")
                return nil
            }
            
            var id: String = ""
            var vendor: String? = nil
            var model: String = ""
            var cores: Int? = nil
            let accMatch = (accelerator["IOPCIMatch"] as? String ?? accelerator["IOPCIPrimaryMatch"] as? String ?? "").lowercased()
            
            for (i, device) in devices.enumerated() {
                if accMatch.range(of: device.pci) != nil && !device.used {
                    model = device.model
                    vendor = device.vendor
                    id = "\(model) #\(index)"
                    devices[i].used = true
                    break
                }
            }
            
            let ioClass = IOClass.lowercased()
            var predictModel = ""
            var type: GPU_types = .unknown
            
            let utilization: Int? = stats["Device Utilization %"] as? Int ?? stats["GPU Activity(%)"] as? Int ?? nil
            let renderUtilization: Int? = stats["Renderer Utilization %"] as? Int ?? nil
            let tilerUtilization: Int? = stats["Tiler Utilization %"] as? Int ?? nil
            let inUseMem: UInt64? = (stats["In use system memory"] as? NSNumber)?.uint64Value
            let allocMem: UInt64? = (stats["Alloc system memory"] as? NSNumber)?.uint64Value
            var temperature: Double? = (stats["Temperature(C)"] as? NSNumber)?.doubleValue
            let fanSpeed: Int? = stats["Fan Speed(%)"] as? Int ?? nil
            let coreClock: Int? = stats["Core Clock(MHz)"] as? Int ?? nil
            let memoryClock: Int? = stats["Memory Clock(MHz)"] as? Int ?? nil
            
            if ioClass == "nvaccelerator" || ioClass.contains("nvidia") { // nvidia
                predictModel = "Nvidia Graphics"
                type = .discrete
            } else if ioClass.contains("amd") { // amd
                predictModel = "AMD Graphics"
                type = .discrete
                
                if temperature == nil || temperature == 0 {
                    if let tmp = SMC.shared.getValue("TGDD"), tmp > 0 && tmp < 120 {
                        temperature = tmp
                    }
                }
            } else if ioClass.contains("intel") { // intel
                predictModel = "Intel Graphics"
                type = .integrated
                
                if temperature == nil || temperature == 0 {
                    if let tmp = SMC.shared.getValue("TCGC"), tmp > 0 && tmp < 120 {
                        temperature = tmp
                    }
                }
            } else if ioClass.contains("agx") { // apple
                predictModel = stats["model"] as? String ?? "Apple Graphics"
                if let display = self.displays.first(where: { $0.vendor == "sppci_vendor_Apple" }) {
                    if let name = display.name {
                        predictModel = name
                    }
                    if let num = display.cores {
                        cores = num
                    }
                }
                type = .integrated
                if temperature == nil || temperature == 0 {
                    if let avgTemp = self.readAppleSiliconGPUTemperature() {
                        temperature = avgTemp
                    } else if let tmp = SMC.shared.getValue("TGDD"), tmp > 0 && tmp < 120 {
                        temperature = tmp
                    } else if let tmp = SMC.shared.getValue("TC0D"), tmp > 0 && tmp < 120 {
                        temperature = tmp
                    }
                }
            } else {
                predictModel = "Unknown"
                type = .unknown
            }
            
            let idx: Int
            if let existingIdx = list.firstIndex(where: { $0.id == id }) {
                idx = existingIdx
            } else {
                if model.isEmpty {
                    model = predictModel
                }
                if let v = vendor {
                    model = model.removedRegexMatches(pattern: v, replaceWith: "").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                list.append(GPU_Info(
                    id: id,
                    type: type.rawValue,
                    IOClass: IOClass,
                    vendor: vendor,
                    model: model,
                    cores: cores
                ))
                idx = list.count - 1
            }
            
            if let agcInfo = accelerator["AGCInfo"] as? [String: Int], let state = agcInfo["poweredOffByAGC"] {
                list[idx].state = state == 0
            }
            
            if let value = utilization {
                list[idx].utilization = Double(min(value, 100)) / 100
            }
            if let value = renderUtilization {
                list[idx].renderUtilization = Double(min(value, 100)) / 100
            }
            if let value = tilerUtilization {
                list[idx].tilerUtilization = Double(min(value, 100)) / 100
            }
            if let value = temperature {
                list[idx].temperature = value
            }
            if let value = inUseMem {
                list[idx].inUseMemory = value
            }
            if let value = allocMem {
                list[idx].allocMemory = value
            }
            if let maxWS = self.cachedMaxWorkingSetSize {
                list[idx].maxWorkingSetSize = maxWS
            }
            if let value = fanSpeed {
                list[idx].fanSpeed = value
            }
            if let value = coreClock {
                list[idx].coreClock = value
            }
            if let value = memoryClock {
                list[idx].memoryClock = value
            }
        }
        
        list.sort { !$0.state && $1.state }
        self.gpus.list = list
        
        return list
    }
    
    private static func resolveAppleSiliconGPUTempKeys() -> [String] {
        switch SystemKit.shared.device.platform {
        case .m1, .m1Pro, .m1Max, .m1Ultra:
            return ["Tg05", "Tg0D", "Tg0L", "Tg0T"]
        case .m2, .m2Pro, .m2Max, .m2Ultra:
            return ["Tg0f", "Tg0j"]
        case .m3, .m3Pro, .m3Max, .m3Ultra:
            // M3 Pro/Max use Tf14..Tf2A; base M3 may expose Tg0f/Tg0j/Tg0G/Tg0H/Tg05/Tg0D
            return ["Tf14", "Tf18", "Tf19", "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A", "Tg0f", "Tg0j", "Tg0G", "Tg0H", "Tg05", "Tg0D"]
        case .m4:
            return ["Tg0G", "Tg0H", "Tg0K", "Tg0L", "Tg0d", "Tg0e", "Tg0j", "Tg0k"]
        case .m4Pro, .m4Max, .m4Ultra:
            return ["Tg1U", "Tg1k", "Tg0K", "Tg0L", "Tg0d", "Tg0e", "Tg0j", "Tg0k"]
        default:
            return []
        }
    }
    
    private func readAppleSiliconGPUTemperature() -> Double? {
        guard !self.gpuTempSMCKeys.isEmpty else { return nil }
        var sum: Double = 0
        var count: Double = 0
        for key in self.gpuTempSMCKeys {
            if let val = SMC.shared.getValue(key), val > 10 && val < 115 {
                sum += val
                count += 1
            }
        }
        return count > 0 ? (sum / count) : nil
    }
}

// MARK: - Unified GPU Telemetry & Display Swap FPS Reader (IOReport)

public struct GPU_Telemetry {
    public var frequencyMHz: Double? = nil
    public var maxFrequencyMHz: Double? = nil
    public var powerWatts: Double? = nil
    public var swapFPS: Double? = nil
    public var scanoutHz: Double? = nil
}

public final class GPUTelemetryReader: @unchecked Sendable {
    public static let shared = GPUTelemetryReader()
    
    private var gpuFreqsMHz: [Int32] = []
    private var channels: CFMutableDictionary? = nil
    private var subscription: IOReportSubscriptionRef? = nil
    private var prev: (samples: CFDictionary, time: TimeInterval)? = nil
    
    private let lock = NSLock()
    private var lastTelemetry: GPU_Telemetry = GPU_Telemetry()
    
    private struct IOSample {
        let group: String
        let subGroup: String
        let channel: String
        let unit: String
        let delta: CFDictionary
    }
    
    private init() {
        setup()
    }
    
    private func setup() {
        self.gpuFreqsMHz = Self.readGPUFrequenciesFromPMGR()
        self.channels = self.buildChannels()
        if let ch = self.channels {
            var subbed: Unmanaged<CFMutableDictionary>?
            self.subscription = IOReportCreateSubscription(nil, ch, &subbed, 0, nil)
            if let retained = subbed?.takeRetainedValue() {
                self.channels = retained
            }
        }
    }
    
    /// Synchronously reads GPU frequency (MHz), GPU package power (W), display Swap FPS, and scanout Hz.
    /// Call from a background queue. Performs a brief 150ms sample on first read or after a long idle gap.
    public func readTelemetry() -> GPU_Telemetry {
        lock.lock()
        defer { lock.unlock() }
        
        var result = GPU_Telemetry()
        if let maxFreq = self.gpuFreqsMHz.max(), maxFreq > 0 {
            result.maxFrequencyMHz = Double(maxFreq)
        }
        
        if let sub = self.subscription, let ch = self.channels, let firstSample = self.getSample(sub: sub, channels: ch) {
            let baseline: (samples: CFDictionary, time: TimeInterval)
            let current: (samples: CFDictionary, time: TimeInterval)
            
            if let existing = self.prev,
               firstSample.time - existing.time >= 0.12,
               firstSample.time - existing.time <= 4.0 {
                baseline = existing
                current = firstSample
            } else {
                baseline = firstSample
                Thread.sleep(forTimeInterval: 0.15)
                current = self.getSample(sub: sub, channels: ch) ?? firstSample
            }
            
            self.prev = current
            let elapsed = current.time - baseline.time
            
            if elapsed > 0.02,
               let diffCF = IOReportCreateSamplesDelta(baseline.samples, current.samples, nil) {
                let diff = diffCF.takeRetainedValue()
                let samples = self.collectIOSamples(data: diff)
                
                var gpuEnergyJoules: Double = 0
                var foundGPUEnergy = false
                var internalSwaps: Int64 = 0
                var externalSwaps: Int64 = 0
                var foundDCPSwap = false
                var internalScanout: Int64 = 0
                var externalScanout: Int64 = 0
                var gpuFreqMHz: Double? = nil
                
                for sample in samples {
                    if sample.group == "Energy Model" && sample.channel.hasSuffix("GPU Energy") {
                        let raw = Double(IOReportSimpleGetIntegerValue(sample.delta, 0))
                        let j = self.energyToJoules(raw, unit: sample.unit)
                        if j >= 0 {
                            gpuEnergyJoules += j
                            foundGPUEnergy = true
                        }
                    } else if sample.group == "GPU Stats" && sample.subGroup == "GPU Performance States" && sample.channel == "GPUPH" {
                        if !self.gpuFreqsMHz.isEmpty {
                            gpuFreqMHz = self.calculateGPUFrequency(dict: sample.delta, freqs: self.gpuFreqsMHz)
                        }
                    } else if sample.group == "DCP" && sample.subGroup == "swap" && sample.channel.hasPrefix("subframes(") {
                        let v = IOReportSimpleGetIntegerValue(sample.delta, 0)
                        if v >= 0 {
                            internalSwaps += v
                            foundDCPSwap = true
                        }
                    } else if sample.group == "DCPEXT" && sample.subGroup == "swap" && sample.channel.hasPrefix("subframes(") {
                        let v = IOReportSimpleGetIntegerValue(sample.delta, 0)
                        if v >= 0 {
                            externalSwaps += v
                            foundDCPSwap = true
                        }
                    } else if sample.group == "DCP" && sample.subGroup == "display stats" && sample.channel == "frame_count" {
                        let v = IOReportSimpleGetIntegerValue(sample.delta, 0)
                        if v > 0 { internalScanout = v }
                    } else if sample.group == "DCPEXT" && sample.subGroup == "display stats" && sample.channel == "frame_count" {
                        let v = IOReportSimpleGetIntegerValue(sample.delta, 0)
                        if v > 0 { externalScanout = v }
                    }
                }
                
                if foundGPUEnergy {
                    let watts = gpuEnergyJoules / elapsed
                    if watts.isFinite && watts >= 0 && watts < 300 {
                        result.powerWatts = watts
                    }
                }
                
                if let freq = gpuFreqMHz {
                    result.frequencyMHz = freq
                }
                
                if foundDCPSwap {
                    let intFPS = Double(internalSwaps) / elapsed
                    let extFPS = Double(externalSwaps) / elapsed
                    let activeFPS = max(intFPS, extFPS)
                    if activeFPS.isFinite && activeFPS >= 0 && activeFPS < 1000 {
                        result.swapFPS = activeFPS
                    }
                }
                
                let maxScanout = max(internalScanout, externalScanout)
                if maxScanout > 0 {
                    let hz = Double(maxScanout) / elapsed
                    if hz.isFinite && hz > 0 && hz < 1000 {
                        result.scanoutHz = hz
                    }
                }
            }
        }
        
        // SMC fallback for GPU power on Intel/AMD Macs
        if result.powerWatts == nil {
            for key in ["PG0C", "PG0R", "PG1R", "PCPG", "PCGC", "PCGM"] {
                if let v = SMC.shared.getValue(key), v.isFinite, v >= 0, v < 300 {
                    result.powerWatts = v
                    break
                }
            }
        }
        
        if result.powerWatts == nil { result.powerWatts = self.lastTelemetry.powerWatts }
        if result.frequencyMHz == nil { result.frequencyMHz = self.lastTelemetry.frequencyMHz }
        if result.swapFPS == nil { result.swapFPS = self.lastTelemetry.swapFPS }
        if result.scanoutHz == nil { result.scanoutHz = self.lastTelemetry.scanoutHz }
        
        self.lastTelemetry = result
        return result
    }
    
    private static func readGPUFrequenciesFromPMGR() -> [Int32] {
        var iterator = io_iterator_t()
        let status = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleARMIODevice"), &iterator)
        guard status == kIOReturnSuccess else { return [] }
        defer { IOObjectRelease(iterator) }
        
        let cpuName = SystemKit.shared.device.info.cpu?.name?.lowercased() ?? ""
        let isM4 = cpuName.contains("m4")
        
        while case let child = IOIteratorNext(iterator), child != 0 {
            defer { IOObjectRelease(child) }
            guard let name = getIOName(child), name == "pmgr", let props = getIOProperties(child) else { continue }
            if let data = (props.value(forKey: "voltage-states9") ?? props.value(forKey: "voltage-states9-sram")) as? Data {
                // Leading 0 entry corresponds to OFF state; P1..Pn map 1:1 to positive entries.
                return convertCFDataToArr(data as CFData, isM4).filter { $0 > 0 }
            }
        }
        return []
    }
    
    private func buildChannels() -> CFMutableDictionary? {
        let specs: [(String, String?)] = [
            ("Energy Model", nil),
            ("GPU Stats", "GPU Performance States"),
            ("DCP", "swap"),
            ("DCP", "display stats"),
            ("DCPEXT", "swap"),
            ("DCPEXT", "display stats")
        ]
        
        var list: [CFDictionary] = []
        for (g, sg) in specs {
            if let cf = IOReportCopyChannelsInGroup(g as CFString?, sg as CFString?, 0, 0, 0)?.takeRetainedValue() {
                list.append(cf)
            }
        }
        guard let merged = list.first else { return nil }
        for i in 1..<list.count {
            IOReportMergeChannels(merged, list[i], nil)
        }
        let size = CFDictionaryGetCount(merged)
        guard let mutable = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, size, merged),
              let dict = mutable as? [String: Any], dict["IOReportChannels"] != nil else {
            return nil
        }
        return mutable
    }
    
    private func getSample(sub: IOReportSubscriptionRef, channels: CFMutableDictionary) -> (samples: CFDictionary, time: TimeInterval)? {
        guard let cf = IOReportCreateSamples(sub, channels, nil)?.takeRetainedValue() else { return nil }
        return (cf, ProcessInfo.processInfo.systemUptime)
    }
    
    private func collectIOSamples(data: CFDictionary) -> [IOSample] {
        guard let dict = data as? [String: Any], let rawItems = dict["IOReportChannels"] else { return [] }
        let items = rawItems as! CFArray
        let count = CFArrayGetCount(items)
        var samples: [IOSample] = []
        samples.reserveCapacity(count)
        for idx in 0..<count {
            let ptr = CFArrayGetValueAtIndex(items, idx)
            let item = unsafeBitCast(ptr, to: CFDictionary.self)
            let group = (IOReportChannelGetGroup(item)?.takeUnretainedValue() as String?) ?? ""
            let subGroup = (IOReportChannelGetSubGroup(item)?.takeUnretainedValue() as String?) ?? ""
            let channel = (IOReportChannelGetChannelName(item)?.takeUnretainedValue() as String?) ?? ""
            let unit = (IOReportChannelGetUnitLabel(item)?.takeUnretainedValue() as String?) ?? ""
            samples.append(IOSample(group: group, subGroup: subGroup, channel: channel, unit: unit, delta: item))
        }
        return samples
    }
    
    private func calculateGPUFrequency(dict: CFDictionary, freqs: [Int32]) -> Double {
        let count = IOReportStateGetCount(dict)
        guard count > 0, !freqs.isEmpty else { return 0 }
        var items: [(name: String, residency: Int64)] = []
        items.reserveCapacity(Int(count))
        for i in 0..<count {
            let name = (IOReportStateGetNameForIndex(dict, i)?.takeUnretainedValue() as String?) ?? ""
            let val = IOReportStateGetResidency(dict, i)
            items.append((name, val))
        }
        guard let offset = items.firstIndex(where: { $0.name != "OFF" && $0.name != "IDLE" && $0.name != "DOWN" }) else {
            return 0
        }
        let activeTotal = items.dropFirst(offset).reduce(0.0) { $0 + Double(max(0, $1.residency)) }
        guard activeTotal > 0 else { return 0 }
        
        var avgMHz: Double = 0
        for i in 0..<freqs.count {
            let key = i + offset
            guard items.indices.contains(key) else { break }
            let weight = Double(max(0, items[key].residency)) / activeTotal
            avgMHz += weight * Double(freqs[i])
        }
        return avgMHz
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
}

// MARK: - Per-Process GPU Usage Reader (IOAccelerator IOUserClient AppUsage)

public final class GPUProcessReader: @unchecked Sendable {
    public static let shared = GPUProcessReader()
    
    private let lock = NSLock()
    private var prevGPUTimeNS: [Int: UInt64] = [:]
    private var prevTimestamp: TimeInterval = 0
    
    private init() {}
    
    public func read(limit: Int = 10) -> [TopProcess] {
        lock.lock()
        defer { lock.unlock() }
        
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOAcceleratorClassName), &iterator) == kIOReturnSuccess else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        
        var totalTimeByPID: [Int: UInt64] = [:]
        var latestSubmitByPID: [Int: UInt64] = [:]
        var rawNameByPID: [Int: String] = [:]
        
        while case let accel = IOIteratorNext(iterator), accel != 0 {
            defer { IOObjectRelease(accel) }
            var childIt: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(accel, kIOServicePlane, &childIt) == kIOReturnSuccess else { continue }
            defer { IOObjectRelease(childIt) }
            
            while case let child = IOIteratorNext(childIt), child != 0 {
                defer { IOObjectRelease(child) }
                guard let creatorCF = IORegistryEntryCreateCFProperty(child, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
                      let creator = creatorCF as? String,
                      let (pid, fallbackName) = Self.parseCreator(creator),
                      pid > 0 else {
                    continue
                }
                
                if rawNameByPID[pid] == nil {
                    rawNameByPID[pid] = fallbackName
                }
                
                if let usageCF = IORegistryEntryCreateCFProperty(child, "AppUsage" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
                   let usageList = usageCF as? [[String: Any]] {
                    for entry in usageList {
                        if let acc = (entry["accumulatedGPUTime"] as? NSNumber)?.uint64Value {
                            totalTimeByPID[pid, default: 0] &+= acc
                        }
                        if let lastSub = (entry["lastSubmittedTime"] as? NSNumber)?.uint64Value {
                            if lastSub > (latestSubmitByPID[pid] ?? 0) {
                                latestSubmitByPID[pid] = lastSub
                            }
                        }
                    }
                } else if totalTimeByPID[pid] == nil {
                    totalTimeByPID[pid] = 0
                }
            }
        }
        
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - self.prevTimestamp
        let hasValidPrev = self.prevTimestamp > 0 && elapsed > 0.1 && elapsed < 10.0
        
        var entries: [(pid: Int, name: String, usage: Double, lastSubmit: UInt64, totalNS: UInt64)] = []
        entries.reserveCapacity(totalTimeByPID.count)
        
        for (pid, totalNS) in totalTimeByPID {
            var usagePct: Double = 0
            if hasValidPrev, let prevNS = self.prevGPUTimeNS[pid], totalNS >= prevNS {
                let deltaNS = totalNS - prevNS
                usagePct = min(100.0, (Double(deltaNS) / (elapsed * 1_000_000_000.0)) * 100.0)
            }
            
            let name: String
            if let app = NSRunningApplication(processIdentifier: pid_t(pid)),
               let localized = app.localizedName, !localized.isEmpty {
                name = localized
            } else {
                name = rawNameByPID[pid] ?? "PID \(pid)"
            }
            
            let lastSubmit = latestSubmitByPID[pid] ?? 0
            // Filter out completely dormant clients with zero accumulated time
            if totalNS > 0 || usagePct > 0 {
                entries.append((pid: pid, name: name, usage: usagePct, lastSubmit: lastSubmit, totalNS: totalNS))
            }
        }
        
        self.prevGPUTimeNS = totalTimeByPID
        self.prevTimestamp = now
        
        entries.sort { a, b in
            if abs(a.usage - b.usage) > 0.05 {
                return a.usage > b.usage
            }
            if a.lastSubmit != b.lastSubmit {
                return a.lastSubmit > b.lastSubmit
            }
            return a.totalNS > b.totalNS
        }
        
        return entries.prefix(limit).map { TopProcess(pid: $0.pid, name: $0.name, usage: $0.usage) }
    }
    
    /// Parses strings like `"pid 626, WindowServer"` -> `(626, "WindowServer")`.
    private static func parseCreator(_ creator: String) -> (Int, String)? {
        guard creator.hasPrefix("pid ") else { return nil }
        let rest = creator.dropFirst(4)
        guard let commaIdx = rest.firstIndex(of: ",") else { return nil }
        let pidStr = rest[..<commaIdx].trimmingCharacters(in: .whitespaces)
        guard let pid = Int(pidStr) else { return nil }
        let name = rest[rest.index(after: commaIdx)...].trimmingCharacters(in: .whitespaces)
        return (pid, name.isEmpty ? "PID \(pid)" : name)
    }
}
