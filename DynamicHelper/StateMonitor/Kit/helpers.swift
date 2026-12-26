//
//  helpers.swift
//  DynamicHelper
//

import Cocoa
import IOKit

public enum Constants {
    public static let defaultProcessIcon = NSWorkspace.shared.icon(forFile: "/bin/bash")
}

public protocol Process_p {
    var pid: Int { get }
    var name: String { get }
    var icon: NSImage { get }
}

public struct TopProcess: Codable, Process_p {
    public var pid: Int
    public var name: String
    public var usage: Double
    public var icon: NSImage {
        if let app = NSRunningApplication(processIdentifier: pid_t(self.pid)), let icon = app.icon {
            return icon
        }
        return Constants.defaultProcessIcon
    }
    
    public init(pid: Int, name: String, usage: Double) {
        self.pid = pid
        self.name = name
        self.usage = usage
    }
}

public func debug(_ message: String, file: String = #fileID, line: UInt = #line) {
    #if DEBUG
    fputs("[DBG \(file):\(line)] \(message)\n", stderr)
    #endif
}

public func error(_ message: String, file: String = #fileID, line: UInt = #line) {
    #if DEBUG
    fputs("[ERR \(file):\(line)] \(message)\n", stderr)
    #endif
}

public func getIOProperties(_ entry: io_registry_entry_t) -> NSDictionary? {
    var properties: Unmanaged<CFMutableDictionary>? = nil
    if IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) != kIOReturnSuccess {
        return nil
    }
    return properties?.takeRetainedValue()
}

internal func getIOName(_ entry: io_registry_entry_t) -> String? {
    let pointer = UnsafeMutablePointer<io_name_t>.allocate(capacity: 1)
    defer { pointer.deallocate() }
    
    let result = IORegistryEntryGetName(entry, pointer)
    if result != kIOReturnSuccess {
        return nil
    }
    return String(cString: UnsafeRawPointer(pointer).assumingMemoryBound(to: CChar.self))
}

internal func convertCFDataToArr(_ data: CFData, _ isM4OrNewer: Bool = false) -> [Int32] {
    let length = CFDataGetLength(data)
    guard length >= 4 else { return [] }
    var bytes = [UInt8](repeating: 0, count: length)
    CFDataGetBytes(data, CFRange(location: 0, length: length), &bytes)
    
    var rawValues: [UInt32] = []
    rawValues.reserveCapacity(bytes.count / 8)
    for offset in stride(from: 0, to: bytes.count, by: 8) {
        guard offset + 4 <= bytes.count else { break }
        let v = UInt32(bytes[offset])
            | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16
            | UInt32(bytes[offset + 3]) << 24
        rawValues.append(v)
    }
    
    let maxRaw = rawValues.max() ?? 0
    // M1-M3 store Hz (~600_000_000...4_056_000_000); M4+ store kHz (~600_000...5_000_000).
    let multiplier: UInt32 = (isM4OrNewer || (maxRaw > 0 && maxRaw < 100_000_000)) ? 1000 : 1_000_000
    return rawValues.map { Int32($0 / multiplier) }
}

public extension UnitTemperature {
    static let system: UnitTemperature = {
        let measureFormatter = MeasurementFormatter()
        let measurement = Measurement(value: 0, unit: UnitTemperature.celsius)
        return measureFormatter.string(from: measurement).hasSuffix("C") ? .celsius : .fahrenheit
    }()
    
    static var current: UnitTemperature {
        return UnitTemperature.system
    }
}

private let temperatureFormatterLock = NSLock()
private var temperatureFormatters: [Int: MeasurementFormatter] = [:]

public func temperature(_ value: Double, defaultUnit: UnitTemperature = UnitTemperature.celsius, fractionDigits: Int = 0) -> String {
    var measurement = Measurement(value: value, unit: defaultUnit)
    measurement.convert(to: UnitTemperature.current)
    
    temperatureFormatterLock.lock()
    defer { temperatureFormatterLock.unlock() }
    
    let formatter: MeasurementFormatter
    if let cached = temperatureFormatters[fractionDigits] {
        formatter = cached
    } else {
        let newFormatter = MeasurementFormatter()
        newFormatter.locale = Locale(identifier: "en_US")
        newFormatter.numberFormatter.maximumFractionDigits = fractionDigits
        if fractionDigits != 0 {
            newFormatter.numberFormatter.minimumFractionDigits = fractionDigits
        }
        newFormatter.unitOptions = .providedUnit
        temperatureFormatters[fractionDigits] = newFormatter
        formatter = newFormatter
    }
    return formatter.string(from: measurement)
}

public func process(path: String, arguments: [String]) -> String? {
    let task = Process()
    task.launchPath = path
    task.arguments = arguments
    
    let outputPipe = Pipe()
    defer {
        try? outputPipe.fileHandleForReading.close()
    }
    task.standardOutput = outputPipe
    task.standardError = FileHandle.nullDevice
    
    do {
        try task.run()
    } catch let err {
        debug("process(\(path)): \(err.localizedDescription)")
        return nil
    }
    
    let outputData = (try? outputPipe.fileHandleForReading.readToEnd()) ?? Data()
    task.waitUntilExit()
    let output = String(data: outputData, encoding: .utf8)
    guard let output, !output.isEmpty else { return nil }
    return output
}
