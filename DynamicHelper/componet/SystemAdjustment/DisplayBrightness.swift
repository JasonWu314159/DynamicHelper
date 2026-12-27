// Native internal-display backlight control; missing private APIs fail open.
import AppKit
import CoreGraphics
import Darwin

final class DisplayBrightness {
    static let shared = DisplayBrightness()

    private typealias Getter = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Setter = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private let handle: UnsafeMutableRawPointer?
    private let getter: Getter?
    private let setter: Setter?

    private init() {
        let library = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY | RTLD_LOCAL)
        handle = library
        getter = library.flatMap { dlsym($0, "DisplayServicesGetBrightness") }
            .map { unsafeBitCast($0, to: Getter.self) }
        setter = library.flatMap { dlsym($0, "DisplayServicesSetBrightness") }
            .map { unsafeBitCast($0, to: Setter.self) }
    }

    deinit { if let handle { dlclose(handle) } }

    func adjust(increase: Bool, fine: Bool) -> Double? {
        guard let getter, let setter else { return nil }
        let displays = NSScreen.screens.compactMap {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        }
        guard let display = displays.first(where: { CGDisplayIsBuiltin($0) != 0 }) else { return nil }
        var current: Float = 0
        guard getter(display, &current) == 0, current.isFinite, (0...1).contains(current) else { return nil }
        let next = SystemAdjustmentKeyEvent.steppedLevel(Double(current), increase: increase, fine: fine)
        guard setter(display, Float(next)) == 0 else { return nil }
        return next
    }
}
