// Timestamp-driven 200 Hz relative movement coalescing. No UI, networking,
// timer allocation, or heap-backed packet queue in the motion hot path.
import Foundation

struct RemoteMotionDelta: Equatable {
    var dx: Int64
    var dy: Int64
    var eventType: UInt32
}

struct RemoteMotionCoalescer {
    static let interval: TimeInterval = 0.005
    private(set) var deadline: TimeInterval = 0
    private(set) var pending: RemoteMotionDelta?

    // The first event after a quiet interval is sent immediately. If the timer
    // fired late, combine the pending movement with the new sample, not two sends.
    mutating func push(dx: Int64, dy: Int64, eventType: UInt32, at now: TimeInterval) -> RemoteMotionDelta? {
        guard dx != 0 || dy != 0 else { return nil }
        let incoming = RemoteMotionDelta(dx: dx, dy: dy, eventType: eventType)
        if var accumulated = pending {
            accumulated.dx += incoming.dx
            accumulated.dy += incoming.dy
            accumulated.eventType = eventType
            pending = accumulated
        } else {
            pending = incoming
        }
        guard now >= deadline else { return nil }
        return flush(at: now)
    }

    mutating func flush(at now: TimeInterval) -> RemoteMotionDelta? {
        guard let result = pending else { return nil }
        pending = nil
        deadline = now + Self.interval
        return result
    }

    // Before a reliable/discrete input, emit any tail and let the next gesture
    // start immediately rather than delaying its first packet.
    mutating func endBurst(at now: TimeInterval) -> RemoteMotionDelta? {
        let result = flush(at: now)
        deadline = 0
        return result
    }
}
