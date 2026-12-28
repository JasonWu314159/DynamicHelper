// Pure packet encoder shared with wire-format regression tests.
import Foundation

/// Windows fast-input wire format. All multibyte fields use network byte order.
struct RemoteUDPInputPacket {
    enum Kind: UInt8 { case mouseMove = 1, scroll = 2 }

    let kind: Kind
    let dx: Int64
    let dy: Int64
    var scrollX: Double = 0
    var scrollY: Double = 0
    var continuous = false

    private static func scaledScroll(_ value: Double) -> Int16 {
        guard value.isFinite else { return 0 }
        return Int16(max(Double(Int16.min), min(Double(Int16.max), (value * 10).rounded())))
    }

    static let byteCount = 18

    // The caller owns the stack buffer. Explicit byte writes are alignment-safe
    // and keep exactly the existing Windows DHMV network-byte-order layout.
    @inline(__always)
    func encode(sequence: UInt32, into bytes: UnsafeMutableBufferPointer<UInt8>) {
        precondition(bytes.count >= Self.byteCount)
        bytes[0] = 0x44; bytes[1] = 0x48; bytes[2] = 0x4D; bytes[3] = 0x56
        bytes[4] = UInt8(truncatingIfNeeded: sequence >> 24)
        bytes[5] = UInt8(truncatingIfNeeded: sequence >> 16)
        bytes[6] = UInt8(truncatingIfNeeded: sequence >> 8)
        bytes[7] = UInt8(truncatingIfNeeded: sequence)
        bytes[8] = kind.rawValue
        bytes[9] = kind == .scroll && continuous ? 1 : 0
        Self.writeI16(Int16(clamping: dx), at: 10, into: bytes)
        Self.writeI16(Int16(clamping: dy), at: 12, into: bytes)
        Self.writeI16(kind == .scroll ? Self.scaledScroll(scrollX) : 0, at: 14, into: bytes)
        Self.writeI16(kind == .scroll ? Self.scaledScroll(scrollY) : 0, at: 16, into: bytes)
    }

    @inline(__always)
    private static func writeI16(_ value: Int16, at offset: Int, into bytes: UnsafeMutableBufferPointer<UInt8>) {
        let bits = UInt16(bitPattern: value)
        bytes[offset] = UInt8(truncatingIfNeeded: bits >> 8)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: bits)
    }
}
