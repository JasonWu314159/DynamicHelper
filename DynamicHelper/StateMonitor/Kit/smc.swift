//
//  smc.swift
//  DynamicHelper
//

import Foundation
import IOKit

internal enum SMCDataType: String {
    case UI8 = "ui8 "
    case UI16 = "ui16"
    case UI32 = "ui32"
    case SP1E = "sp1e"
    case SP3C = "sp3c"
    case SP4B = "sp4b"
    case SP5A = "sp5a"
    case SPA5 = "spa5"
    case SP69 = "sp69"
    case SP78 = "sp78"
    case SP87 = "sp87"
    case SP96 = "sp96"
    case SPB4 = "spb4"
    case SPF0 = "spf0"
    case FLT = "flt "
    case FPE2 = "fpe2"
}

internal enum SMCKeys: UInt8 {
    case kernelIndex = 2
    case readBytes = 5
    case readIndex = 8
    case readKeyInfo = 9
}

internal struct SMCKeyData_t {
    typealias SMCBytes_t = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8)
    
    struct vers_t {
        var major: CUnsignedChar = 0
        var minor: CUnsignedChar = 0
        var build: CUnsignedChar = 0
        var reserved: CUnsignedChar = 0
        var release: CUnsignedShort = 0
    }
    
    struct LimitData_t {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
    }
    
    struct keyInfo_t {
        var dataSize: IOByteCount32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
    }
    
    var key: UInt32 = 0
    var vers = vers_t()
    var pLimitData = LimitData_t()
    var keyInfo = keyInfo_t()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: SMCBytes_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                             0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
}

extension FourCharCode {
    init(fromString str: String) {
        precondition(str.count == 4)
        self = str.utf8.reduce(0) { sum, character in
            return sum << 8 | UInt32(character)
        }
    }
    
    func toString() -> String {
        return String(describing: UnicodeScalar(self >> 24 & 0xff)!) +
               String(describing: UnicodeScalar(self >> 16 & 0xff)!) +
               String(describing: UnicodeScalar(self >> 8  & 0xff)!) +
               String(describing: UnicodeScalar(self       & 0xff)!)
    }
}

extension UInt16 {
    init(bytes: (UInt8, UInt8)) {
        self = UInt16(bytes.0) << 8 | UInt16(bytes.1)
    }
}

extension UInt32 {
    init(bytes: (UInt8, UInt8, UInt8, UInt8)) {
        self = UInt32(bytes.0) << 24 | UInt32(bytes.1) << 16 | UInt32(bytes.2) << 8 | UInt32(bytes.3)
    }
}

extension Int {
    init(fromFPE2 bytes: (UInt8, UInt8)) {
        self = (Int(bytes.0) << 6) + (Int(bytes.1) >> 2)
    }
}

public class SMC {
    public static let shared = SMC()
    private var conn: io_connect_t = 0
    private let lock = NSLock()
    private var keyInfoCache: [UInt32: (dataSize: IOByteCount32, dataType: String)] = [:]
    
    public init() {
        var iterator: io_iterator_t = 0
        let matchingDictionary: CFMutableDictionary = IOServiceMatching("AppleSMC")
        var result = IOServiceGetMatchingServices(kIOMainPortDefault, matchingDictionary, &iterator)
        guard result == kIOReturnSuccess else { return }
        
        let device = IOIteratorNext(iterator)
        IOObjectRelease(iterator)
        guard device != 0 else { return }
        
        result = IOServiceOpen(device, mach_task_self_, 0, &conn)
        IOObjectRelease(device)
        if result != kIOReturnSuccess {
            conn = 0
        }
    }
    
    deinit {
        _ = self.close()
    }
    
    public func close() -> kern_return_t {
        lock.lock()
        defer { lock.unlock() }
        guard conn != 0 else { return kIOReturnSuccess }
        let res = IOServiceClose(conn)
        conn = 0
        return res
    }
    
    public func getValue(_ key: String) -> Double? {
        guard key.utf8.count == 4 else { return nil }
        let keyCode = FourCharCode(fromString: key)
        
        lock.lock()
        defer { lock.unlock() }
        
        guard conn != 0 else { return nil }
        guard let (dataSize, dataType, outputBytes) = readBytesLocked(keyCode: keyCode) else {
            return nil
        }
        
        let size = min(Int(dataSize), 32)
        guard size > 0 else { return nil }
        
        return withUnsafeBytes(of: outputBytes) { raw -> Double? in
            if key != "FS! " && key != "F0Md" && key != "F1Md" {
                var hasNonZero = false
                for i in 0..<size {
                    if raw[i] != 0 {
                        hasNonZero = true
                        break
                    }
                }
                if !hasNonZero { return nil }
            }
            
            switch dataType {
            case SMCDataType.UI8.rawValue:
                return Double(raw[0])
            case SMCDataType.UI16.rawValue:
                return Double(UInt16(bytes: (raw[0], raw[1])))
            case SMCDataType.UI32.rawValue:
                return Double(UInt32(bytes: (raw[0], raw[1], raw[2], raw[3])))
            case SMCDataType.SP1E.rawValue:
                return Double(UInt16(raw[0]) * 256 + UInt16(raw[1])) / 16384
            case SMCDataType.SP3C.rawValue:
                return Double(UInt16(raw[0]) * 256 + UInt16(raw[1])) / 4096
            case SMCDataType.SP4B.rawValue:
                return Double(UInt16(raw[0]) * 256 + UInt16(raw[1])) / 2048
            case SMCDataType.SP5A.rawValue:
                return Double(UInt16(raw[0]) * 256 + UInt16(raw[1])) / 1024
            case SMCDataType.SP69.rawValue:
                return Double(UInt16(raw[0]) * 256 + UInt16(raw[1])) / 512
            case SMCDataType.SP78.rawValue:
                return Double(Int(raw[0]) * 256 + Int(raw[1])) / 256
            case SMCDataType.SP87.rawValue:
                return Double(Int(raw[0]) * 256 + Int(raw[1])) / 128
            case SMCDataType.SP96.rawValue:
                return Double(Int(raw[0]) * 256 + Int(raw[1])) / 64
            case SMCDataType.SPA5.rawValue:
                return Double(UInt16(raw[0]) * 256 + UInt16(raw[1])) / 32
            case SMCDataType.SPB4.rawValue:
                return Double(Int(raw[0]) * 256 + Int(raw[1])) / 16
            case SMCDataType.SPF0.rawValue:
                return Double(Int(raw[0]) * 256 + Int(raw[1]))
            case SMCDataType.FLT.rawValue:
                guard size >= MemoryLayout<Float>.size else { return nil }
                return Double(raw.loadUnaligned(fromByteOffset: 0, as: Float.self))
            case SMCDataType.FPE2.rawValue:
                return Double(Int(fromFPE2: (raw[0], raw[1])))
            default:
                return nil
            }
        }
    }
    
    public func getAllKeys() -> [String] {
        var list: [String] = []
        guard let keysNum = self.getValue("#KEY"), keysNum > 0 else { return list }
        
        let count = Int(keysNum)
        list.reserveCapacity(count)
        
        lock.lock()
        defer { lock.unlock() }
        guard conn != 0 else { return list }
        
        for i in 0..<count {
            var input = SMCKeyData_t()
            var output = SMCKeyData_t()
            input.data8 = SMCKeys.readIndex.rawValue
            input.data32 = UInt32(i)
            
            if call(SMCKeys.kernelIndex.rawValue, input: &input, output: &output) == kIOReturnSuccess {
                list.append(output.key.toString())
            }
        }
        return list
    }
    
    // MARK: - Internal
    
    private func readBytesLocked(keyCode: UInt32) -> (dataSize: IOByteCount32, dataType: String, bytes: SMCKeyData_t.SMCBytes_t)? {
        var input = SMCKeyData_t()
        var output = SMCKeyData_t()
        input.key = keyCode
        
        let info: (dataSize: IOByteCount32, dataType: String)
        if let cached = keyInfoCache[keyCode] {
            info = cached
        } else {
            input.data8 = SMCKeys.readKeyInfo.rawValue
            guard call(SMCKeys.kernelIndex.rawValue, input: &input, output: &output) == kIOReturnSuccess else {
                return nil
            }
            info = (output.keyInfo.dataSize, output.keyInfo.dataType.toString())
            keyInfoCache[keyCode] = info
        }
        
        input.keyInfo.dataSize = info.dataSize
        input.data8 = SMCKeys.readBytes.rawValue
        guard call(SMCKeys.kernelIndex.rawValue, input: &input, output: &output) == kIOReturnSuccess else {
            return nil
        }
        return (info.dataSize, info.dataType, output.bytes)
    }
    
    private func call(_ index: UInt8, input: inout SMCKeyData_t, output: inout SMCKeyData_t) -> kern_return_t {
        let inputSize = MemoryLayout<SMCKeyData_t>.stride
        var outputSize = MemoryLayout<SMCKeyData_t>.stride
        return IOConnectCallStructMethod(conn, UInt32(index), &input, inputSize, &output, &outputSize)
    }
}
