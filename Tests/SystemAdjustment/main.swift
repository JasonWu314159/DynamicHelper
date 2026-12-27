// Pure regression tests; no system keyboard, brightness or audio mutations.
import Foundation

func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    precondition(condition(), label)
}
let down = SystemAdjustmentKeyEvent(data1: (0 << 16) | (0x0a << 8))
check(down?.key == .volumeUp && down?.isDown == true && down?.isRepeat == false, "volume down event")
let repeatEvent = SystemAdjustmentKeyEvent(data1: (3 << 16) | (0x0a << 8) | 1)
check(repeatEvent?.key == .brightnessDown && repeatEvent?.isRepeat == true, "brightness repeat")
let up = SystemAdjustmentKeyEvent(data1: (7 << 16) | (0x0b << 8))
check(up?.key == .mute && up?.isDown == false, "mute release")
check(SystemAdjustmentKeyEvent(data1: (16 << 16) | (0x0a << 8)) == nil, "unrelated media key")
check(SystemAdjustmentKeyEvent(data1: (0 << 16) | (0x0c << 8)) == nil, "invalid state")
let step = SystemAdjustmentKeyEvent.steppedLevel
check(step(0.5, true, false) == 0.5625, "standard increase")
check(step(0.5, false, true) == 0.484375, "fine decrease")
check(step(0.51, true, false) == 0.5625, "snap to next step")
check(step(0.51, false, false) == 0.5, "snap to previous step")
check(step(1, true, false) == 1 && step(0, false, true) == 0, "bounds")
check(SystemAdjustmentSnapshot(kind: .volume, level: 0.7, muted: true).progress == 0, "mute bar")
print("SystemAdjustment tests passed")
