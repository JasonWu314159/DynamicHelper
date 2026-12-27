// Decodes macOS auxiliary keyboard events and calculates native-style steps.
import Foundation

enum SystemAdjustmentKind: Equatable {
    case volume, brightness
}

struct SystemAdjustmentSnapshot: Equatable {
    let kind: SystemAdjustmentKind
    let level: Double
    var muted = false

    var progress: Double { muted ? 0 : min(1, max(0, level)) }
}

enum SystemAdjustmentKey: Int {
    case volumeUp = 0, volumeDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7

    var kind: SystemAdjustmentKind {
        switch self {
        case .brightnessUp, .brightnessDown: return .brightness
        default: return .volume
        }
    }
    var increases: Bool { self == .volumeUp || self == .brightnessUp }
}

struct SystemAdjustmentKeyEvent {
    let key: SystemAdjustmentKey
    let isDown: Bool
    let isRepeat: Bool

    init?(data1: Int) {
        guard let key = SystemAdjustmentKey(rawValue: (data1 >> 16) & 0xffff) else { return nil }
        let state = (data1 >> 8) & 0xff
        guard state == 0x0a || state == 0x0b else { return nil }
        self.key = key
        isDown = state == 0x0a
        isRepeat = (data1 & 1) != 0
    }

    static func steppedLevel(_ current: Double, increase: Bool, fine: Bool) -> Double {
        let steps = fine ? 64.0 : 16.0
        let scaled = min(1, max(0, current)) * steps
        let next = increase ? floor(scaled + 0.00001) + 1 : ceil(scaled - 0.00001) - 1
        return min(1, max(0, next / steps))
    }
}
