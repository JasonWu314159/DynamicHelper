//
//  DiskStateMonitor.swift
//  DynamicHelper
//
//  Real-time SSD / Disk monitor: mounted APFS/external volumes, IOKit block storage
//  throughput & IOPS, Apple NVMe SMART health/TBW/temperature, and top Disk I/O processes.
//

import Foundation
import AppKit
import IOKit
import Darwin

public struct DiskVolumeInfo: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let url: URL
    public let totalBytes: Int64
    public let usedBytes: Int64
    public let purgeableBytes: Int64
    public let freeBytes: Int64
    public let availableBytes: Int64
    public let fileSystem: String
    public let isInternal: Bool
    public let isRemovable: Bool
    public let isEjectable: Bool
    public let isBootVolume: Bool
    
    public var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(max(Double(usedBytes) / Double(totalBytes), 0), 1)
    }
    
    public var purgeableFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(max(Double(purgeableBytes) / Double(totalBytes), 0), max(0, 1 - usedFraction))
    }
}

public struct DiskIOSnapshot: Equatable {
    public var readBytesPerSec: Double = 0
    public var writeBytesPerSec: Double = 0
    public var readIOPS: Double = 0
    public var writeIOPS: Double = 0
    public var totalBootReadBytes: UInt64 = 0
    public var totalBootWriteBytes: UInt64 = 0
}

public struct DiskSMARTInfo: Equatable {
    public var isAvailable: Bool = false
    public var model: String = ""
    public var firmware: String = ""
    public var temperatureC: Double? = nil
    public var healthPercent: Int? = nil
    public var percentageUsed: Int? = nil
    public var availableSpare: Int? = nil
    public var criticalWarning: Int = 0
    public var lifetimeReadBytes: Double? = nil
    public var lifetimeWrittenBytes: Double? = nil
    public var powerOnHours: UInt64? = nil
    public var powerCycles: UInt64? = nil
    public var unsafeShutdowns: UInt64? = nil
    public var mediaErrors: UInt64? = nil
}

public struct DiskProcessIO: Identifiable, Equatable {
    public var id: Int { pid }
    public let pid: Int
    public let name: String
    public let readBytesPerSec: Double
    public let writeBytesPerSec: Double
    public let cumulativeBytes: UInt64
    
    public var totalRateBytesPerSec: Double {
        readBytesPerSec + writeBytesPerSec
    }
    
    public var isActiveIO: Bool {
        totalRateBytesPerSec >= 1024
    }
}

public final class DiskStateMonitor: @unchecked Sendable {
    public static let shared = DiskStateMonitor()
    
    private struct IOCounters {
        let bytesRead: UInt64
        let bytesWrite: UInt64
        let opsRead: UInt64
        let opsWrite: UInt64
        let timestamp: TimeInterval
    }
    
    private struct ProcIOCounter {
        let bytesRead: UInt64
        let bytesWrite: UInt64
    }
    
    private let lock = NSLock()
    private var prevIOCounters: IOCounters?
    private var prevProcCounters: [pid_t: ProcIOCounter] = [:]
    private var prevProcTimestamp: TimeInterval?
    
    private init() {}
    
    // MARK: - Volumes & Capacity
    
    public func readVolumes() -> [DiskVolumeInfo] {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeIsInternalKey,
            .volumeIsRemovableKey,
            .volumeIsEjectableKey,
            .volumeIsLocalKey,
            .volumeLocalizedFormatDescriptionKey
        ]
        
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else {
            return []
        }
        
        var seenPaths = Set<String>()
        var results: [DiskVolumeInfo] = []
        
        for url in urls {
            let path = url.path
            guard !path.isEmpty, !seenPaths.contains(path) else { continue }
            if path != "/" && path.hasPrefix("/System/Volumes/") { continue }
            seenPaths.insert(path)
            
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.volumeIsLocal == false { continue }
            
            let total = Int64(values.volumeTotalCapacity ?? 0)
            guard total > 0 else { continue }
            
            let strictFree = Int64(values.volumeAvailableCapacity ?? 0)
            let importantAvail = values.volumeAvailableCapacityForImportantUsage ?? strictFree
            let available = max(0, min(total, importantAvail))
            let free = max(0, min(available, strictFree))
            let purgeable = max(0, available - free)
            let used = max(0, total - available)
            
            let isBoot = (path == "/")
            let name = values.volumeName ?? (isBoot ? "Macintosh HD" : url.lastPathComponent)
            let rawFS = values.volumeLocalizedFormatDescription ?? ""
            let fs = Self.shortFileSystemName(rawFS)
            
            results.append(DiskVolumeInfo(
                id: path,
                name: name,
                url: url,
                totalBytes: total,
                usedBytes: used,
                purgeableBytes: purgeable,
                freeBytes: free,
                availableBytes: available,
                fileSystem: fs,
                isInternal: values.volumeIsInternal ?? isBoot,
                isRemovable: values.volumeIsRemovable ?? false,
                isEjectable: values.volumeIsEjectable ?? false,
                isBootVolume: isBoot
            ))
        }
        
        results.sort { lhs, rhs in
            if lhs.isBootVolume != rhs.isBootVolume { return lhs.isBootVolume }
            if lhs.isInternal != rhs.isInternal { return lhs.isInternal }
            return lhs.totalBytes > rhs.totalBytes
        }
        
        return results
    }
    
    private static func shortFileSystemName(_ raw: String) -> String {
        let upper = raw.uppercased()
        if upper.contains("APFS") { return "APFS" }
        if upper.contains("EXFAT") { return "exFAT" }
        if upper.contains("NTFS") { return "NTFS" }
        if upper.contains("FAT32") || upper.contains("MS-DOS") { return "FAT32" }
        if upper.contains("HFS") || upper.contains("MAC OS") { return "HFS+" }
        return raw.isEmpty ? "SSD" : String(raw.prefix(8))
    }
    
    // MARK: - Real-Time Throughput & IOPS (IOBlockStorageDriver)
    
    public func readIO() -> DiskIOSnapshot {
        var totalRead: UInt64 = 0
        var totalWrite: UInt64 = 0
        var totalReadOps: UInt64 = 0
        var totalWriteOps: UInt64 = 0
        
        var iter: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("IOBlockStorageDriver"),
            &iter
        )
        if kr == KERN_SUCCESS {
            defer { IOObjectRelease(iter) }
            var service = IOIteratorNext(iter)
            while service != 0 {
                if let statsRef = IORegistryEntryCreateCFProperty(
                    service,
                    "Statistics" as CFString,
                    kCFAllocatorDefault,
                    0
                )?.takeRetainedValue(),
                   let stats = statsRef as? [String: Any] {
                    if let r = (stats["Bytes (Read)"] as? NSNumber)?.uint64Value {
                        totalRead &+= r
                    }
                    if let w = (stats["Bytes (Write)"] as? NSNumber)?.uint64Value {
                        totalWrite &+= w
                    }
                    if let ro = (stats["Operations (Read)"] as? NSNumber)?.uint64Value {
                        totalReadOps &+= ro
                    }
                    if let wo = (stats["Operations (Write)"] as? NSNumber)?.uint64Value {
                        totalWriteOps &+= wo
                    }
                }
                IOObjectRelease(service)
                service = IOIteratorNext(iter)
            }
        }
        
        let now = ProcessInfo.processInfo.systemUptime
        let current = IOCounters(
            bytesRead: totalRead,
            bytesWrite: totalWrite,
            opsRead: totalReadOps,
            opsWrite: totalWriteOps,
            timestamp: now
        )
        
        lock.lock()
        let previous = prevIOCounters
        prevIOCounters = current
        lock.unlock()
        
        var snapshot = DiskIOSnapshot(
            readBytesPerSec: 0,
            writeBytesPerSec: 0,
            readIOPS: 0,
            writeIOPS: 0,
            totalBootReadBytes: totalRead,
            totalBootWriteBytes: totalWrite
        )
        
        if let previous {
            let dt = now - previous.timestamp
            if dt >= 0.05 && dt <= 10.0 {
                let dRead = current.bytesRead >= previous.bytesRead ? current.bytesRead - previous.bytesRead : 0
                let dWrite = current.bytesWrite >= previous.bytesWrite ? current.bytesWrite - previous.bytesWrite : 0
                let dROps = current.opsRead >= previous.opsRead ? current.opsRead - previous.opsRead : 0
                let dWOps = current.opsWrite >= previous.opsWrite ? current.opsWrite - previous.opsWrite : 0
                
                snapshot.readBytesPerSec = Double(dRead) / dt
                snapshot.writeBytesPerSec = Double(dWrite) / dt
                snapshot.readIOPS = Double(dROps) / dt
                snapshot.writeIOPS = Double(dWOps) / dt
            }
        }
        
        return snapshot
    }
    
    // MARK: - NVMe SMART Health, TBW & Temperature
    
    public func readSMART() -> DiskSMARTInfo {
        var info = DiskSMARTInfo()
        
        if let raw = ReadAppleNVMeSMARTData() as? [String: Any] {
            info.isAvailable = true
            info.model = (raw["model"] as? String) ?? ""
            info.firmware = (raw["firmware"] as? String) ?? ""
            if let temp = (raw["temperatureC"] as? NSNumber)?.doubleValue, temp > 0 && temp < 130 {
                info.temperatureC = temp
            }
            if let used = (raw["percentageUsed"] as? NSNumber)?.intValue {
                info.percentageUsed = used
                info.healthPercent = max(0, min(100, 100 - used))
            }
            if let spare = (raw["availableSpare"] as? NSNumber)?.intValue {
                info.availableSpare = spare
            }
            if let crit = (raw["criticalWarning"] as? NSNumber)?.intValue {
                info.criticalWarning = crit
            }
            if let readB = (raw["bytesRead"] as? NSNumber)?.doubleValue, readB >= 0 {
                info.lifetimeReadBytes = readB
            }
            if let writeB = (raw["bytesWritten"] as? NSNumber)?.doubleValue, writeB >= 0 {
                info.lifetimeWrittenBytes = writeB
            }
            if let hours = (raw["powerOnHours"] as? NSNumber)?.uint64Value {
                info.powerOnHours = hours
            }
            if let cycles = (raw["powerCycles"] as? NSNumber)?.uint64Value {
                info.powerCycles = cycles
            }
            if let unsafe = (raw["unsafeShutdowns"] as? NSNumber)?.uint64Value {
                info.unsafeShutdowns = unsafe
            }
            if let errors = (raw["mediaErrors"] as? NSNumber)?.uint64Value {
                info.mediaErrors = errors
            }
        }
        
        if info.temperatureC == nil {
            info.temperatureC = readFallbackSSDTemperature()
        }
        
        return info
    }
    
    private func readFallbackSSDTemperature() -> Double? {
        if let hid = AppleSiliconSensors(0xff00, 5, kIOHIDEventTypeTemperature) as? [String: Any] {
            var sum: Double = 0
            var count: Int = 0
            for (key, value) in hid where key.uppercased().contains("NAND") {
                if let temp = (value as? NSNumber)?.doubleValue, temp > 10 && temp < 115 {
                    sum += temp
                    count += 1
                }
            }
            if count > 0 {
                return sum / Double(count)
            }
        }
        
        for key in ["TH0A", "TH0B", "TH0C", "TH0x", "TH0a", "TH0b", "TH0F", "TH0R"] {
            if let v = SMC.shared.getValue(key), v > 10 && v < 115 {
                return v
            }
        }
        return nil
    }
    
    // MARK: - Top Disk I/O Processes (Zero Subprocess via proc_pid_rusage)
    
    public func readTopProcesses(limit: Int = 8) -> [DiskProcessIO] {
        let bufBytes = proc_listallpids(nil, 0)
        guard bufBytes > 0 else { return [] }
        
        let capacity = (Int(bufBytes) / MemoryLayout<pid_t>.stride) + 32
        var pids = [pid_t](repeating: 0, count: capacity)
        let actualBytes = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.stride))
        guard actualBytes > 0 else { return [] }
        let count = Int(actualBytes) / MemoryLayout<pid_t>.stride
        
        let now = ProcessInfo.processInfo.systemUptime
        
        lock.lock()
        let prevMap = prevProcCounters
        let prevTime = prevProcTimestamp
        lock.unlock()
        
        let dt: Double? = {
            guard let prevTime else { return nil }
            let diff = now - prevTime
            return (diff >= 0.2 && diff <= 15.0) ? diff : nil
        }()
        
        var nextMap: [pid_t: ProcIOCounter] = [:]
        nextMap.reserveCapacity(count)
        
        struct Candidate {
            let pid: pid_t
            let readRate: Double
            let writeRate: Double
            let cumulative: UInt64
            var totalRate: Double { readRate + writeRate }
        }
        
        var candidates: [Candidate] = []
        candidates.reserveCapacity(64)
        
        for i in 0..<count {
            let pid = pids[i]
            guard pid > 0 else { continue }
            
            var usage = rusage_info_v4()
            let res = withUnsafeMutablePointer(to: &usage) { ptr -> Int32 in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
                }
            }
            guard res == 0 else { continue }
            
            let readBytes = usage.ri_diskio_bytesread
            let writeBytes = usage.ri_diskio_byteswritten
            let cumulative = readBytes &+ writeBytes
            nextMap[pid] = ProcIOCounter(bytesRead: readBytes, bytesWrite: writeBytes)
            
            var readRate: Double = 0
            var writeRate: Double = 0
            if let dt, let prev = prevMap[pid] {
                let dR = readBytes >= prev.bytesRead ? readBytes - prev.bytesRead : 0
                let dW = writeBytes >= prev.bytesWrite ? writeBytes - prev.bytesWrite : 0
                readRate = Double(dR) / dt
                writeRate = Double(dW) / dt
            }
            
            if readRate > 0 || writeRate > 0 || cumulative > 0 {
                candidates.append(Candidate(
                    pid: pid,
                    readRate: readRate,
                    writeRate: writeRate,
                    cumulative: cumulative
                ))
            }
        }
        
        lock.lock()
        prevProcCounters = nextMap
        prevProcTimestamp = now
        lock.unlock()
        
        candidates.sort { lhs, rhs in
            let lhsActive = lhs.totalRate >= 1024
            let rhsActive = rhs.totalRate >= 1024
            if lhsActive != rhsActive { return lhsActive }
            if lhsActive && lhs.totalRate != rhs.totalRate {
                return lhs.totalRate > rhs.totalRate
            }
            return lhs.cumulative > rhs.cumulative
        }
        
        return candidates.prefix(limit).map { c in
            DiskProcessIO(
                pid: Int(c.pid),
                name: Self.resolveProcessName(pid: c.pid),
                readBytesPerSec: c.readRate,
                writeBytesPerSec: c.writeRate,
                cumulativeBytes: c.cumulative
            )
        }
    }
    
    private static func resolveProcessName(pid: pid_t) -> String {
        if let app = NSRunningApplication(processIdentifier: pid),
           let localized = app.localizedName,
           !localized.isEmpty {
            return localized
        }
        var pathBuf = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count)) > 0 {
            let path = String(cString: pathBuf)
            let last = URL(fileURLWithPath: path).lastPathComponent
            if !last.isEmpty { return last }
        }
        var nameBuf = [CChar](repeating: 0, count: 256)
        if proc_name(pid, &nameBuf, UInt32(nameBuf.count)) > 0 {
            let name = String(cString: nameBuf)
            if !name.isEmpty { return name }
        }
        return "PID \(pid)"
    }
}
