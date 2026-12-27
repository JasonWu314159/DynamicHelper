//
//  RemoteInputInterceptor.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/8/4.
//

import Cocoa
import Carbon
import CoreGraphics
import AppKit
import SwiftUI

class RemoteInputInterceptor {
    static var shared: RemoteInputInterceptor = RemoteInputInterceptor()
    
    static var DetectionTime: Double = 5
    static var DetectionInterval: Double = 0.5
    
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    public private(set) var ConnectSocket: SocketServer?
    public private(set) var clientInfo: SocketServer.ClientInfo = SocketServer.ClientInfo(ip: "127.0.0.1", port: 8888,fd: 0)
    private var lastTimeIslandType: IslandTypeManager.IslandType = .hide
    private var ReconnectTimer: Timer?
    private var activeBroadcaster: UDPBroadcaster?
    private var stopBroadcastWorkItem: DispatchWorkItem?
    private var stopReconnectWorkItem: DispatchWorkItem?
    private var CurrentInputSource: TISInputSource?
    private var cachedABCInputSource: TISInputSource?
    private var hiddenCursorDisplay: CGDirectDisplayID?
    private var mouseDisassociated = false
    private var localCursorOrigin: CGPoint?
    private var activationTimer: Timer?
    private var previousForegroundApp: NSRunningApplication?
    private var activationCompletion: ((Bool) -> Void)?
    private var pressedModifiers: Set<UInt16> = []
    private var exitWatchdog: Timer?
    private var exitRequested = false
    private var isStarting = false
    var isAcquiringInput: Bool { isStarting }
    private var toggleShortcutArmed = false
    // TCP and UDP are independently ordered. Keep initial input behind the
    // TCP enter/boundary commands during the Windows entry cooldown.
    private var initialTCPOnlyUntil: TimeInterval = 0
    
    public private(set) var isControling: Bool = false
    private(set) var lastStartError: String?
    
    
    private let selfEventTag: Int64 = 0xD1A01A17
    
    
    
    func setClientInfo(_ clientInfo: SocketServer.ClientInfo?) {
        guard !isControling, !isStarting else { return }
        self.clientInfo = clientInfo ?? self.clientInfo
    }

    @discardableResult
    private func failStart(_ message: String) -> Bool {
        if lastStartError != message {
            print("❌ 遠端控制：\(message)")
        }
        lastStartError = message
        return false
    }

    func startContorl(edgeEntry: RemoteBoundaryEntry? = nil, onActivated: ((Bool) -> Void)? = nil) -> Bool {
        guard !isControling, !isStarting, eventTap == nil else {
            return failStart("已有遠端控制工作階段。")
        }
        guard let ConnectSocket = self.ConnectSocket else {
            return failStart("尚未建立連線。")
        }
        let clients = ConnectSocket.getConnectedClients().values
        // Do not unexpectedly control the previous computer when a different
        // target was selected in the arrangement but is currently offline.
        let candidate: SocketServer.ClientInfo?
        if let target = RemoteBoundaryController.shared.configuration.target {
            candidate = clients.first(where: target.matches)
        } else {
            candidate = clients.first(where: { $0.connectionID == clientInfo.connectionID })
                ?? clients.first(where: { $0.ip == clientInfo.ip && $0.name == clientInfo.name && $0.os == clientInfo.os })
        }
        guard let info = candidate, !RemotePairingPolicy.isBlocked(name: info.name, os: info.os),
              ConnectSocket.isAlive(info: info) else {
            return failStart("目標電腦已離線，請重新連線。")
        }
        // Input Monitoring alone only permits observation, not consuming taps.
        // Never prompt during automatic edge switching or reconnect attempts.
        let permissions = RemoteControlPermissions.current()
        guard permissions.canPost else {
            return failStart("缺少全域輸入控制（PostEvent）權限，請檢查「\(RemoteControlPermissions.controlPermissionName)」。")
        }
        clientInfo = info
        lastStartError = nil

        isStarting = true
        exitRequested = false
        rememberCurrentInputSource()
        localCursorOrigin = edgeEntry?.quartzPoint ?? Self.localCursorPosition()
        cancelReconnect()
        stopFindingComputers()
        if NSApp.isActive {
            return finishStart(info: info, socket: ConnectSocket, edgeEntry: edgeEntry)
        }
        // Cursor disassociation is only reliable when this app owns focus.
        // Wait for activation without blocking AppKit's main run loop.
        previousForegroundApp = NSWorkspace.shared.frontmostApplication
        activationCompletion = onActivated
        NSApp.activate(ignoringOtherApps: true)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.75
        let timer = Timer(timeInterval: 0.01, repeats: true) { [weak self] timer in
            guard let self, self.isStarting else { timer.invalidate(); return }
            if NSApp.isActive {
                timer.invalidate()
                self.activationTimer = nil
                let completion = self.activationCompletion
                self.activationCompletion = nil
                let success = self.finishStart(info: info, socket: ConnectSocket, edgeEntry: edgeEntry)
                completion?(success)
            } else if ProcessInfo.processInfo.systemUptime >= deadline {
                _ = self.failStart("無法取得前景焦點，已取消遠端控制。")
                self.stopControl()
            }
        }
        activationTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        return true
    }

    private func finishStart(info: SocketServer.ClientInfo, socket ConnectSocket: SocketServer,
                             edgeEntry: RemoteBoundaryEntry?) -> Bool {
        defer { isStarting = false }
        guard isStarting, !exitRequested, NSApp.isActive,
              !RemotePairingPolicy.isBlocked(name: info.name, os: info.os),
              ConnectSocket.isAlive(info: info) else {
            stopControl()
            return failStart("未取得前景焦點或目標已離線。")
        }
        let permissions = RemoteControlPermissions.current()
        let eventTypes: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged,
            .leftMouseDown, .leftMouseUp,
            .rightMouseDown, .rightMouseUp,
            .otherMouseDown, .otherMouseUp,
            .mouseMoved,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .scrollWheel
        ]
        let mask: CGEventMask = eventTypes.reduce(0) { $0 | (UInt64(1) << $1.rawValue) }

        // Acquire the complete local filter before sending the remote handoff.
        guard installInputTap(mask: mask, permissions: permissions) else {
            stopControl()
            return failStart("無法完整攔截本機鍵盤與滑鼠（PostEvent：\(permissions.canPost)，ListenEvent：\(permissions.canListen)）。請確認完整輸入權限並重新啟動 App。")
        }
        _ = SwitchToABC()
        pressedModifiers.removeAll()
        let associateResult = CGAssociateMouseAndMouseCursorPosition(0)
        guard associateResult == .success else {
            stopControl()
            return failStart("無法分離本機游標（CGError \(associateResult.rawValue)）。")
        }
        mouseDisassociated = true
        let origin = localCursorOrigin ?? Self.localCursorPosition()
        let display = edgeEntry?.displayID ?? NSScreen.screens.first(where: {
            $0.frame.contains(NSEvent.mouseLocation)
        }).flatMap(RemoteBoundaryController.displayID(for:)) ?? CGMainDisplayID()
        let hideResult = CGDisplayHideCursor(display)
        guard hideResult == .success else {
            stopControl()
            return failStart("無法隱藏本機游標（CGError \(hideResult.rawValue)）。")
        }
        hiddenCursorDisplay = display
        // Park away from the screen edge so a hidden cursor cannot keep
        // activating a hot corner, Dock, or the island. Keep the real return
        // coordinate separate from this temporary anchor.
        localCursorOrigin = origin
        let bounds = CGDisplayBounds(display)
        let anchor = Self.cursorAnchor(near: edgeEntry?.quartzPoint ?? origin, in: bounds)
        guard CGWarpMouseCursorPosition(anchor) == .success else {
            stopControl()
            return failStart("無法固定本機游標位置，未切換至 Windows。")
        }

        guard NSApp.isActive, !exitRequested, let tap = eventTap, CGEvent.tapIsEnabled(tap: tap) else {
            stopControl()
            return failStart("本機輸入攔截未能啟用，未切換至 Windows。")
        }
        let currentType = IslandTypeManager.shared.getNowIslandType()
        if currentType != .RemoteControl { lastTimeIslandType = currentType }
        isControling = true
        exitRequested = false
        initialTCPOnlyUntil = info.supportsEdgeReturn ? ProcessInfo.processInfo.systemUptime + 0.35 : 0
        guard RemoteBoundaryController.shared.beginRemoteSession(client: info, socket: ConnectSocket,
                                                                  entry: edgeEntry) else {
            showDisconnectedAlertAndStop()
            return failStart("傳送跨界配置時連線中斷。")
        }
        startExitWatchdog()
        IslandTypeManager.shared.OutsideChangeIslandType(to: .RemoteControl)
        cancelReconnect()
        stopBroadcastWorkItem?.cancel()
        stopBroadcastWorkItem = nil
        activeBroadcaster?.stopBroadcasting()
        activeBroadcaster = nil

        let fileClipboard = RemoteFileTransfer.shared.begin(peer: info, socket: ConnectSocket)
        if !fileClipboard, let copied = NSPasteboard.general.string(forType: .string) {
            // Windows uses a line-delimited parser. Embedded newlines would be
            // interpreted as separate protocol commands, so send one text line.
            let line = copied.replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            if !ConnectSocket.sendResponseAsync("clipboard:\(line)", to: clientInfo) {
                showDisconnectedAlertAndStop()
                return failStart("傳送剪貼簿時連線中斷。")
            }
        }
        lastStartError = nil
        return true
    }

    /// Convert AppKit's bottom-up global cursor location to Quartz global coordinates.
    private static func localCursorPosition() -> CGPoint {
        let point = NSEvent.mouseLocation
        return CGPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).maxY - point.y)
    }

    private static func cursorAnchor(near point: CGPoint, in bounds: CGRect) -> CGPoint {
        let insetX = min(48, bounds.width / 2)
        let insetY = min(48, bounds.height / 2)
        return CGPoint(x: max(bounds.minX + insetX, min(bounds.maxX - insetX, point.x)),
                       y: max(bounds.minY + insetY, min(bounds.maxY - insetY, point.y)))
    }

    /// Quartz may silently clear event bits for which access is unavailable.
    private func ownEventTaps() -> [CGEventTapInformation]? {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success else { return nil }
        var entries = [CGEventTapInformation](repeating: CGEventTapInformation(),
                                              count: Int(count) + 16)
        guard CGGetEventTapList(UInt32(entries.count), &entries, &count) == .success else { return nil }
        return entries.prefix(Int(count)).filter { $0.tappingProcess == getpid() }
    }

    private func installInputTap(mask: CGEventMask, permissions: RemoteControlPermissions) -> Bool {
        let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        // Use the earliest active tap permitted by the OS; otherwise try the session.
        for location in [CGEventTapLocation.cghidEventTap, .cgSessionEventTap] {
            let before = ownEventTaps().map { Set($0.map(\.eventTapID)) }
            guard let tap = CGEvent.tapCreate(tap: location, place: .headInsertEventTap,
                                              options: .defaultTap, eventsOfInterest: mask,
                                              callback: eventTapCallback, userInfo: refcon) else { continue }
            guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
                CFMachPortInvalidate(tap)
                continue
            }
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            let info = ownEventTaps()?.first(where: { entry in
                entry.tapPoint == location && entry.processBeingTapped == 0 &&
                    (before.map { !$0.contains(entry.eventTapID) } ?? true)
            })
            let complete: Bool
            if let info {
                complete = info.options == .defaultTap && info.enabled &&
                    (info.eventsOfInterest & mask) == mask
            } else {
                // Enumeration may be unavailable. Do not accept a potential
                // mouse-only filter unless both permission preflights pass.
                complete = permissions.canPost && permissions.canListen
            }
            if complete && CGEvent.tapIsEnabled(tap: tap) {
                eventTap = tap
                runLoopSource = source
                print("遠端控制：已啟用 \(location == .cghidEventTap ? "HID" : "Session") Event Tap（\(info == nil ? "權限預檢" : "完整事件遮罩")）")
                return true
            }
            print("遠端控制：攔截不完整，拒絕 \(location) Event Tap")
            CGEvent.tapEnable(tap: tap, enable: false)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFMachPortInvalidate(tap)
        }
        return false
    }

    private static let modifierKeys: [UInt16: (flag: NSEvent.ModifierFlags, side: UInt, pair: UInt)] = [
        56: (.shift, 0x02, 0x06), 60: (.shift, 0x04, 0x06),
        59: (.control, 0x01, 0x2001), 62: (.control, 0x2000, 0x2001),
        58: (.option, 0x20, 0x60), 61: (.option, 0x40, 0x60),
        55: (.command, 0x08, 0x18), 54: (.command, 0x10, 0x18),
        57: (.capsLock, 0, 0)
    ]

    private func modifierPressed(for key: UInt16, flags: NSEvent.ModifierFlags, rawFlags: UInt64) -> Bool {
        guard let modifier = Self.modifierKeys[key], flags.contains(modifier.flag) else { return false }
        // Quartz's device-dependent bits distinguish left/right even when the
        // other side remains held. Aggregate flags remain the primary check.
        if modifier.pair != 0 {
            let raw = UInt(truncatingIfNeeded: rawFlags)
            if raw & modifier.pair != 0 { return raw & modifier.side != 0 }
            // Some synthesized events omit side bits; flagsChanged represents
            // a transition, so a tracked key with its aggregate flag still on
            // is being released while the other side remains pressed.
            return !pressedModifiers.contains(key)
        }
        return true
    }

    private func addModifierFields(_ info: inout [String: Any], flags: NSEvent.ModifierFlags) {
        let active = pressedModifiers.filter { key in
            guard let modifier = Self.modifierKeys[key], key != 57 else { return false }
            return flags.contains(modifier.flag)
        }.sorted()
        let usages = active.map { KeycodeTransfer.hidFromMacKeyCode($0) }
        info["ModifiersUsage"] = usages.map { $0.usage }
        info["ModifiersPage"] = usages.map { $0.page }
        // Some legacy peers only test if this array is empty. Preserve that
        // signal when a modifier was held before the remote session started.
        if usages.isEmpty, let key = Self.modifierKeys.keys.sorted().first(where: {
            $0 != 57 && flags.contains(Self.modifierKeys[$0]!.flag)
        }) {
            let hid = KeycodeTransfer.hidFromMacKeyCode(key)
            info["ModifiersUsage"] = [hid.usage]
            info["ModifiersPage"] = [hid.page]
        }
    }

    // Check raw Quartz flags before NSEvent conversion or self-event filtering.
    fileprivate func isExitShortcut(type: CGEventType, event: CGEvent) -> Bool {
        guard type == .keyDown else { return false }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        guard flags.contains([.maskCommand, .maskAlternate]) else { return false }
        return key == Int64(kVK_Escape) || (key == Int64(kVK_ANSI_U) && flags.contains(.maskControl))
    }

    fileprivate func requestEmergencyExit() {
        guard (isControling || isAcquiringInput), !exitRequested else { return }
        exitRequested = true
        // Do not invalidate a Mach port from inside its own callback.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.exitRequested else { return }
            self.stopControl()
        }
    }

    private func startExitWatchdog() {
        exitWatchdog?.invalidate()
        toggleShortcutArmed = false // the start hotkey may still be held
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, self.isControling else { return }
            // Some system shortcuts never arrive at a session event tap.
            // Poll only during an active session; no idle input monitoring.
            for state in [CGEventSourceStateID.hidSystemState, .combinedSessionState] {
                let flags = CGEventSource.flagsState(state)
                if flags.contains([.maskCommand, .maskAlternate]),
                   CGEventSource.keyState(state, key: CGKeyCode(kVK_Escape)) {
                    self.requestEmergencyExit()
                    return
                }
            }
            let state = CGEventSourceStateID.hidSystemState
            let flags = CGEventSource.flagsState(state)
            let toggle = flags.contains([.maskCommand, .maskAlternate, .maskControl]) &&
                CGEventSource.keyState(state, key: CGKeyCode(kVK_ANSI_U))
            if !toggle { self.toggleShortcutArmed = true }
            if toggle && self.toggleShortcutArmed { self.requestEmergencyExit(); return }
            if let tap = self.eventTap, !CGEvent.tapIsEnabled(tap: tap) {
                self.requestEmergencyExit()
                return
            }
            // If focus is taken away (e.g. a system dialog), release input
            // instead of repeatedly taking focus back from the user.
            if !NSApp.isActive { self.requestEmergencyExit() }
        }
        exitWatchdog = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func HandleInputEvent(_ event: CGEvent) {
        guard isControling, !exitRequested, !isSelfGenerated(event) else { return }
        guard NSApp.isActive else { requestEmergencyExit(); return }
        guard let ConnectSocket = self.ConnectSocket else {
            showDisconnectedAlertAndStop()
            return
        }

        let type = event.type
        let canUseFastInput = ProcessInfo.processInfo.systemUptime >= initialTCPOnlyUntil
        let isKeyboard = type == .keyDown || type == .keyUp || type == .flagsChanged
        var info: [String: Any] = ["eventType": "\(type.rawValue)"]
        if isKeyboard {
            guard let nsEvent = NSEvent(cgEvent: event) else { return }
            let key = nsEvent.keyCode
            let flags = nsEvent.modifierFlags
            let hid = KeycodeTransfer.hidFromMacKeyCode(key)
            info["keyCode"] = key
            info["hidpage"] = hid.page
            info["hidusage"] = hid.usage
            if type == .flagsChanged {
                info["key"] = "modifier"
                if Self.modifierKeys[key] != nil {
                    let pressed = modifierPressed(for: key, flags: flags, rawFlags: event.flags.rawValue)
                    info["modifierPressed"] = pressed
                    if pressed { pressedModifiers.insert(key) }
                    else { pressedModifiers.remove(key) }
                }
            } else {
                info["key"] = nsEvent.charactersIgnoringModifiers ?? "?"
            }
            addModifierFields(&info, flags: flags)
        } else {
            let dx = event.getIntegerValueField(.mouseEventDeltaX)
            let dy = event.getIntegerValueField(.mouseEventDeltaY)
            switch type {
            case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
                let mayReturn = type == .mouseMoved && NSEvent.pressedMouseButtons == 0 &&
                    event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty
                if RemoteBoundaryController.shared.shouldReturn(dx: dx, dy: dy, canReturn: mayReturn) {
                    stopControl()
                    return
                }
                if canUseFastInput && ConnectSocket.sendFastInput(.init(kind: .mouseMove, dx: dx, dy: dy), to: clientInfo) { return }
            case .scrollWheel:
                let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
                let x = event.getDoubleValueField(continuous ? .scrollWheelEventPointDeltaAxis2 : .scrollWheelEventDeltaAxis2)
                let y = event.getDoubleValueField(continuous ? .scrollWheelEventPointDeltaAxis1 : .scrollWheelEventDeltaAxis1)
                if canUseFastInput && ConnectSocket.sendFastInput(.init(kind: .scroll, dx: dx, dy: dy,
                                                      scrollX: x, scrollY: y, continuous: continuous), to: clientInfo) { return }
                info["scrollDeltaX"] = x
                info["scrollDeltaY"] = y
                info["scrollContinuous"] = continuous
            case .otherMouseDown, .otherMouseUp:
                info["buttonNumber"] = event.getIntegerValueField(.mouseEventButtonNumber)
            case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp:
                break
            default:
                return
            }
            info["position"] = ["x": dx, "y": dy]
        }

        if let json = try? JSONSerialization.data(withJSONObject: info),
           let jsonString = String(data: json, encoding: .utf8),
           !ConnectSocket.sendResponseAsync(jsonString, to: clientInfo) {
            showDisconnectedAlertAndStop()
        }
    }

    private func showDisconnectedAlertAndStop() {
        guard isControling else { return }
        stopControl()
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = "連線失敗"
            alert.informativeText = "被控端已斷線"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "確定")
            _ = WorkspaceWindowPolicy.shared.runModal(alert)
        }
    }

    func stopControl() {
        guard isControling || isStarting || eventTap != nil || hiddenCursorDisplay != nil || mouseDisassociated else { return }
        let completion = activationCompletion
        activationCompletion = nil
        activationTimer?.invalidate()
        activationTimer = nil
        isStarting = false
        let wasControlling = isControling
        if wasControlling { RemoteFileTransfer.shared.end(peer: clientInfo) }
        isControling = false
        exitRequested = false
        exitWatchdog?.invalidate()
        exitWatchdog = nil
        if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap = eventTap { CFMachPortInvalidate(tap) }
        runLoopSource = nil
        eventTap = nil
        pressedModifiers.removeAll()
        initialTCPOnlyUntil = 0

        if wasControlling {
            // Keep TCP alive: release is ordered after all prior reliable input.
            // A later startContorl() can reuse this connection immediately.
            ConnectSocket?.sendResponseAsync("release:", to: clientInfo)
            if clientInfo.supportsEdgeReturn {
                ConnectSocket?.sendResponseAsync("boundary:{\"enabled\":false}", to: clientInfo)
            }
            IslandTypeManager.shared.OutsideChangeIslandType(to: lastTimeIslandType)
        }
        let originalCursor = mouseDisassociated ? localCursorOrigin : nil
        localCursorOrigin = nil
        if mouseDisassociated {
            CGAssociateMouseAndMouseCursorPosition(1)
            mouseDisassociated = false
        }
        // Restore the precise remote edge (or original local point for a
        // hotkey session) while the cursor is still hidden.
        RemoteBoundaryController.shared.remoteSessionEnded(fallbackCursorPoint: originalCursor)
        if let display = hiddenCursorDisplay {
            CGDisplayShowCursor(display)
            hiddenCursorDisplay = nil
        }
        SwitchToCurrent()
        let previous = previousForegroundApp
        previousForegroundApp = nil
        if NSApp.isActive, let previous, !previous.isTerminated,
           previous.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            if #available(macOS 14.0, *) { NSApp.yieldActivation(to: previous) }
            previous.activate(options: [])
        }
        completion?(false)
    }

    /// Remove the saved arrangement and reject new handshakes until the
    /// user explicitly allows the device again.
    func unpair(_ target: RemoteBoundaryTarget) {
        RemotePairingPolicy.setBlocked(true, target: target)
        cancelReconnect()
        stopFindingComputers()
        if target.identifies(clientInfo) {
            stopControl()
            clientInfo = SocketServer.ClientInfo(ip: "127.0.0.1", port: 8888, fd: 0)
        }
        let boundary = RemoteBoundaryController.shared
        if let saved = boundary.configuration.target, saved.name == target.name, saved.os == target.os {
            var config = boundary.configuration
            config.enabled = false
            config.target = nil
            boundary.apply(config)
        }
        if let socket = ConnectSocket {
            for client in socket.getConnectedClients().values where target.identifies(client) {
                socket.disconnect(client)
            }
        }
    }

    private func cancelReconnect() {
        stopReconnectWorkItem?.cancel()
        stopReconnectWorkItem = nil
        ReconnectTimer?.invalidate()
        ReconnectTimer = nil
    }

    private func createSocketIfNeeded() {
        guard ConnectSocket == nil else { return }
        let socket = SocketServer()
        socket.onConnect = { [weak socket] info in
            guard let socket else { return }
            RemoteFileTransfer.shared.attachPeer(info, socket: socket)
        }
        socket.onDisconnect = { [weak self] info in
            RemoteFileTransfer.shared.detachPeer(info)
            guard let self, (self.isControling || self.isAcquiringInput),
                  self.clientInfo.connectionID == info.connectionID else { return }
            if self.isControling { self.showDisconnectedAlertAndStop() }
            else {
                _ = self.failStart("目標電腦已離線。")
                self.stopControl()
            }
        }
        socket.onClipboard = { [weak self] info, text in
            guard let self else { return }
            let isActiveControl = self.isControling && self.clientInfo.connectionID == info.connectionID
            guard isActiveControl || info.supportsShelfSync else { return }
            ClipboardManager.shared.recordReceivedText(
                text,
                sourceName: info.name + " (Windows)",
                updatePasteboard: isActiveControl || info.supportsShelfSync)
        }
        socket.onEdgeReturn = { [weak self] info, edge, pos in
            guard let self, self.isControling, info.supportsEdgeReturn,
                  self.clientInfo.connectionID == info.connectionID else { return }
            RemoteBoundaryController.shared.handleRemoteEdgeReturn(edge: edge, pos: pos)
        }
        socket.onShelfRemove = { _, fileName in
            fileStorage.removeRemoteSyncedFile(named: fileName)
        }
        socket.onShelfClear = { _ in
            fileStorage.clearRemoteSyncedFiles()
        }
        ConnectSocket = socket
    }

    /// Passive TCP listener for Windows' remembered-IP/direct-connect mode.
    /// Starting discovery is independent and never required for listening.
    func ensureServerListening() {
        createSocketIfNeeded()
        ConnectSocket?.start()
    }

    func startFoundOtherComputer(DetectionTime: Double = RemoteInputInterceptor.DetectionTime, DetectionInterval: Double = RemoteInputInterceptor.DetectionInterval) {
        stopBroadcastWorkItem?.cancel()
        stopBroadcastWorkItem = nil
        activeBroadcaster?.stopBroadcasting()
        
        ensureServerListening()
        let broadcaster = UDPBroadcaster(message: "Remote Control is finding other computer")
        activeBroadcaster = broadcaster
        broadcaster.startBroadcasting(interval: DetectionInterval)
        
        let work = DispatchWorkItem { [weak self] in
            broadcaster.stopBroadcasting()
            if self?.activeBroadcaster === broadcaster {
                self?.activeBroadcaster = nil
            }
            self?.stopBroadcastWorkItem = nil
        }
        stopBroadcastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + DetectionTime, execute: work)
    }
    
    func stopFindingComputers() {
        stopBroadcastWorkItem?.cancel()
        stopBroadcastWorkItem = nil
        activeBroadcaster?.stopBroadcasting()
        activeBroadcaster = nil
    }

    func ReconnectToLastComputer(DetectionTime: Double = 1, DetectionInterval: Double = 0.1,
                                 onFailure: (() -> Void)? = nil) {
        guard !isControling, !isStarting else { return }
        cancelReconnect()
        if startContorl() { return }
        guard CGPreflightPostEventAccess() else {
            onFailure?()
            return
        }
        startFoundOtherComputer(DetectionTime: DetectionTime, DetectionInterval: DetectionInterval)
        ReconnectTimer = Timer.scheduledTimer(withTimeInterval: DetectionInterval, repeats: true) { [weak self] _ in
            _ = self?.startContorl() // success cancels both timers
        }
        let stopWork = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.cancelReconnect()
            if !self.isControling && !self.isStarting && !self.startContorl() { onFailure?() }
        }
        stopReconnectWorkItem = stopWork
        DispatchQueue.main.asyncAfter(deadline: .now() + DetectionTime, execute: stopWork)
    }

    func rememberCurrentInputSource() {
        guard let currentInputSource = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            return
        }
        CurrentInputSource = currentInputSource
    }
    
    func SwitchToABC() -> Bool {
        guard let currentInputSource = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            return false
        }
        let abcInputSource: TISInputSource
        if let cached = cachedABCInputSource {
            abcInputSource = cached
        } else {
            let properties = [
                kTISPropertyInputSourceID: "com.apple.keylayout.ABC"
            ] as CFDictionary
            guard let abcInputSources = TISCreateInputSourceList(properties, false)?.takeRetainedValue() as? [TISInputSource],
                  let first = abcInputSources.first else {
                return false
            }
            cachedABCInputSource = first
            abcInputSource = first
        }
        
        if currentInputSource != abcInputSource {
            let statusSet = TISSelectInputSource(abcInputSource)
            if statusSet != noErr {
                return false
            }
        }
        return true
    }
    
    func SwitchToCurrent() {
        guard let source = CurrentInputSource else { return }
        _ = TISSelectInputSource(source)
        CurrentInputSource = nil
    }
    
    fileprivate func handleTapDisabled() {
        // Fail open on a disabled tap. Re-enabling indefinitely can trap the
        // user with a hidden and disassociated local cursor.
        if isControling { print("遠端控制：Event Tap 已停用，結束接管並還原游標") }
        requestEmergencyExit()
    }
    
    fileprivate func isSelfGenerated(_ event: CGEvent) -> Bool {
        // Only skip explicitly tagged synthetic events. A source PID is not
        // proof of synthetic input and must not bypass an active local filter.
        event.getIntegerValueField(.eventSourceUserData) == selfEventTag
    }
    
}

@_cdecl("eventTapCallback")
func eventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon = refcon else {
        return Unmanaged.passUnretained(event)
    }

    let interceptor = Unmanaged<RemoteInputInterceptor>.fromOpaque(refcon).takeUnretainedValue()
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        interceptor.handleTapDisabled()
        return Unmanaged.passUnretained(event)
    }
    if (interceptor.isControling || interceptor.isAcquiringInput), interceptor.isExitShortcut(type: type, event: event) {
        interceptor.requestEmergencyExit()
        return nil
    }
    if interceptor.isSelfGenerated(event) {
        return Unmanaged.passUnretained(event)
    }
    guard interceptor.isControling else {
        // A nested run-loop dispatch during cursor/IME setup must not deliver
        // local clicks after the local filter has acquired input.
        return interceptor.isAcquiringInput ? nil : Unmanaged.passUnretained(event)
    }
    interceptor.HandleInputEvent(event)
    return nil // 阻止本地處理（可改為 return event 傳下去）
}

struct ScreenMouseInfo {
    let pointSize: CGSize           // 螢幕解析度（點）
    let pixelSize: CGSize           // 螢幕解析度（像素）
    let mouseLocationInScreen: CGPoint  // 滑鼠在該螢幕中的相對位置（點）
}

func getCurrentScreenMouseInfo() -> ScreenMouseInfo? {
    let globalMouseLocation = NSEvent.mouseLocation

    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(globalMouseLocation) }) else {
        return nil
    }

    let screenFrame = screen.frame
    let scale = screen.backingScaleFactor

    let mouseInScreen = CGPoint(
        x: globalMouseLocation.x - screenFrame.origin.x,
        y: globalMouseLocation.y - screenFrame.origin.y
    )

    let pointSize = screenFrame.size
    let pixelSize = CGSize(width: pointSize.width * scale, height: pointSize.height * scale)

    return ScreenMouseInfo(
        pointSize: pointSize,
        pixelSize: pixelSize,
        mouseLocationInScreen: mouseInScreen
    )
}

extension AppDelegate{
    func SetShortCutKey() {
        let boundary = RemoteBoundaryController.shared
        boundary.installMonitorsIfNeeded()
        RemoteInputInterceptor.shared.ensureServerListening()
        if boundary.configuration.enabled, boundary.configuration.target != nil {
            RemoteInputInterceptor.shared.startFoundOtherComputer()
        }
        HotKeyManager.shared.registerHotKey(
            keyCode: UInt32(kVK_ANSI_U),
            modifiers: UInt32(cmdKey | optionKey | controlKey)
        ) { [weak self] in
            let interceptor = RemoteInputInterceptor.shared
            if interceptor.isControling || interceptor.isAcquiringInput {
                interceptor.stopControl()
                return
            }
            // Warm TCP connection: no discovery delay or selection window.
            if interceptor.startContorl() { return }
            interceptor.ReconnectToLastComputer(DetectionTime: 1, DetectionInterval: 0.1) { [weak self] in
                self?.showRemoteControlChooseWindow()
            }
        }
    }
}
