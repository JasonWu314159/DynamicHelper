// An isolated Quartz input session. No AppKit/UI calls on the tap thread.
// The main-thread owner acquires/restores focus, cursor and input source.
import Foundation
import CoreGraphics
import Carbon

final class RemoteInputTapWorker {
    let id = UUID()
    private let socket: SocketServer
    private let client: SocketServer.ClientInfo
    private let onExit: (UUID, Bool) -> Void
    private let lock = NSLock()
    private enum Phase { case acquiring, active, exiting, stopped }
    private var phase: Phase = .acquiring
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var runLoop: CFRunLoop?
    private var motionTimer: CFRunLoopTimer?
    private var motion = RemoteMotionCoalescer()
    private var motionUsesFastInput = false
    private var initialTCPOnlyUntil: TimeInterval = 0
    private var pressedModifiers: Set<UInt16> = []
    private var pressedButtons: UInt32 = 0
    private var keyboardLayout: Data?
    private var keyboardType: UInt32 = 0
    private var legacyEdge: RemoteEdge?
    private var legacyTravel: RemoteBoundaryTravel?
    private var legacyEnabled = false

    private static let parkedTimerDate = CFAbsoluteTimeGetCurrent() + 365 * 24 * 3600
    private static let selfEventTag: Int64 = 0xD1A01A17

    init(socket: SocketServer, client: SocketServer.ClientInfo, onExit: @escaping (UUID, Bool) -> Void) {
        self.socket = socket
        self.client = client
        self.onExit = onExit
    }

    var isHealthy: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard phase == .acquiring || phase == .active, let tap, runLoop != nil else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    /// Create/validate the filter before cursor acquisition. The port's source
    /// is installed exclusively on the dedicated interactive thread's run loop.
    func install(mask: CGEventMask, permissions: RemoteControlPermissions) -> Bool {
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for location in [CGEventTapLocation.cghidEventTap, .cgSessionEventTap] {
            let before = Self.ownEventTaps().map { Set($0.map(\.eventTapID)) }
            guard let tap = CGEvent.tapCreate(tap: location, place: .headInsertEventTap,
                                             options: .defaultTap, eventsOfInterest: mask,
                                             callback: remoteInputTapCallback, userInfo: refcon) else { continue }
            guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
                CFMachPortInvalidate(tap)
                continue
            }
            CGEvent.tapEnable(tap: tap, enable: true)
            let info = Self.ownEventTaps()?.first { entry in
                entry.tapPoint == location && entry.processBeingTapped == 0 &&
                    (before.map { !$0.contains(entry.eventTapID) } ?? true)
            }
            let complete = info.map {
                $0.options == .defaultTap && $0.enabled && ($0.eventsOfInterest & mask) == mask
            } ?? (permissions.canPost && permissions.canListen)
            guard complete, CGEvent.tapIsEnabled(tap: tap) else {
                print("遠端控制：攔截不完整，拒絕 \(location) Event Tap")
                CGEvent.tapEnable(tap: tap, enable: false)
                CFRunLoopSourceInvalidate(source)
                CFMachPortInvalidate(tap)
                continue
            }

            lock.lock()
            self.tap = tap
            self.source = source
            lock.unlock()
            let ready = DispatchSemaphore(value: 0)
            let thread = Thread { [self] in run(tap: tap, source: source, ready: ready) }
            thread.name = "DynamicHelper.RemoteInput"
            thread.qualityOfService = .userInteractive
            thread.start()
            // A bounded setup handshake only; never dispatch input to main.
            guard ready.wait(timeout: .now() + 0.5) == .success, isHealthy else {
                stop()
                return false
            }
            print("遠端控制：已啟用 \(location == .cghidEventTap ? "HID" : "Session") Event Tap（獨立 RunLoop）")
            return true
        }
        return false
    }

    private static func ownEventTaps() -> [CGEventTapInformation]? {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success else { return nil }
        var entries = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count) + 16)
        guard CGGetEventTapList(UInt32(entries.count), &entries, &count) == .success else { return nil }
        return entries.prefix(Int(count)).filter { $0.tappingProcess == getpid() }
    }

    private func run(tap: CFMachPort, source: CFRunLoopSource, ready: DispatchSemaphore) {
        autoreleasepool {
            let loop = CFRunLoopGetCurrent()!
            let timer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, Self.parkedTimerDate,
                                                       365 * 24 * 3600, 0, 0) { [weak self] _ in
                autoreleasepool { self?.flushTimer() }
            }!
            lock.lock()
            guard phase != .stopped else {
                lock.unlock()
                CFRunLoopTimerInvalidate(timer)
                ready.signal()
                return
            }
            runLoop = loop
            motionTimer = timer
            CFRunLoopAddSource(loop, source, .commonModes)
            CFRunLoopAddTimer(loop, timer, .commonModes)
            CFRunLoopTimerSetTolerance(timer, 0)
            lock.unlock()
            ready.signal()
            CFRunLoopRun()
            lock.lock()
            // A run loop failure must release the local input filter as well.
            if phase == .active || phase == .acquiring { requestExitLocked(disconnected: false) }
            self.tap = nil
            self.source = nil
            motionTimer = nil
            runLoop = nil
            lock.unlock()
            CFRunLoopTimerInvalidate(timer)
            CFRunLoopRemoveTimer(loop, timer, .commonModes)
            CFRunLoopRemoveSource(loop, source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            if CFMachPortIsValid(tap) {
                CGEvent.tapEnable(tap: tap, enable: false)
                CFMachPortInvalidate(tap)
            }
        }
    }

    func activate(tcpOnlyUntil: TimeInterval, layout: Data?, keyboardType: UInt32,
                  legacyReturn: (RemoteEdge, RemoteBoundaryTravel)?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard phase == .acquiring, let tap, runLoop != nil, CGEvent.tapIsEnabled(tap: tap) else { return false }
        initialTCPOnlyUntil = tcpOnlyUntil
        keyboardLayout = layout
        self.keyboardType = keyboardType
        if let legacyReturn {
            legacyEdge = legacyReturn.0
            legacyTravel = legacyReturn.1
            legacyEnabled = true
        }
        // Preserve buttons already held before taking over. Subsequent changes
        // are tracked by this tap (only legacy boundary estimation needs them).
        if legacyReturn != nil {
            for number in 0..<32 {
                if let button = CGMouseButton(rawValue: UInt32(number)),
                   CGEventSource.buttonState(.hidSystemState, button: button) {
                    pressedButtons |= UInt32(1) << number
                }
            }
        }
        phase = .active
        return true
    }

    func updateLegacyReturnEnabled(_ enabled: Bool) {
        lock.lock()
        legacyEnabled = enabled && legacyTravel != nil
        lock.unlock()
    }

    /// Serialized with the callback and timer. Flush before the main owner
    /// enqueues release:; no input can be sent after that command is enqueued.
    func stop() {
        lock.lock()
        if phase == .active { _ = flushMovementLocked(endBurst: true) }
        phase = .stopped
        motion = RemoteMotionCoalescer()
        let timer = motionTimer
        let tap = self.tap
        let source = self.source
        let loop = runLoop
        lock.unlock()
        // Invalidation may synchronize with an in-flight Quartz callback. Do
        // not hold the state lock while invalidating the source or Mach port.
        if let timer { CFRunLoopTimerInvalidate(timer) }
        if let tap, CFMachPortIsValid(tap) { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopSourceInvalidate(source) }
        if let loop { CFRunLoopStop(loop); CFRunLoopWakeUp(loop) }
    }

    private func requestExitLocked(disconnected: Bool) {
        guard phase == .active || phase == .acquiring else { return }
        phase = .exiting
        motion = RemoteMotionCoalescer()
        if let timer = motionTimer { CFRunLoopTimerSetNextFireDate(timer, Self.parkedTimerDate) }
        let id = self.id
        let callback = onExit
        // No synchronous dependency on AppKit or the main queue. Session ID
        // prevents an old tap's deferred exit from stopping a later session.
        DispatchQueue.main.async { callback(id, disconnected) }
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        lock.lock()
        defer { lock.unlock() }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            requestExitLocked(disconnected: false)
            return Unmanaged.passUnretained(event)
        }
        if phase == .stopped { return Unmanaged.passUnretained(event) }
        if (phase == .active || phase == .acquiring), Self.isExitShortcut(type: type, event: event) {
            if phase == .active { _ = flushMovementLocked(endBurst: true) }
            requestExitLocked(disconnected: false)
            return nil
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.selfEventTag {
            return Unmanaged.passUnretained(event)
        }
        if phase == .active { HandleInputEvent(event) }
        // Acquiring/exiting also consume events until the main owner restores
        // cursor association; never silently pass input into the local app.
        return nil
    }

    private static func isExitShortcut(type: CGEventType, event: CGEvent) -> Bool {
        guard type == .keyDown else { return false }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        guard flags.contains([.maskCommand, .maskAlternate]) else { return false }
        return key == Int64(kVK_Escape) || (key == Int64(kVK_ANSI_U) && flags.contains(.maskControl))
    }

    private func scheduleMotionTimerLocked() {
        guard let timer = motionTimer else { return }
        if motion.pending != nil {
            CFRunLoopTimerSetNextFireDate(timer, CFAbsoluteTimeGetCurrent() +
                max(0, motion.deadline - ProcessInfo.processInfo.systemUptime))
        } else {
            CFRunLoopTimerSetNextFireDate(timer, Self.parkedTimerDate)
        }
    }

    private func flushTimer() {
        lock.lock()
        defer { lock.unlock() }
        guard phase == .active else { return }
        // A clock adjustment may cause a CF wall-clock timer to fire early;
        // monotonic uptime is the actual rate-limit clock.
        if ProcessInfo.processInfo.systemUptime >= motion.deadline {
            _ = flushMovementLocked(endBurst: false)
        } else {
            scheduleMotionTimerLocked()
        }
    }

    @discardableResult
    private func flushMovementLocked(endBurst: Bool) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        let delta = endBurst ? motion.endBurst(at: now) : motion.flush(at: now)
        scheduleMotionTimerLocked()
        guard let delta else { return true }
        return sendMovement(delta, useFastInput: motionUsesFastInput)
    }

    private func sendMovement(_ delta: RemoteMotionDelta, useFastInput: Bool) -> Bool {
        guard delta.dx != 0 || delta.dy != 0 else { return true }
        if !useFastInput {
            return sendJSON(["eventType": String(delta.eventType), "position": ["x": delta.dx, "y": delta.dy]])
        }
        // The wire fields are signed 16-bit. Preserve the full accumulated
        // displacement by splitting only exceptional oversized deltas.
        var dx = delta.dx
        var dy = delta.dy
        while dx != 0 || dy != 0 {
            let x = Int64(Int16(clamping: dx))
            let y = Int64(Int16(clamping: dy))
            if !socket.sendFastInput(.init(kind: .mouseMove, dx: x, dy: y), to: client) {
                return sendJSON(["eventType": String(delta.eventType), "position": ["x": dx, "y": dy]])
            }
            dx -= x
            dy -= y
        }
        return true
    }

    private func sendJSON(_ fields: [String: Any]) -> Bool {
        guard let json = try? JSONSerialization.data(withJSONObject: fields),
              let line = String(data: json, encoding: .utf8),
              socket.sendResponseAsync(line, to: client) else {
            requestExitLocked(disconnected: true)
            return false
        }
        return true
    }

    private static let modifierKeys: [UInt16: (flag: CGEventFlags, side: UInt64, pair: UInt64)] = [
        56: (.maskShift, 0x02, 0x06), 60: (.maskShift, 0x04, 0x06),
        59: (.maskControl, 0x01, 0x2001), 62: (.maskControl, 0x2000, 0x2001),
        58: (.maskAlternate, 0x20, 0x60), 61: (.maskAlternate, 0x40, 0x60),
        55: (.maskCommand, 0x08, 0x18), 54: (.maskCommand, 0x10, 0x18),
        57: (.maskAlphaShift, 0, 0)
    ]

    private func modifierPressed(for key: UInt16, flags: CGEventFlags) -> Bool {
        guard let modifier = Self.modifierKeys[key], flags.contains(modifier.flag) else { return false }
        if modifier.pair != 0 {
            if flags.rawValue & modifier.pair != 0 { return flags.rawValue & modifier.side != 0 }
            return !pressedModifiers.contains(key)
        }
        return true
    }

    private func addModifierFields(_ info: inout [String: Any], flags: CGEventFlags) {
        let active = pressedModifiers.filter { key in
            guard let modifier = Self.modifierKeys[key], key != 57 else { return false }
            return flags.contains(modifier.flag)
        }.sorted()
        let usages = active.map { KeycodeTransfer.hidFromMacKeyCode($0) }
        info["ModifiersUsage"] = usages.map { $0.usage }
        info["ModifiersPage"] = usages.map { $0.page }
        // Preserve the legacy indication for modifiers held before handoff.
        if usages.isEmpty, let key = Self.modifierKeys.keys.sorted().first(where: {
            $0 != 57 && flags.contains(Self.modifierKeys[$0]!.flag)
        }) {
            let hid = KeycodeTransfer.hidFromMacKeyCode(key)
            info["ModifiersUsage"] = [hid.usage]
            info["ModifiersPage"] = [hid.page]
        }
    }

    private func keyText(_ event: CGEvent, key: UInt16, flags: CGEventFlags) -> String {
        // AppKit's charactersIgnoringModifiers preserves Shift. Translate
        // using the copied ABC keyboard layout (not a TIS call on this thread).
        if let keyboardLayout {
            var deadKey: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 8)
            let modifiers = flags.contains(.maskShift) ? UInt32(shiftKey >> 8) : 0
            let status = keyboardLayout.withUnsafeBytes { bytes -> OSStatus in
                guard let layout = bytes.baseAddress else { return -1 }
                return UCKeyTranslate(layout.assumingMemoryBound(to: UCKeyboardLayout.self), key,
                    UInt16(kUCKeyActionDown), modifiers, keyboardType,
                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKey,
                    chars.count, &length, &chars)
            }
            if status == noErr, length > 0 { return String(utf16CodeUnits: chars, count: length) }
        }
        var chars = [UniChar](repeating: 0, count: 8)
        var length = 0
        event.keyboardGetUnicodeString(maxStringLength: chars.count, actualStringLength: &length, unicodeString: &chars)
        return length > 0 ? String(utf16CodeUnits: chars, count: min(length, chars.count)) : "?"
    }

    // All event and timer code runs under the worker's state lock. Read Quartz
    // fields directly; never access NSEvent, NSApp, or SwiftUI on this thread.
    private func HandleInputEvent(_ event: CGEvent) {
        let type = event.type
        let now = ProcessInfo.processInfo.systemUptime
        let fast = now >= initialTCPOnlyUntil && client.fastInputAvailable
        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let dx = Int64(Int32(clamping: event.getIntegerValueField(.mouseEventDeltaX)))
            let dy = Int64(Int32(clamping: event.getIntegerValueField(.mouseEventDeltaY)))
            if legacyEnabled, let edge = legacyEdge, var travel = legacyTravel {
                let mayReturn = type == .mouseMoved && pressedButtons == 0 &&
                    event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty
                let shouldReturn = travel.update(inwardDelta: edge.inwardDelta(dx: Double(dx), dy: Double(dy)),
                                                 at: now, canReturn: mayReturn)
                legacyTravel = travel
                if shouldReturn {
                    _ = flushMovementLocked(endBurst: true)
                    requestExitLocked(disconnected: false)
                    return
                }
            }
            if motionUsesFastInput != fast {
                // The initial 350ms TCP gate still applies. Flush reliably
                // before switching transports; do not reclassify its tail as UDP.
                guard flushMovementLocked(endBurst: true) else { return }
                motionUsesFastInput = fast
            }
            let wasPending = motion.pending != nil
            // Match the existing single-event UDP field bounds. Only the
            // accumulated sum may need splitting; TCP retains its wider values.
            let delta = motion.push(dx: fast ? Int64(Int16(clamping: dx)) : dx,
                                    dy: fast ? Int64(Int16(clamping: dy)) : dy,
                                    eventType: type.rawValue, at: now)
            if let delta, !sendMovement(delta, useFastInput: fast) { return }
            // One timer re-arm for the first buffered sample, not 1000
            // CFRunLoopTimerSetNextFireDate calls/second under motion.
            if wasPending != (motion.pending != nil) { scheduleMotionTimerLocked() }
            return
        default:
            break
        }
        // The relative movement tail must be submitted before any keyboard,
        // click or scroll; TCP fallback writes share the same serial send queue.
        guard flushMovementLocked(endBurst: true) else { return }
        var info: [String: Any] = ["eventType": String(type.rawValue)]
        switch type {
        case .keyDown, .keyUp, .flagsChanged:
            let key = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            let flags = event.flags
            let hid = KeycodeTransfer.hidFromMacKeyCode(key)
            info["keyCode"] = key
            info["hidpage"] = hid.page
            info["hidusage"] = hid.usage
            if type == .flagsChanged {
                info["key"] = "modifier"
                if Self.modifierKeys[key] != nil {
                    let pressed = modifierPressed(for: key, flags: flags)
                    info["modifierPressed"] = pressed
                    if pressed { pressedModifiers.insert(key) } else { pressedModifiers.remove(key) }
                }
            } else {
                info["key"] = keyText(event, key: key, flags: flags)
            }
            addModifierFields(&info, flags: flags)
        case .scrollWheel:
            let dx = event.getIntegerValueField(.mouseEventDeltaX)
            let dy = event.getIntegerValueField(.mouseEventDeltaY)
            let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            let x = event.getDoubleValueField(continuous ? .scrollWheelEventPointDeltaAxis2 : .scrollWheelEventDeltaAxis2)
            let y = event.getDoubleValueField(continuous ? .scrollWheelEventPointDeltaAxis1 : .scrollWheelEventDeltaAxis1)
            if fast && socket.sendFastInput(.init(kind: .scroll, dx: dx, dy: dy,
                                                scrollX: x, scrollY: y, continuous: continuous), to: client) { return }
            info["scrollDeltaX"] = x; info["scrollDeltaY"] = y; info["scrollContinuous"] = continuous
            info["position"] = ["x": dx, "y": dy]
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            let button: Int64 = type == .leftMouseDown || type == .leftMouseUp ? 0 :
                (type == .rightMouseDown || type == .rightMouseUp ? 1 : event.getIntegerValueField(.mouseEventButtonNumber))
            if (0..<32).contains(button) {
                let bit = UInt32(1) << Int(button)
                if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown {
                    pressedButtons |= bit
                } else { pressedButtons &= ~bit }
            }
            if type == .otherMouseDown || type == .otherMouseUp { info["buttonNumber"] = button }
            info["position"] = ["x": event.getIntegerValueField(.mouseEventDeltaX),
                                "y": event.getIntegerValueField(.mouseEventDeltaY)]
        default: return
        }
        _ = sendJSON(info)
    }
}

private func remoteInputTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                    refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    // The dedicated Thread retains the worker until the port and source have
    // both been invalidated. A late callback cannot refer to a newer session.
    return autoreleasepool {
        Unmanaged<RemoteInputTapWorker>.fromOpaque(refcon).takeUnretainedValue().handle(type: type, event: event)
    }
}
