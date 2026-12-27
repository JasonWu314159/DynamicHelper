import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ description: String) {
    guard condition() else { print("FAIL: " + description); exit(1) }
}

let minutes = 0...59
let hours = 0...23
let center = ClockWheelMotion.projection(distance: 0)!
let above = ClockWheelMotion.projection(distance: -1)!
let below = ClockWheelMotion.projection(distance: 1)!
let far = ClockWheelMotion.projection(distance: 2)!
expect(center.offset == 0 && center.verticalScale == 1 && center.opacity == 1, "full-size center")
expect(abs(above.offset + below.offset) < 0.0001, "symmetrical projection")
expect(far.offset > below.offset && far.offset - below.offset < below.offset, "cylindrical row compression")
expect(far.opacity < below.opacity && far.verticalScale < below.verticalScale, "fade and flatten toward edge")
expect(ClockWheelMotion.projection(distance: 3.6) == nil, "back half is invisible")
expect(ClockWheelMotion.scrolled(from: 5, delta: -10, within: minutes) == 5.5, "fractional scroll")
expect(ClockWheelMotion.scrolled(from: 5, delta: 10, within: minutes) == 4.5, "reverse")
expect(ClockWheelMotion.scrolled(from: 0, delta: 200, within: minutes) == 0, "zero boundary")
expect(ClockWheelMotion.scrolled(from: 23, delta: -200, within: hours) == 23, "hour boundary")
expect(ClockWheelMotion.selected(4.49, within: minutes) == 4, "snap below half")
expect(ClockWheelMotion.selected(4.51, within: minutes) == 5, "snap above half")
expect(ClockWheelMotion.tappedRow(at: below.offset, position: 5, within: minutes) == 6, "tap lower row")
expect(ClockWheelMotion.tappedRow(at: above.offset, position: 5, within: minutes) == 4, "tap upper row")
expect(ClockWheelMotion.releaseTarget(position: 8.3, velocity: 20, within: minutes) == 12, "forward momentum")
expect(ClockWheelMotion.releaseTarget(position: 2, velocity: -40, within: minutes) == 0, "momentum clamps")
expect(ClockWheelMotion.easedPosition(from: 0, to: 10, progress: 0) == 0, "animation starts")
expect(ClockWheelMotion.easedPosition(from: 0, to: 10, progress: 1) == 10, "animation ends")
expect(ClockWheelMotion.easedPosition(from: 0, to: 10, progress: 0.5) > 5, "deceleration")
print("Clock wheel motion tests passed (18 cases)")
