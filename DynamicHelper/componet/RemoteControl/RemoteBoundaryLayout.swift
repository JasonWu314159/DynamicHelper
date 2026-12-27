// Remote display arrangement and edge-switching policy. No background polling.
import SwiftUI
import AppKit
import CoreGraphics

enum RemoteEdge: String, Codable, CaseIterable, Identifiable {
    case left, right, top, bottom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .left: "左側"
        case .right: "右側"
        case .top: "上方"
        case .bottom: "下方"
        }
    }
    var icon: String {
        switch self {
        case .left: "arrow.left"
        case .right: "arrow.right"
        case .top: "arrow.up"
        case .bottom: "arrow.down"
        }
    }

    var oppositeWireName: String {
        switch self {
        case .left: "right"
        case .right: "left"
        case .top: "bottom"
        case .bottom: "top"
        }
    }

    var isVerticalEdge: Bool { self == .left || self == .right }

    // Positive means motion from Mac toward the remote computer.
    func inwardDelta(dx: Double, dy: Double) -> Double {
        switch self {
        case .left: -dx
        case .right: dx
        case .top: -dy
        case .bottom: dy
        }
    }
}

struct RemotePlacement: Codable, Equatable {
    var edge: RemoteEdge = .right
    // Remote display offset along the host's edge, measured in host dimensions.
    // For vertical edges positive means down; horizontal edges positive means right.
    var offset: Double = 0
    static let maxOffset = 0.8

    var clampedOffset: Double { max(-Self.maxOffset, min(Self.maxOffset, offset.isFinite ? offset : 0)) }

    var overlap: ClosedRange<Double> {
        let value = clampedOffset
        return max(0, value)...min(1, 1 + value)
    }

    var windowsOverlap: ClosedRange<Double> {
        let value = clampedOffset
        return max(0, -value)...min(1, 1 - value)
    }

    func windowsFraction(fromMac fraction: Double) -> Double {
        max(0, min(1, fraction - clampedOffset))
    }

    func macFraction(fromWindows fraction: Double) -> Double {
        max(0, min(1, fraction + clampedOffset))
    }

    /// Quartz display bounds are already in global, top-down coordinates.
    func returnPoint(in bounds: CGRect, windowsFraction: Double) -> CGPoint {
        let fraction = macFraction(fromWindows: windowsFraction)
        let xInset = min(24, bounds.width / 2)
        let yInset = min(24, bounds.height / 2)
        let x = bounds.minX + min(max(bounds.width - 1, 0), bounds.width * fraction)
        let y = bounds.minY + min(max(bounds.height - 1, 0), bounds.height * fraction)
        switch edge {
        case .left: return CGPoint(x: bounds.minX + xInset, y: y)
        case .right: return CGPoint(x: bounds.maxX - xInset, y: y)
        case .top: return CGPoint(x: x, y: bounds.minY + yInset)
        case .bottom: return CGPoint(x: x, y: bounds.maxY - yInset)
        }
    }

    func containsBoundaryPosition(_ fraction: Double) -> Bool { overlap.contains(fraction) }

    static func fromDrag(delta: CGSize, host: CGSize) -> Self {
        let x = delta.width / max(host.width, 1)
        let y = delta.height / max(host.height, 1)
        if abs(x) >= abs(y) {
            return Self(edge: x >= 0 ? .right : .left, offset: max(-maxOffset, min(maxOffset, y)))
        }
        return Self(edge: y >= 0 ? .bottom : .top, offset: max(-maxOffset, min(maxOffset, x)))
    }
}

struct RemoteBoundaryTarget: Codable, Hashable {
    var name: String
    var os: String
    var ip: String

    init(_ info: SocketServer.ClientInfo) {
        name = info.name
        os = info.os
        ip = info.ip
    }

    func matches(_ info: SocketServer.ClientInfo) -> Bool {
        identifies(info) && ip == info.ip
    }

    func identifies(_ info: SocketServer.ClientInfo) -> Bool {
        name == info.name && os == info.os
    }
}

// The existing protocol has no stable device UUID. Use its advertised
// name and OS, so changing IP addresses cannot bypass an explicit unpair.
enum RemotePairingPolicy {
    private static let key = "RemoteControl.blockedDevices"
    private static let lock = NSLock()

    private static func read() -> [RemoteBoundaryTarget] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([RemoteBoundaryTarget].self, from: data)) ?? []
    }

    static func blockedDevices() -> [RemoteBoundaryTarget] {
        lock.lock()
        defer { lock.unlock() }
        return read()
    }

    static func isBlocked(name: String, os: String) -> Bool {
        blockedDevices().contains { $0.name == name && $0.os == os }
    }

    static func setBlocked(_ blocked: Bool, target: RemoteBoundaryTarget) {
        lock.lock()
        defer { lock.unlock() }
        var devices = read().filter { $0.name != target.name || $0.os != target.os }
        if blocked { devices.append(target) }
        if let data = try? JSONEncoder().encode(devices) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

struct RemoteBoundaryConfiguration: Codable, Equatable {
    var enabled = false
    var hostDisplayID: CGDirectDisplayID? = nil
    var target: RemoteBoundaryTarget? = nil
    var placement = RemotePlacement()
    var estimatedReturn = true
}

/// Legacy fallback for peers which do not advertise real edge return.
struct RemoteBoundaryTravel {
    var depth: Double = 0
    var initialTime: TimeInterval
    let maximumDepth: Double
    var outwardPressure: Double = 0

    mutating func update(inwardDelta: Double, at time: TimeInterval, canReturn: Bool) -> Bool {
        let next = depth + inwardDelta
        depth = max(0, min(maximumDepth, next))
        if depth > 0 || inwardDelta >= 0 || !canReturn || time - initialTime < 0.35 {
            outwardPressure = 0
        } else {
            outwardPressure += max(0, -next)
        }
        return outwardPressure >= 32
    }
}

/// A local boundary crossing snapshot, including the original Quartz cursor.
struct RemoteBoundaryEntry {
    let fraction: Double
    let quartzPoint: CGPoint
    let displayID: CGDirectDisplayID
}

/// Converts the arranged edge into a guarded local mouse handoff. Only one
/// explicitly selected, connected computer can receive an automatic handoff.
final class RemoteBoundaryController: ObservableObject {
    static let shared = RemoteBoundaryController()
    private static let storageKey = "RemoteControl.boundaryConfiguration"
    @Published private(set) var configuration: RemoteBoundaryConfiguration
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var pressure: Double = 0
    private var lastPressureTime: TimeInterval = 0
    private var cooldownUntil: TimeInterval = 0
    private var entryPoint: CGPoint?
    private var entryEdge: RemoteEdge?
    private var activePlacement: RemotePlacement?
    private var activeDisplayID: CGDirectDisplayID?
    private var activeReturnEnabled = false
    private var pendingReturnPoint: CGPoint?
    private var travel: RemoteBoundaryTravel?
    private var isConfiguring = false

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode(RemoteBoundaryConfiguration.self, from: data) {
            var restored = saved
            if let target = restored.target, RemotePairingPolicy.isBlocked(name: target.name, os: target.os) {
                restored.target = nil
                restored.enabled = false
            }
            configuration = restored
        } else {
            configuration = RemoteBoundaryConfiguration()
        }
    }

    deinit { removeMonitors() }

    func beginConfiguration() {
        isConfiguring = true
        pressure = 0
    }

    func endConfiguration() {
        isConfiguring = false
        cooldownUntil = ProcessInfo.processInfo.systemUptime + 0.5
        pressure = 0
    }

    func apply(_ newValue: RemoteBoundaryConfiguration) {
        let previous = configuration
        configuration = newValue
        if let data = try? JSONEncoder().encode(newValue) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
        pressure = 0
        installMonitorsIfNeeded()
        let interceptor = RemoteInputInterceptor.shared
        if let socket = interceptor.ConnectSocket {
            for client in socket.getConnectedClients().values where client.supportsEdgeReturn {
                if newValue.target?.matches(client) == true {
                    _ = sendBoundaryConfiguration(to: client, socket: socket)
                } else if previous.target?.matches(client) == true {
                    _ = socket.sendResponseAsync("boundary:{\"enabled\":false}", to: client)
                }
            }
        }
        if interceptor.isControling, interceptor.clientInfo.supportsEdgeReturn {
            // Configuration can change while a control session is active.
            activePlacement = newValue.placement
            activeDisplayID = hostScreen.flatMap(Self.displayID(for:))
            activeReturnEnabled = canReturn(for: interceptor.clientInfo)
        }
    }

    private func canReturn(for client: SocketServer.ClientInfo) -> Bool {
        configuration.enabled && configuration.estimatedReturn &&
            configuration.target?.matches(client) == true && hostScreen != nil
    }

    private func sendJSON(_ prefix: String, payload: [String: Any],
                          to client: SocketServer.ClientInfo, socket: SocketServer) -> Bool {
        guard let bytes = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: bytes, encoding: .utf8) else { return false }
        return socket.sendResponseAsync(prefix + json, to: client)
    }

    @discardableResult
    private func sendBoundaryConfiguration(to client: SocketServer.ClientInfo, socket: SocketServer) -> Bool {
        let placement = configuration.placement
        let overlap = placement.windowsOverlap
        return sendJSON("boundary:", payload: [
            "enabled": canReturn(for: client),
            "returnEdge": placement.edge.oppositeWireName,
            "minPos": overlap.lowerBound,
            "maxPos": overlap.upperBound
        ], to: client, socket: socket)
    }

    /// Called for both hotkey/manual and edge entry, before input forwarding.
    /// The edge-capable peer receives the exact placement, not estimated depth.
    func beginRemoteSession(client: SocketServer.ClientInfo, socket: SocketServer,
                            entry: RemoteBoundaryEntry?) -> Bool {
        let placement = configuration.placement
        entryPoint = entry?.quartzPoint
        entryEdge = entry == nil ? nil : placement.edge
        activePlacement = placement
        activeDisplayID = entry?.displayID ?? hostScreen.flatMap(Self.displayID(for:))
        pendingReturnPoint = nil
        activeReturnEnabled = canReturn(for: client)
        travel = nil

        if client.supportsEdgeReturn {
            if let entry {
                let edge = placement.edge.oppositeWireName
                let overlap = placement.windowsOverlap
                guard sendJSON("enter:", payload: [
                    "edge": edge,
                    "pos": placement.windowsFraction(fromMac: entry.fraction),
                    "returnEdge": edge,
                    "minPos": overlap.lowerBound,
                    "maxPos": overlap.upperBound
                ], to: client, socket: socket) else { return false }
                // Windows enter always enables returning. If the user's return
                // toggle is off, disable it in the next ordered TCP line.
                if !activeReturnEnabled {
                    return sendBoundaryConfiguration(to: client, socket: socket)
                }
                return true
            }
            return sendBoundaryConfiguration(to: client, socket: socket)
        }
        if let entry, activeReturnEnabled {
            let bounds = CGDisplayBounds(entry.displayID)
            let axis = placement.edge.isVerticalEdge ? bounds.width : bounds.height
            travel = RemoteBoundaryTravel(initialTime: ProcessInfo.processInfo.systemUptime,
                                          maximumDepth: max(200, axis))
        }
        return true
    }

    func installMonitorsIfNeeded() {
        guard configuration.enabled else { removeMonitors(); return }
        if globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                self?.handleLocalMotion(event)
            }
        }
        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                self?.handleLocalMotion(event)
                // The event which initiates a handoff is already in the local
                // AppKit pipeline, so the newly installed Quartz tap cannot consume it.
                return (RemoteInputInterceptor.shared.isControling || RemoteInputInterceptor.shared.isAcquiringInput) ? nil : event
            }
        }
    }

    private func removeMonitors() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        pressure = 0
    }

    static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    var hostScreen: NSScreen? {
        if let id = configuration.hostDisplayID {
            return NSScreen.screens.first { Self.displayID(for: $0) == id }
        }
        return NSScreen.screens.first
    }

    private func handleLocalMotion(_ event: NSEvent) {
        let interceptor = RemoteInputInterceptor.shared
        let now = ProcessInfo.processInfo.systemUptime
        guard configuration.enabled, !isConfiguring, !interceptor.isControling, !interceptor.isAcquiringInput,
              now >= cooldownUntil, NSEvent.pressedMouseButtons == 0,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              let target = configuration.target, let screen = hostScreen,
              let cgEvent = event.cgEvent else { pressure = 0; return }

        let frame = screen.frame
        let point = NSEvent.mouseLocation
        let placement = configuration.placement
        let margin: CGFloat = 2
        let fraction: Double
        let outside: CGPoint
        let nearEdge: Bool
        switch placement.edge {
        case .left:
            nearEdge = abs(point.x - frame.minX) <= margin
            fraction = (frame.maxY - point.y) / frame.height
            outside = CGPoint(x: frame.minX - margin, y: point.y)
        case .right:
            nearEdge = abs(point.x - frame.maxX) <= margin
            fraction = (frame.maxY - point.y) / frame.height
            outside = CGPoint(x: frame.maxX + margin, y: point.y)
        case .top:
            nearEdge = abs(point.y - frame.maxY) <= margin
            fraction = (point.x - frame.minX) / frame.width
            outside = CGPoint(x: point.x, y: frame.maxY + margin)
        case .bottom:
            nearEdge = abs(point.y - frame.minY) <= margin
            fraction = (point.x - frame.minX) / frame.width
            outside = CGPoint(x: point.x, y: frame.minY - margin)
        }
        // Never intercept an edge that leads to another attached Mac display.
        guard nearEdge, placement.containsBoundaryPosition(fraction),
              !NSScreen.screens.contains(where: { $0 != screen && $0.frame.contains(outside) }) else {
            pressure = 0
            return
        }

        let dx = Double(cgEvent.getIntegerValueField(.mouseEventDeltaX))
        let dy = Double(cgEvent.getIntegerValueField(.mouseEventDeltaY))
        let delta = placement.edge.inwardDelta(dx: dx, dy: dy)
        guard delta > 0 else { pressure = 0; return }
        if now - lastPressureTime > 0.25 { pressure = 0 }
        lastPressureTime = now
        pressure += delta
        guard pressure >= 22 else { return }
        pressure = 0
        cooldownUntil = now + 0.6

        guard let socket = interceptor.ConnectSocket,
              let client = socket.getConnectedClients().values.first(where: target.matches),
              socket.isAlive(info: client) else { return }
        guard let displayID = Self.displayID(for: screen) else { return }
        interceptor.setClientInfo(client)
        _ = interceptor.startContorl(edgeEntry: RemoteBoundaryEntry(
            fraction: fraction, quartzPoint: cgEvent.location, displayID: displayID
        ))
    }

    /// Returns true when an edge-initiated remote session should return to Mac.
    func shouldReturn(dx: Int64, dy: Int64, canReturn: Bool) -> Bool {
        guard !RemoteInputInterceptor.shared.clientInfo.supportsEdgeReturn,
              configuration.estimatedReturn, activeReturnEnabled,
              let placement = activePlacement, var state = travel else { return false }
        let result = state.update(inwardDelta: placement.edge.inwardDelta(dx: Double(dx), dy: Double(dy)),
                                  at: ProcessInfo.processInfo.systemUptime, canReturn: canReturn)
        travel = state
        return result
    }

    /// The caller has already verified that this notification belongs to
    /// the active TCP connection. Validate direction and overlap again.
    @discardableResult
    func handleRemoteEdgeReturn(edge: String, pos: Double) -> Bool {
        let interceptor = RemoteInputInterceptor.shared
        guard interceptor.isControling, interceptor.clientInfo.supportsEdgeReturn,
              activeReturnEnabled, let placement = activePlacement,
              edge == placement.edge.oppositeWireName, pos.isFinite, (0...1).contains(pos),
              let displayID = activeDisplayID,
              NSScreen.screens.contains(where: { Self.displayID(for: $0) == displayID })
        else { return false }
        let overlap = placement.windowsOverlap
        // Windows encodes pos to four decimal places.
        let tolerance = 0.00005 + Double.ulpOfOne
        guard pos >= overlap.lowerBound - tolerance, pos <= overlap.upperBound + tolerance else { return false }
        let bounded = max(overlap.lowerBound, min(overlap.upperBound, pos))
        pendingReturnPoint = placement.returnPoint(in: CGDisplayBounds(displayID), windowsFraction: bounded)
        interceptor.stopControl()
        return true
    }

    func remoteSessionEnded(fallbackCursorPoint: CGPoint? = nil) {
        // Re-entering exactly at the blocked edge would otherwise immediately
        // switch back to Windows. Put the local cursor a few points inward.
        if let point = pendingReturnPoint {
            // stopControl restores cursor association before we warp.
            CGWarpMouseCursorPosition(point)
        } else if let point = entryPoint, let edge = entryEdge {
            let inset: CGFloat = 24
            var target = point
            switch edge {
            case .left: target.x += inset
            case .right: target.x -= inset
            case .top: target.y += inset
            case .bottom: target.y -= inset
            }
            CGWarpMouseCursorPosition(target)
        } else if let fallbackCursorPoint {
            CGWarpMouseCursorPosition(fallbackCursorPoint)
        }
        entryPoint = nil
        entryEdge = nil
        activePlacement = nil
        activeDisplayID = nil
        activeReturnEnabled = false
        pendingReturnPoint = nil
        travel = nil
        pressure = 0
        cooldownUntil = ProcessInfo.processInfo.systemUptime + 0.6
    }
}
