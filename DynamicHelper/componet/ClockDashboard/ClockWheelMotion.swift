// Pure geometry and motion helpers for the compact countdown wheel.
// Positions are fractional rows; the stored countdown remains integer-valued.
import Foundation

enum ClockWheelMotion {
    static let rowSpacing = 20.0
    static let anglePerRow = Double.pi / 7
    static let radius = rowSpacing / sin(anglePerRow)
    static let viewportHeight = 2 * radius + 2
    static let visibleRadius = Int(ceil((Double.pi / 2) / anglePerRow)) + 1

    struct Projection {
        let offset: Double
        let verticalScale: Double
        let horizontalScale: Double
        let opacity: Double
    }

    static func projection(distance: Double) -> Projection? {
        let angle = distance * anglePerRow
        guard abs(angle) < .pi / 2 else { return nil }
        let facing = max(0, cos(angle))
        // The numbers follow the surface of a cylinder, not a flat scrolling
        // stack. The central row stays full-size while both ends recede.
        return Projection(offset: radius * sin(angle),
                          verticalScale: facing,
                          horizontalScale: 0.86 + 0.14 * facing,
                          opacity: pow(facing, 1.25) * (0.4 + 0.6 * exp(-distance * distance)))
    }

    static func clamped(_ position: Double, within range: ClosedRange<Int>) -> Double {
        guard position.isFinite else { return Double(range.lowerBound) }
        return min(Double(range.upperBound), max(Double(range.lowerBound), position))
    }

    static func selected(_ position: Double, within range: ClosedRange<Int>) -> Int {
        Int(clamped(position, within: range).rounded())
    }

    static func scrolled(from position: Double, delta: Double, within range: ClosedRange<Int>) -> Double {
        guard delta.isFinite else { return clamped(position, within: range) }
        return clamped(position - delta / rowSpacing, within: range)
    }

    static func tappedRow(at verticalOffset: Double, position: Double, within range: ClosedRange<Int>) -> Int {
        let normalized = min(1.0, max(-1.0, verticalOffset / radius))
        return selected(position + asin(normalized) / anglePerRow, within: range)
    }

    static func releaseTarget(position: Double, velocity: Double, within range: ClosedRange<Int>) -> Int {
        let boundedVelocity = velocity.isFinite ? min(40, max(-40, velocity)) : 0
        return selected(position + boundedVelocity * 0.18, within: range)
    }

    static func easedPosition(from: Double, to: Double, progress: Double) -> Double {
        let t = min(1, max(0, progress))
        return from + (to - from) * (1 - pow(1 - t, 3))
    }
}
