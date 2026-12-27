// Optional AX event trigger only. Notification contents are still read exclusively
// by IslandNotificationReader; the observer reads no text or notification history.
import AppKit
import ApplicationServices

final class NativeNotificationWakeObserver {
    private var observer: AXObserver?
    private var application: AXUIElement?
    private var pid: pid_t?
    private var registered: [String] = []
    private var onWake: (() -> Void)?
    private let events = [kAXWindowCreatedNotification, kAXCreatedNotification]

    // Main-runloop lifecycle; permission or Notification Center process may change.
    @discardableResult
    func ensureRunning(onWake: @escaping () -> Void) -> Bool {
        guard AXIsProcessTrusted(),
              let process = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first
        else { stop(); return false }
        if observer != nil, pid == process.processIdentifier {
            self.onWake = onWake
            return true
        }
        stop()
        let processID = process.processIdentifier
        let application = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(application, 0.2)
        var newObserver: AXObserver?
        guard AXObserverCreate(processID, { _, _, _, context in
            guard let context else { return }
            let owner = Unmanaged<NativeNotificationWakeObserver>.fromOpaque(context).takeUnretainedValue()
            // The source is installed in the main run loop. Coalescing is handled
            // by the monitor; do not perform any AX query or DB read in this callback.
            owner.onWake?()
        }, &newObserver) == .success, let newObserver else { return false }

        let context = Unmanaged.passUnretained(self).toOpaque()
        let registered = events.filter {
            AXObserverAddNotification(newObserver, application, $0 as CFString, context) == .success
        }
        guard !registered.isEmpty else { return false }
        self.application = application
        observer = newObserver
        self.pid = processID
        self.registered = registered
        self.onWake = onWake
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .commonModes)
        #if DEBUG
        print("[DH-NATIVE-BANNER] AX 事件喚醒已啟用")
        #endif
        return true
    }

    func stop() {
        onWake = nil
        if let observer, let application {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            for name in registered { AXObserverRemoveNotification(observer, application, name as CFString) }
        }
        registered.removeAll()
        observer = nil
        application = nil
        pid = nil
    }

    deinit { stop() }
}
