//
//  reader.swift
//  CPU
//
//  Created by Serhiy Mytrovtsiy on 17/08/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//
import Cocoa
import WidgetKit

public struct CPU_Load: Codable {
    var totalUsage: Double = 0
    var usagePerCore: [Double] = []
    var usageECores: Double? = nil
    var usagePCores: Double? = nil
    
    var systemLoad: Double = 0
    var userLoad: Double = 0
    var idleLoad: Double = 0
    
    public func remote() -> Data? {
        var string = "1,1,\(self.totalUsage),\(self.usagePerCore.count),"
        for c in self.usagePerCore {
            string += "\(c),"
        }
        string += "$"
        return string.data(using: .utf8)
    }
}

public struct CPU_Frequency: Codable {
    var value: Double = 0
    var eCore: Double = 0
    var pCore: Double = 0
    
    public func remote() -> Data? {
        let string = "1,1,\(self.value)$"
        return string.data(using: .utf8)
    }
}

public struct CPU_Telemetry {
    var frequency: CPU_Frequency? = nil
    var cpuPowerWatts: Double? = nil
}

public struct CPU_Limit: Codable {
    var scheduler: Int = 0
    var cpus: Int = 0
    var speed: Int = 0
}



class CPULoadReader {
    static let shared:CPULoadReader = CPULoadReader()
    
    private var cpuInfo: processor_info_array_t!
    private var prevCpuInfo: processor_info_array_t?
    private var numCpuInfo: mach_msg_type_number_t = 0
    private var numPrevCpuInfo: mach_msg_type_number_t = 0
    private var numCPUs: uint = 0
    private let CPUUsageLock: NSLock = NSLock()
    private var previousInfo = host_cpu_load_info()
    private var hasHyperthreadingCores = false
    
    private var response: CPU_Load = CPU_Load()
    private var numCPUsU: natural_t = 0
    private var usagePerCore: [Double] = []
    private var eCoreIndices: [Int] = []
    private var pCoreIndices: [Int] = []
    
    init(){
        setup()
    }
    
    deinit {
        if let prevCpuInfo = self.prevCpuInfo {
            let prevCpuInfoSize: size_t = MemoryLayout<integer_t>.stride * Int(self.numPrevCpuInfo)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: prevCpuInfo), vm_size_t(prevCpuInfoSize))
            self.prevCpuInfo = nil
        }
    }
    
    public func setup() {
        self.hasHyperthreadingCores = sysctlByName("hw.physicalcpu") != sysctlByName("hw.logicalcpu")
        [CTL_HW, HW_NCPU].withUnsafeBufferPointer { mib in
            var sizeOfNumCPUs: size_t = MemoryLayout<uint>.size
            let status = sysctl(processor_info_array_t(mutating: mib.baseAddress), 2, &numCPUs, &sizeOfNumCPUs, nil, 0)
            if status != 0 {
                self.numCPUs = 1
            }
        }
        if let cores = SystemKit.shared.device.info.cpu?.cores {
            self.eCoreIndices = cores.filter { $0.type == .efficiency }.map { Int($0.id) }
            self.pCoreIndices = cores.filter { $0.type == .performance }.map { Int($0.id) }
        }
    }
    
    public func read() -> CPU_Load? {
        self.CPUUsageLock.lock()
        defer { self.CPUUsageLock.unlock() }
        
        let hostPort = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, hostPort) }
        
        let result: kern_return_t = host_processor_info(hostPort, PROCESSOR_CPU_LOAD_INFO, &self.numCPUsU, &self.cpuInfo, &self.numCpuInfo)
        if result == KERN_SUCCESS {
            self.usagePerCore.removeAll(keepingCapacity: true)
            
            for i in 0 ..< Int32(numCPUs) {
                var inUse: Int32
                var total: Int32
                if let prevCpuInfo = self.prevCpuInfo {
                    inUse = self.cpuInfo[Int(CPU_STATE_MAX * i + CPU_STATE_USER)]
                        - prevCpuInfo[Int(CPU_STATE_MAX * i + CPU_STATE_USER)]
                        + self.cpuInfo[Int(CPU_STATE_MAX * i + CPU_STATE_SYSTEM)]
                        - prevCpuInfo[Int(CPU_STATE_MAX * i + CPU_STATE_SYSTEM)]
                        + self.cpuInfo[Int(CPU_STATE_MAX * i + CPU_STATE_NICE)]
                        - prevCpuInfo[Int(CPU_STATE_MAX * i + CPU_STATE_NICE)]
                    total = inUse + (self.cpuInfo[Int(CPU_STATE_MAX * i + CPU_STATE_IDLE)]
                        - prevCpuInfo[Int(CPU_STATE_MAX * i + CPU_STATE_IDLE)])
                } else {
                    inUse = self.cpuInfo[Int(CPU_STATE_MAX * i + CPU_STATE_USER)]
                        + self.cpuInfo[Int(CPU_STATE_MAX * i + CPU_STATE_SYSTEM)]
                        + self.cpuInfo[Int(CPU_STATE_MAX * i + CPU_STATE_NICE)]
                    total = inUse + self.cpuInfo[Int(CPU_STATE_MAX * i + CPU_STATE_IDLE)]
                }
                
                if total != 0 {
                    self.usagePerCore.append(Double(inUse) / Double(total))
                }
            }
            
            self.response.usagePerCore = self.usagePerCore
            
            if let prevCpuInfo = self.prevCpuInfo {
                let prevCpuInfoSize: size_t = MemoryLayout<integer_t>.stride * Int(self.numPrevCpuInfo)
                vm_deallocate(mach_task_self_, vm_address_t(bitPattern: prevCpuInfo), vm_size_t(prevCpuInfoSize))
            }
            
            self.prevCpuInfo = self.cpuInfo
            self.numPrevCpuInfo = self.numCpuInfo
            
            self.cpuInfo = nil
            self.numCpuInfo = 0
        } else {
            error("host_processor_info(): \(String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error")")
        }
        
        guard let cpuInfo = hostCPULoadInfo(hostPort: hostPort) else {
            return nil
        }
        
        let userDiff = Double(cpuInfo.cpu_ticks.0 - self.previousInfo.cpu_ticks.0)
        let sysDiff  = Double(cpuInfo.cpu_ticks.1 - self.previousInfo.cpu_ticks.1)
        let idleDiff = Double(cpuInfo.cpu_ticks.2 - self.previousInfo.cpu_ticks.2)
        let niceDiff = Double(cpuInfo.cpu_ticks.3 - self.previousInfo.cpu_ticks.3)
        let totalTicks = sysDiff + userDiff + niceDiff + idleDiff
        
        if totalTicks > 0 {
            let system = sysDiff / totalTicks
            let user = userDiff / totalTicks
            let idle = idleDiff / totalTicks
            
            if !system.isNaN { self.response.systemLoad = system }
            if !user.isNaN { self.response.userLoad = user }
            if !idle.isNaN { self.response.idleLoad = idle }
        }
        self.previousInfo = cpuInfo
        self.response.totalUsage = self.response.systemLoad + self.response.userLoad
        
        if !self.eCoreIndices.isEmpty {
            var sum: Double = 0
            for idx in self.eCoreIndices where self.response.usagePerCore.indices.contains(idx) {
                sum += self.response.usagePerCore[idx]
            }
            self.response.usageECores = sum / Double(self.eCoreIndices.count)
        }
        if !self.pCoreIndices.isEmpty {
            var sum: Double = 0
            for idx in self.pCoreIndices where self.response.usagePerCore.indices.contains(idx) {
                sum += self.response.usagePerCore[idx]
            }
            self.response.usagePCores = sum / Double(self.pCoreIndices.count)
        }
        return self.response
    }
    
    private func hostCPULoadInfo(hostPort: mach_port_t) -> host_cpu_load_info? {
        let count = MemoryLayout<host_cpu_load_info>.stride/MemoryLayout<integer_t>.stride
        var size = mach_msg_type_number_t(count)
        var cpuLoadInfo = host_cpu_load_info()
        
        let result: kern_return_t = withUnsafeMutablePointer(to: &cpuLoadInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: count) {
                host_statistics(hostPort, HOST_CPU_LOAD_INFO, $0, &size)
            }
        }
        if result != KERN_SUCCESS {
            error("kern_result_t: \(result)")
            return nil
        }
        
        return cpuLoadInfo
    }
}


public class TemperatureReader {
    static let shared = TemperatureReader()
    
    var list: [String] = []
    var Temperature:Double? = nil
    
    init(){
        setup()
    }
    
    public func setup() {
        switch SystemKit.shared.device.platform {
        case .m1, .m1Pro, .m1Max, .m1Ultra:
            self.list = ["Tp09", "Tp0T", "Tp01", "Tp05", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0X", "Tp0b"]
        case .m2, .m2Pro, .m2Max, .m2Ultra:
        self.list = ["Tp1h", "Tp1t", "Tp1p", "Tp1l", "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0X", "Tp0b", "Tp0f", "Tp0j"]
        case .m3, .m3Pro, .m3Max, .m3Ultra:
            self.list = ["Te05", "Te0L", "Te0P", "Te0S", "Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E", "Tf44", "Tf49", "Tf4A", "Tf4B", "Tf4D", "Tf4E"]
        case .m4, .m4Pro, .m4Max, .m4Ultra:
            self.list = ["Te05", "Te09", "Te0H", "Te0S", "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0V", "Tp0Y", "Tp0b", "Tp0e"]
        default: break
        }
    }
    
    public func read() -> Double?{
        var temperature: Double? = nil
        
        if let value = SMC.shared.getValue("TC0D"), value < 110 {
            temperature = value
        } else if let value = SMC.shared.getValue("TC0E"), value < 110 {
            temperature = value
        } else if let value = SMC.shared.getValue("TC0F"), value < 110 {
            temperature = value
        } else if let value = SMC.shared.getValue("TC0P"), value < 110 {
            temperature = value
        } else if let value = SMC.shared.getValue("TC0H"), value < 110 {
            temperature = value
        } else {
            var total: Double = 0
            var counter: Double = 0
            self.list.forEach { (key: String) in
                if let value = SMC.shared.getValue(key) {
                    total += value
                    counter += 1
                }
            }
            if total != 0 && counter != 0 {
                temperature = total / counter
            }
        }
        
        self.Temperature = temperature
        return self.Temperature
    }
}

// inspired by https://github.com/shank03/StatsBar/blob/e175aa71c914ce882ce2e90163f3eb18262a8e25/StatsBar/Service/IOReport.swift
public final class FrequencyReader: @unchecked Sendable {
    static let shared = FrequencyReader()
    
    private var eCoreFreqs: [Int32] = []
    private var pCoreFreqs: [Int32] = []
    private var eCoreCount: Double = 0
    private var pCoreCount: Double = 0
    
    private var channels: CFMutableDictionary? = nil
    private var subscription: IOReportSubscriptionRef? = nil
    private var prev: (samples: CFDictionary, time: TimeInterval)? = nil
    
    private let lock = NSLock()
    private var lastFrequency: CPU_Frequency? = nil
    private var lastPowerWatts: Double? = nil
    private var ioReportZeroEnergyStreak: Int = 0
    private var ioReportLiveEnergyStreak: Int = 0
    private var isIOReportEnergyGated: Bool = false
    
    private struct IOSample {
        let group: String
        let subGroup: String
        let channel: String
        let unit: String
        let delta: CFDictionary
    }
    
    init() {
        setup()
    }
    
    public func setup() {
        self.eCoreFreqs = SystemKit.shared.device.info.cpu?.eCoreFrequencies ?? []
        self.pCoreFreqs = SystemKit.shared.device.info.cpu?.pCoreFrequencies ?? []
        self.eCoreCount = Double(SystemKit.shared.device.info.cpu?.eCores ?? 0)
        self.pCoreCount = Double(SystemKit.shared.device.info.cpu?.pCores ?? 0)
        self.channels = self.getChannels()
        if let ch = self.channels {
            var dict: Unmanaged<CFMutableDictionary>?
            self.subscription = IOReportCreateSubscription(nil, ch, &dict, 0, nil)
            dict?.release()
        }
    }
    
    /// Synchronously reads real-time CPU frequency (MHz) and CPU package power (Watts).
    /// Call from a background queue (e.g. CPUDetailQueue). On the first sample or after a long pause,
    /// performs a brief 150ms delta measurement so the UI displays valid metrics immediately.
    public func readTelemetry(cpuLoad: CPU_Load? = nil) -> CPU_Telemetry {
        lock.lock()
        defer { lock.unlock() }
        
        var freqResult: CPU_Frequency? = nil
        var powerResult: Double? = nil
        
        if self.channels != nil, self.subscription != nil, let firstSample = self.getSample() {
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
                current = self.getSample() ?? firstSample
            }
            
            self.prev = current
            let elapsed = current.time - baseline.time
            
            if elapsed > 0.02,
               let diffCF = IOReportCreateSamplesDelta(baseline.samples, current.samples, nil) {
                let diff = diffCF.takeRetainedValue()
                let samples = self.collectIOSamples(data: diff)
                
                // 1. CPU Frequency (Apple Silicon DVFS residency)
                if !self.eCoreFreqs.isEmpty || !self.pCoreFreqs.isEmpty {
                    let minECoreFreq = Double(self.eCoreFreqs.min() ?? 0)
                    let minPCoreFreq = Double(self.pCoreFreqs.min() ?? 0)
                    
                    var coreE: [Double] = []
                    var coreP: [Double] = []
                    var complexE: [Double] = []
                    var complexP: [Double] = []
                    
                    for sample in samples where sample.group == "CPU Stats" {
                        if sample.subGroup == "CPU Core Performance States" {
                            if sample.channel.hasPrefix("ECPU") {
                                coreE.append(self.calculateFrequencies(dict: sample.delta, freqs: self.eCoreFreqs))
                            } else if sample.channel.hasPrefix("PCPU") {
                                coreP.append(self.calculateFrequencies(dict: sample.delta, freqs: self.pCoreFreqs))
                            }
                        } else if sample.subGroup == "CPU Complex Performance States" {
                            if sample.channel.hasPrefix("ECPU") {
                                complexE.append(self.calculateFrequencies(dict: sample.delta, freqs: self.eCoreFreqs))
                            } else if sample.channel.hasPrefix("PCPU") {
                                complexP.append(self.calculateFrequencies(dict: sample.delta, freqs: self.pCoreFreqs))
                            }
                        }
                    }
                    
                    let chosenE = coreE.isEmpty ? complexE : coreE
                    let chosenP = coreP.isEmpty ? complexP : coreP
                    
                    let activeE = chosenE.filter { $0 > 0 }
                    let activeP = chosenP.filter { $0 > 0 }
                    
                    let eFreq: Double = activeE.isEmpty
                        ? minECoreFreq
                        : max(activeE.reduce(0, +) / Double(activeE.count), minECoreFreq)
                    let pFreq: Double = activeP.isEmpty
                        ? minPCoreFreq
                        : max(activeP.reduce(0, +) / Double(activeP.count), minPCoreFreq)
                    
                    let eCount = max(self.eCoreCount, Double(chosenE.count))
                    let pCount = max(self.pCoreCount, Double(chosenP.count))
                    
                    let overallFreq: Double
                    if eFreq > 0 && pFreq > 0 {
                        if let load = cpuLoad,
                           let eUsage = load.usageECores,
                           let pUsage = load.usagePCores,
                           eUsage.isFinite, pUsage.isFinite {
                            let eW = max(0, eUsage) * max(1, eCount)
                            let pW = max(0, pUsage) * max(1, pCount)
                            if eW + pW > 0.05 {
                                overallFreq = (eFreq * eW + pFreq * pW) / (eW + pW)
                            } else {
                                overallFreq = (eFreq * eCount + pFreq * pCount) / max(1, eCount + pCount)
                            }
                        } else {
                            overallFreq = (eFreq * eCount + pFreq * pCount) / max(1, eCount + pCount)
                        }
                    } else {
                        overallFreq = max(eFreq, pFreq)
                    }
                    
                    if overallFreq > 0 {
                        freqResult = CPU_Frequency(value: overallFreq, eCore: eFreq, pCore: pFreq)
                        self.lastFrequency = freqResult
                    }
                }
                
                // 2. CPU Power (Apple Silicon IOReport Energy Model -> Watts)
                var cpuEnergyJoules: Double = 0
                var foundCPUEnergy = false
                for sample in samples where sample.group == "Energy Model" {
                    if sample.channel.hasSuffix("CPU Energy") {
                        let raw = Double(IOReportSimpleGetIntegerValue(sample.delta, 0))
                        let joules = self.energyToJoules(raw, unit: sample.unit)
                        if joules >= 0 {
                            cpuEnergyJoules += joules
                            foundCPUEnergy = true
                        }
                    }
                }
                if foundCPUEnergy {
                    let watts = cpuEnergyJoules / elapsed
                    if watts.isFinite && watts > 0.01 && watts < 300 {
                        self.ioReportZeroEnergyStreak = 0
                        self.ioReportLiveEnergyStreak += 1
                        // 若曾偵測到系統閘控（如新版 macOS PMGR Energy Model 凍結），需連續 2 次有效更新才採用，
                        // 避免背景偶發 catch-up flush 造成單次異常高瓦數尖峰。
                        if !self.isIOReportEnergyGated || self.ioReportLiveEnergyStreak >= 2 {
                            self.isIOReportEnergyGated = false
                            powerResult = watts
                            self.lastPowerWatts = watts
                        }
                    } else if cpuEnergyJoules == 0 {
                        self.ioReportLiveEnergyStreak = 0
                        self.ioReportZeroEnergyStreak += 1
                        if self.ioReportZeroEnergyStreak >= 2 {
                            self.isIOReportEnergyGated = true
                        }
                    }
                }
            }
        }
        
        // Fallback: Apple Silicon SMC (PHPC/PZC0/PHPS) or Intel SMC when IOReport Energy Model is gated/unavailable
        if freqResult == nil {
            freqResult = self.readSysctlNominalFrequency() ?? self.lastFrequency
        }
        if powerResult == nil {
            if let smcPower = self.readSMCCPUPower() {
                powerResult = smcPower
                self.lastPowerWatts = smcPower
            } else {
                powerResult = self.lastPowerWatts
            }
        }
        
        return CPU_Telemetry(frequency: freqResult, cpuPowerWatts: powerResult)
    }
    
    public func read() async -> CPU_Frequency? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let telemetry = self.readTelemetry()
                continuation.resume(returning: telemetry.frequency)
            }
        }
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
    
    private func readSysctlNominalFrequency() -> CPU_Frequency? {
        var freqHz: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        if sysctlbyname("hw.cpufrequency", &freqHz, &size, nil, 0) == 0, freqHz > 0 {
            let mhz = Double(freqHz) / 1_000_000.0
            return CPU_Frequency(value: mhz, eCore: 0, pCore: 0)
        }
        return nil
    }
    
    private func readSMCCPUPower() -> Double? {
        // Apple Silicon 優先讀取即時晶片封裝功耗（PHPC 反應最即時，其次為 PZC0/PHPS/PMVC），
        // Intel 機型則回退至 PCPC/PCPT/PCPR/PCTR/PC0C/PC0R。
        let keys = ["PHPC", "PZC0", "PHPS", "PMVC", "PCPC", "PCPT", "PCPR", "PCTR", "PC0C", "PC0R"]
        for key in keys {
            if let v = SMC.shared.getValue(key), v.isFinite, v > 0.01, v < 300 {
                return v
            }
        }
        return nil
    }
    
    private func calculateFrequencies(dict: CFDictionary, freqs: [Int32]) -> Double {
        guard !freqs.isEmpty else { return 0 }
        let items = self.getResidencies(dict: dict)
        guard let offset = items.firstIndex(where: { $0.0 != "IDLE" && $0.0 != "DOWN" && $0.0 != "OFF" }) else { return 0 }
        let usage = items.dropFirst(offset).reduce(0.0) { $0 + Double($1.f) }
        guard usage > 0 else { return 0 }
        
        var avgFreq: Double = 0
        for i in 0..<freqs.count {
            let key = i + offset
            if !items.indices.contains(key) { continue }
            let percent = Double(items[key].f) / usage
            avgFreq += percent * Double(freqs[i])
        }
        
        return avgFreq
    }
    
    func getResidencies(dict: CFDictionary) -> [(ns: String, f: Int64)] {
        let count = IOReportStateGetCount(dict)
        var res: [(String, Int64)] = []
        res.reserveCapacity(Int(count))
        
        for i in 0..<count {
            let name = IOReportStateGetNameForIndex(dict, i)?.takeUnretainedValue() ?? ("" as CFString)
            let val = IOReportStateGetResidency(dict, i)
            res.append((name as String, val))
        }
        
        return res
    }
    
    private func getChannels() -> CFMutableDictionary? {
        let channelNames: [(String, String?)] = [
            ("CPU Stats", "CPU Complex Performance States"),
            ("CPU Stats", "CPU Core Performance States"),
            ("Energy Model", nil)
        ]
        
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
              let dict = channel as? [String: Any], dict["IOReportChannels"] != nil else {
            return nil
        }
        
        return channel
    }
    
    private func getSample() -> (samples: CFDictionary, time: TimeInterval)? {
        guard let sample = IOReportCreateSamples(self.subscription, self.channels, nil)?.takeRetainedValue() else {
            return nil
        }
        return (sample, ProcessInfo.processInfo.systemUptime)
    }
    
    private func collectIOSamples(data: CFDictionary) -> [IOSample] {
        guard let dict = data as? [String: Any], let rawItems = dict["IOReportChannels"] else {
            return []
        }
        let items = rawItems as! CFArray
        let itemSize = CFArrayGetCount(items)
        
        var samples = [IOSample]()
        samples.reserveCapacity(itemSize)
        
        for index in 0..<itemSize {
            let dict = CFArrayGetValueAtIndex(items, index)
            let item = unsafeBitCast(dict, to: CFDictionary.self)
            
            let group = IOReportChannelGetGroup(item)?.takeUnretainedValue() ?? ("" as CFString)
            let subGroup = IOReportChannelGetSubGroup(item)?.takeUnretainedValue() ?? ("" as CFString)
            let channel = IOReportChannelGetChannelName(item)?.takeUnretainedValue() ?? ("" as CFString)
            let unit = IOReportChannelGetUnitLabel(item)?.takeUnretainedValue() ?? ("" as CFString)
            
            samples.append(IOSample(group: group as String, subGroup: subGroup as String, channel: channel as String, unit: unit as String, delta: item))
        }
        
        return samples
    }
}


public class AverageReader {
    private let title: String = "CPU"
    private var list: [Double] = []
    
//    public override func setup() {
//        self.setInterval(60)
//    }
    
    public func read()->[Double] {
        let task = Process()
        task.launchPath = "/usr/bin/uptime"
        
        let outputPipe = Pipe()
        defer {
            outputPipe.fileHandleForReading.closeFile()
        }
        task.standardOutput = outputPipe
        
        do {
            try task.run()
        } catch let err {
            error("error read uptime: \(err.localizedDescription)")
            return []
        }
        
        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard let raw = String(data: outputData, encoding: .utf8), let line = raw.split(separator: "\n").first else {
            return []
        }
        
        let str = line.trimmingCharacters(in: .whitespaces)
        let strFind = str.findAndCrop(pattern: "(\\d+(.|,)\\d+ *){3}$")
        let strArr = strFind.cropped.split(separator: " ")
        guard strArr.count == 3 else {
            return []
        }
        
        var list: [Double] = []
        strArr.forEach { (n: Substring) in
            let value = Double(n.replacingOccurrences(of: ",", with: ".")) ?? 0
            list.append(value)
        }
        
        self.list = list
        print(self.list)
        return list
    }
}

public class CPUProcessReader {
    static let shared = CPUProcessReader()
    
    private let title: String = "CPU"
    
    private var numberOfProcesses: Int {
        get { 8 }
    }
    
    public func read() -> [TopProcess]{
        if self.numberOfProcesses == 0 {
            return []
        }
        
        let task = Process()
        task.launchPath = "/bin/ps"
        task.arguments = ["-Aceo pid,pcpu,comm", "-r"]
        
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        
        defer {
            outputPipe.fileHandleForReading.closeFile()
            errorPipe.fileHandleForReading.closeFile()
        }
        
        task.standardOutput = outputPipe
        task.standardError = errorPipe
        
        do {
            try task.run()
        } catch let err {
            error("error read ps: \(err.localizedDescription)")
            return []
        }
        
        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let output = String(data: outputData, encoding: .utf8)
        _ = String(data: errorData, encoding: .utf8)
        guard let output, !output.isEmpty else { return [] }
        
        var index = 0
        var processes: [TopProcess] = []
        processes.reserveCapacity(self.numberOfProcesses)
        output.enumerateLines { (line, stop) in
            if index != 0 {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let parts = trimmed.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
                if parts.count >= 3,
                   let pid = Int(parts[0]),
                   let usage = Double(parts[1].replacingOccurrences(of: ",", with: ".")) {
                    let rawCommand = String(parts[2]).trimmingCharacters(in: .whitespaces)
                    var name: String
                    if let app = NSRunningApplication(processIdentifier: pid_t(pid)), let localized = app.localizedName, !localized.isEmpty {
                        name = localized
                    } else if rawCommand.contains("/") {
                        name = URL(fileURLWithPath: rawCommand).lastPathComponent
                    } else {
                        name = rawCommand
                    }
                    processes.append(TopProcess(pid: pid, name: name, usage: usage))
                }
            }
            
            if processes.count >= self.numberOfProcesses { stop = true }
            index += 1
        }
        
        return processes
    }
}

