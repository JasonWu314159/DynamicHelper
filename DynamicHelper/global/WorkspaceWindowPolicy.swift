// Shared behavior for independent utility windows across Spaces and Stage Manager.
// The nonactivating notch is intentionally not registered: it has its own permanent overlay space.
import AppKit
import CoreGraphics
import Darwin

enum WorkspaceSpaceKind: Equatable {
    case desktop, fullScreen, unknown

    // WindowServer describes each display's current Space; an ordinary maximized
    // window is still on a desktop Space, even if it covers the entire screen.
    static func resolve(displays: [[String: Any]], displayUUID: String?,
                        isPrimaryDisplay: Bool, sharedSpaces: Bool, singleDisplay: Bool) -> Self {
        let matching = displays.first { entry in
            guard let identifier = entry["Display Identifier"] as? String, let displayUUID else { return false }
            return identifier.caseInsensitiveCompare(displayUUID) == .orderedSame
        }
        let main = (sharedSpaces || isPrimaryDisplay || singleDisplay) ? displays.first {
            ($0["Display Identifier"] as? String)?.caseInsensitiveCompare("Main") == .orderedSame
        } : nil
        let entry = matching ?? main ?? ((sharedSpaces || singleDisplay) && displays.count == 1 ? displays.first : nil)
        guard let current = entry?["Current Space"] as? [String: Any],
              let type = current["type"] as? Int else { return .unknown }
        switch type {
        case 0: return .desktop
        case 4: return .fullScreen
        default: return .unknown
        }
    }

    func level(fullScreenLevel: NSWindow.Level) -> NSWindow.Level {
        // Unknown OS/private API state fails open to ordinary desktop layering.
        self == .fullScreen ? fullScreenLevel : .normal
    }
}

private enum WindowServerSpaces {
    private typealias ConnectionFunction = @convention(c) () -> UInt32
    private typealias CopySpacesFunction = @convention(c) (UInt32) -> Unmanaged<CFArray>?

    private struct API {
        let connection: ConnectionFunction
        let copySpaces: CopySpacesFunction
    }

    // Optional read-only API, isolated here. If Apple removes it, the public
    // collection behavior still works and all utility windows use normal levels.
    private static let api: API? = {
        for path in ["/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
                     "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"] {
            guard let handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL) else { continue }
            guard let connection = dlsym(handle, "CGSMainConnectionID") ?? dlsym(handle, "_CGSDefaultConnection"),
                  let copySpaces = dlsym(handle, "CGSCopyManagedDisplaySpaces") else {
                dlclose(handle)
                continue
            }
            // Keep the successful framework handle open for the life of the app.
            return API(connection: unsafeBitCast(connection, to: ConnectionFunction.self),
                       copySpaces: unsafeBitCast(copySpaces, to: CopySpacesFunction.self))
        }
        return nil
    }()

    static func snapshot() -> [[String: Any]] {
        guard let api else { return [] }
        return api.copySpaces(api.connection())?.takeRetainedValue() as? [[String: Any]] ?? []
    }

    static func kind(for screen: NSScreen?, displays: [[String: Any]]) -> WorkspaceSpaceKind {
        guard let screen,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return .unknown
        }
        let displayID = CGDirectDisplayID(number.uint32Value)
        let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue()
        let identifier = uuid.map { CFUUIDCreateString(nil, $0) as String }
        return WorkspaceSpaceKind.resolve(displays: displays, displayUUID: identifier,
                                          isPrimaryDisplay: displayID == CGMainDisplayID(),
                                          sharedSpaces: !NSScreen.screensHaveSeparateSpaces,
                                          singleDisplay: NSScreen.screens.count == 1)
    }
}

/// Main-thread window registration. Uses weak references so controllers retain
/// their existing lifecycle; Space changes never activate or order a window front.
final class WorkspaceWindowPolicy {
    static let shared = WorkspaceWindowPolicy()
    private final class Entry {
        weak var window: NSWindow?
        let fullScreenLevel: NSWindow.Level
        init(window: NSWindow, fullScreenLevel: NSWindow.Level) {
            self.window = window
            self.fullScreenLevel = fullScreenLevel
        }
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var transitionChecks: [DispatchWorkItem] = []

    private init() {
        let workspace = NSWorkspace.shared.notificationCenter
        let center = NotificationCenter.default
        observe(workspace, NSWorkspace.activeSpaceDidChangeNotification) { [weak self] _ in
            self?.refreshAfterTransition()
        }
        observe(center, NSApplication.didChangeScreenParametersNotification) { [weak self] _ in
            self?.refreshAfterTransition()
        }
        observe(center, NSWindow.didChangeScreenNotification) { [weak self] note in
            if let window = note.object as? NSWindow { self?.refresh(window) }
        }
        observe(center, NSWindow.didBecomeKeyNotification) { [weak self] note in
            if let window = note.object as? NSWindow { self?.refresh(window) }
        }
        observe(center, NSWindow.willCloseNotification) { [weak self] note in
            if let window = note.object as? NSWindow { self?.unregister(window) }
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         handler: @escaping (Notification) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main, using: handler)
        observers.append((center, token))
    }

    deinit {
        transitionChecks.forEach { $0.cancel() }
        for (center, token) in observers { center.removeObserver(token) }
    }

    /// Set before first ordering the window. Do not mix .managed and .stationary,
    /// or Stage Manager's .primary/.auxiliary with .canJoinAllApplications.
    func register(_ window: NSWindow, fullScreenLevel: NSWindow.Level = NSWindow.Level(rawValue: 200)) {
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary,
                                     .canJoinAllApplications, .stationary, .participatesInCycle]
        window.hidesOnDeactivate = false
        entries[ObjectIdentifier(window)] = Entry(window: window, fullScreenLevel: fullScreenLevel)
        refresh(window)
    }

    func unregister(_ window: NSWindow) {
        entries.removeValue(forKey: ObjectIdentifier(window))
    }

    func refresh(_ window: NSWindow) {
        guard let entry = entries[ObjectIdentifier(window)] else { return }
        apply(entry, displays: WindowServerSpaces.snapshot())
    }

    private func refreshAll() {
        entries = entries.filter { $0.value.window != nil }
        guard !entries.isEmpty else { return }
        let displays = WindowServerSpaces.snapshot()
        for entry in Array(entries.values) { apply(entry, displays: displays) }
    }

    private func apply(_ entry: Entry, displays: [[String: Any]]) {
        guard let window = entry.window else { return }
        let screen = window.screen ?? NSScreen.main
        let target = WindowServerSpaces.kind(for: screen, displays: displays).level(fullScreenLevel: entry.fullScreenLevel)
        if window.level != target { window.level = target }
    }

    private func refreshAfterTransition() {
        refreshAll()
        // Space change notifications may arrive before the animation settles.
        transitionChecks.forEach { $0.cancel() }
        transitionChecks = [0.35, 0.8].map { delay in
            let work = DispatchWorkItem { [weak self] in self?.refreshAll() }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
    }

    /// Keep native modal behavior and button handling unchanged; only configure its Space level.
    func runModal(_ alert: NSAlert) -> NSApplication.ModalResponse {
        let window = alert.window
        register(window, fullScreenLevel: NSWindow.Level(rawValue: 205))
        defer { unregister(window) }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal()
    }
}
