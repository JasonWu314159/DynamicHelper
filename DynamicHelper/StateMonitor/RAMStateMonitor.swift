//
//  readers.swift
//  Memory
//
//  Created by Serhiy Mytrovtsiy on 12/04/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa

public enum RAMPressure: String, Codable {
    case normal
    case warning
    case critical
}

public struct RAM_Usage: Codable {
    var total: Double
    var used: Double
    var free: Double
    
    var active: Double
    var inactive: Double
    var wired: Double
    var compressed: Double
    
    var app: Double
    var cache: Double
    
    var swap: Swap
    var pressure: Pressure
    
    var swapins: Int64
    var swapouts: Int64
    
    public var usage: Double {
        Double((self.total - self.free) / self.total)
    }
}

public struct Swap: Codable {
    var total: Double
    var used: Double
    var free: Double
}

public struct Pressure: Codable {
    let level: Int
    let value: RAMPressure
}

class RAMStateMonitor {
    static let shared = RAMStateMonitor()
    public var totalSize: Double = 0
    public var RAMUsage:RAM_Usage?
    
    init(){
        setup()
    }
    
    public func setup() {
        var stats = host_basic_info()
        var count = UInt32(MemoryLayout<host_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        
        let hostPort = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, hostPort) }
        
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_info(hostPort, HOST_BASIC_INFO, $0, &count)
            }
        }
        
        if kerr == KERN_SUCCESS {
            self.totalSize = Double(stats.max_mem)
            return
        }
        
        self.totalSize = 0
        error("host_info(): \(String(cString: mach_error_string(kerr), encoding: String.Encoding.ascii) ?? "unknown error")")
    }
    
    public func read() -> RAM_Usage? {
        var stats = vm_statistics64()
        var count = UInt32(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        
        let hostPort = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, hostPort) }
        
        let result: kern_return_t = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(hostPort, HOST_VM_INFO64, $0, &count)
            }
        }
        
        if result == KERN_SUCCESS {
            let active = Double(stats.active_count) * Double(vm_page_size)
            let speculative = Double(stats.speculative_count) * Double(vm_page_size)
            let inactive = Double(stats.inactive_count) * Double(vm_page_size)
            let wired = Double(stats.wire_count) * Double(vm_page_size)
            let compressed = Double(stats.compressor_page_count) * Double(vm_page_size)
            let purgeable = Double(stats.purgeable_count) * Double(vm_page_size)
            let external = Double(stats.external_page_count) * Double(vm_page_size)
            let swapins = Int64(stats.swapins)
            let swapouts = Int64(stats.swapouts)
            
            let used = active + inactive + speculative + wired + compressed - purgeable - external
            let free = self.totalSize - used
            
            var intSize: size_t = MemoryLayout<Int32>.size
            var pressureLevelRaw: Int32 = 0
            sysctlbyname("kern.memorystatus_vm_pressure_level", &pressureLevelRaw, &intSize, nil, 0)
            let pressureLevel = Int(pressureLevelRaw)
            
            var pressureValue: RAMPressure
            switch pressureLevel {
            case 2: pressureValue = .warning
            case 4: pressureValue = .critical
            default: pressureValue = .normal
            }
            
            var stringSize: size_t = MemoryLayout<xsw_usage>.size
            var swap: xsw_usage = xsw_usage()
            sysctlbyname("vm.swapusage", &swap, &stringSize, nil, 0)
            
            return RAM_Usage(
                total: self.totalSize,
                used: used,
                free: free,
                
                active: active,
                inactive: inactive,
                wired: wired,
                compressed: compressed,
                
                app: used - wired - compressed,
                cache: purgeable + external,
                
                swap: Swap(
                    total: Double(swap.xsu_total),
                    used: Double(swap.xsu_used),
                    free: Double(swap.xsu_avail)
                ),
                pressure: Pressure(level: pressureLevel, value: pressureValue),
                
                swapins: swapins,
                swapouts: swapouts
            )
        }
        
        error("host_statistics64(): \(String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error")")
        return nil
    }
}

public class RAMProcessReader {
    static let shared = RAMProcessReader()
    
    private let lock = NSLock()
    private let numberOfProcesses: Int = 8
    
    public func read() -> [TopProcess] {
        lock.lock()
        defer { lock.unlock() }
        if self.numberOfProcesses == 0 {
            return []
        }
        
        let task = Process()
        task.launchPath = "/usr/bin/top"
        task.arguments = ["-l", "1", "-o", "mem", "-n", "\(self.numberOfProcesses)", "-stats", "pid,command,mem"]
        
        let outputPipe = Pipe()
        
        defer {
            try? outputPipe.fileHandleForReading.close()
        }
        
        task.standardOutput = outputPipe
        task.standardError = FileHandle.nullDevice
        
        do {
            try task.run()
        } catch let err {
            error("top(): \(err.localizedDescription)")
            return []
        }
        
        let outputData = (try? outputPipe.fileHandleForReading.readToEnd()) ?? Data()
        task.waitUntilExit()
        let output = String(data: outputData, encoding: .utf8)
        guard let output, !output.isEmpty else { return [] }
        
        var processes: [TopProcess] = []
        processes.reserveCapacity(self.numberOfProcesses)
        output.enumerateLines { (line, _) in
            if line.matches("^\\d+\\** +.* +\\d+[A-Z]*\\+?\\-? *$") {
                processes.append(RAMProcessReader.parseProcess(line))
            }
        }
        
        return processes
    }
    
    static public func parseProcess(_ raw: String) -> TopProcess {
        let str = raw.trimmingCharacters(in: .whitespaces)
        var parts = str.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard parts.count >= 3 else {
            return TopProcess(pid: 0, name: str, usage: 0)
        }
        
        let pidToken = parts.removeFirst()
        let pid = Int(pidToken.filter("0123456789".contains)) ?? 0
        if parts.first == "*" {
            parts.removeFirst()
        }
        let memToken = parts.removeLast()
        let command = parts.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        
        // Strip trailing +/- delta markers from top mem column (e.g. "1420M+", "2G-")
        let cleanedMem = memToken.trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
        let numericVal = Double(cleanedMem.filter("0123456789.".contains)) ?? 0
        let bytes: Double
        if cleanedMem.hasSuffix("G") {
            bytes = numericVal * 1_073_741_824.0
        } else if cleanedMem.hasSuffix("M") {
            bytes = numericVal * 1_048_576.0
        } else if cleanedMem.hasSuffix("K") {
            bytes = numericVal * 1_024.0
        } else {
            bytes = numericVal
        }
        
        var name: String = command
        if let app = NSRunningApplication(processIdentifier: pid_t(pid)), let n = app.localizedName, !n.isEmpty {
            name = n
        }
        
        return TopProcess(pid: pid, name: name, usage: bytes)
    }
}

