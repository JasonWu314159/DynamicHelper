// xcrun swiftc DynamicHelper/componet/RemoteControl/{RemoteUDPInputPacket,RemoteMotionCoalescer}.swift Tests/RemoteInput/main.swift -o /tmp/dh-remote-tests && /tmp/dh-remote-tests
import Foundation

func encoded(_ packet: RemoteUDPInputPacket, sequence: UInt32) -> [UInt8] {
    withUnsafeTemporaryAllocation(of: UInt8.self, capacity: RemoteUDPInputPacket.byteCount) { bytes in
        packet.encode(sequence: sequence, into: bytes)
        return Array(bytes)
    }
}
precondition(encoded(.init(kind: .mouseMove, dx: 258, dy: -2), sequence: 0x12345678) ==
    [0x44, 0x48, 0x4D, 0x56, 0x12, 0x34, 0x56, 0x78, 1, 0, 1, 2, 0xFF, 0xFE, 0, 0, 0, 0])
precondition(encoded(.init(kind: .scroll, dx: -32768, dy: 32767, scrollX: -1.2, scrollY: 3.4, continuous: true), sequence: .max) ==
    [0x44, 0x48, 0x4D, 0x56, 0xFF, 0xFF, 0xFF, 0xFF, 2, 1, 0x80, 0, 0x7F, 0xFF, 0xFF, 0xF4, 0, 34])
precondition(encoded(.init(kind: .mouseMove, dx: .max, dy: .min), sequence: 0).count == 18)

var motion = RemoteMotionCoalescer()
precondition(motion.push(dx: 1, dy: -2, eventType: 5, at: 1) == .init(dx: 1, dy: -2, eventType: 5))
precondition(motion.push(dx: 3, dy: 4, eventType: 5, at: 1.001) == nil)
precondition(motion.push(dx: -2, dy: 7, eventType: 5, at: 1.003) == nil)
precondition(motion.flush(at: 1.005) == .init(dx: 1, dy: 11, eventType: 5))
precondition(motion.push(dx: 5, dy: 6, eventType: 6, at: 1.006) == nil)
// A click/keyboard/scroll barrier sends the accumulated motion first.
precondition(motion.endBurst(at: 1.007) == .init(dx: 5, dy: 6, eventType: 6))
precondition(motion.push(dx: 2, dy: 3, eventType: 5, at: 1.008) == .init(dx: 2, dy: 3, eventType: 5))
precondition(motion.push(dx: 10, dy: -10, eventType: 5, at: 1.009) == nil)
// If a timer is late, a fresh sample absorbs the pending movement.
precondition(motion.push(dx: 4, dy: 6, eventType: 5, at: 1.020) == .init(dx: 14, dy: -4, eventType: 5))
precondition(motion.pending == nil)

// A 1000 Hz one-second movement produces ~200 packets plus at most one tail,
// preserving signed sums across all samples.
var highRate = RemoteMotionCoalescer()
var totalX: Int64 = 0
var totalY: Int64 = 0
var packets = 0
func collect(_ delta: RemoteMotionDelta?) {
    guard let delta else { return }
    packets += 1; totalX += delta.dx; totalY += delta.dy
}
for i in 0..<1000 {
    let now = 10 + Double(i) / 1000
    if highRate.pending != nil && now >= highRate.deadline {
        collect(highRate.flush(at: now))
    }
    collect(highRate.push(dx: 2, dy: -3, eventType: 6, at: now))
}
collect(highRate.endBurst(at: 11))
precondition(totalX == 2000 && totalY == -3000)
precondition((160...201).contains(packets))
print("PASS: 18-byte DHMV golden bytes, immediate movement, 5ms coalescing, ordered flush, late timer, 1000Hz displacement conservation (\(packets) packets).")
