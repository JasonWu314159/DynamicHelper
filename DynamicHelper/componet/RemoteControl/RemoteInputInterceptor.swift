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
    private var lastAliveCheckTime: TimeInterval = 0
    
    public private(set) var isControling: Bool = false
    
    
    private let selfEventTag: Int64 = 0xD1A01A17
    private let selfPID: pid_t = getpid()
    
    private var lastMousePosition: CGPoint = .zero
    
    
    func setClientInfo(_ clientInfo: SocketServer.ClientInfo?) {
        self.clientInfo = clientInfo ?? self.clientInfo
    }

    func startContorl() -> Bool{
        guard let ConnectSocket = self.ConnectSocket else { return false }
        var hasThisClient: Bool = false
        for (_, info) in ConnectSocket.getConnectedClients() {
            if info.ip == self.clientInfo.ip {
                self.clientInfo = info
                hasThisClient = true
                break
            }
        }
        if !hasThisClient { return false }
        
        if !ConnectSocket.isAlive(info: self.clientInfo) { return false }
        
        if isControling { return false }
        
        guard eventTap == nil else { return false }
        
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

        let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())

        eventTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: eventTapCallback,
            userInfo: refcon
        )

        guard let eventTap = eventTap else {
            print("❌ 無法建立 event tap")
            return false
        }
        

        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: eventTap, enable: true)
        lastTimeIslandType = IslandTypeManager.shared.getNowIslandType()
        IslandTypeManager.shared.OutsideChangeIslandType(to: .RemoteControl)
        isControling = true
        rememberCurrentInputSource()
        _ = SwitchToABC()
        
        let pasteboard = NSPasteboard.general
        if let copied = pasteboard.string(forType: .string) {
            ConnectSocket.sendResponse("clipboard:\(copied)\n", to: clientInfo)
        }
        lastMousePosition = NSEvent.mouseLocation
        CGAssociateMouseAndMouseCursorPosition(0)
        return true
    }

    func HandleInputEvent(_ event: CGEvent) {
        if isSelfGenerated(event) { return }
        
        let isKeyboardEvent = (event.type == .keyDown || event.type == .keyUp || event.type == .flagsChanged)
        if isKeyboardEvent && !SwitchToABC() { return }
        
        if isKeyboardEvent,
           let nsEvent = NSEvent(cgEvent: event),
           event.type == .keyDown || event.type == .flagsChanged {
            let keyCode = nsEvent.keyCode
            let flags = nsEvent.modifierFlags

            // ✅ 偵測中斷熱鍵：Command + Option + Escape（keyCode 53 是 Esc）
            if (flags.contains(.command) && flags.contains(.option) && flags.contains(.control) && keyCode == kVK_ANSI_U)
                || (flags.contains(.command) && flags.contains(.option) && keyCode == 53)
            {
                stopControl()
                ConnectSocket?.stop()
                return
            }
        }
        
        var info: [String: Any] = [:]

        switch event.type {
        case .keyDown, .keyUp:
            if let nsEvent = NSEvent(cgEvent: event) {
                let hid = KeycodeTransfer.hidFromMacKeyCode(nsEvent.keyCode)
                info["eventType"] = "\(event.type.rawValue)"
                info["keyCode"] = nsEvent.keyCode
                info["hidpage"] = hid.page
                info["hidusage"] = hid.usage
                info["key"] = nsEvent.charactersIgnoringModifiers ?? "?"
                let flags = nsEvent.modifierFlags
                var ModifiersUsage: [UInt16] = []
                var ModifiersPage: [UInt16] = []
                
                if flags.contains(.command) || flags.contains(.shift) || flags.contains(.control) || flags.contains(.option) {
                    ModifiersUsage.append(hid.usage)
                    ModifiersPage.append(hid.page)
                }
                
                info["ModifiersUsage"] = ModifiersUsage
                info["ModifiersPage"] = ModifiersPage
            }
            
        case .flagsChanged:
            if let nsEvent = NSEvent(cgEvent: event) {
                let flags = nsEvent.modifierFlags
                info["eventType"] = "\(event.type.rawValue)"
                info["keyCode"] = nsEvent.keyCode
                info["key"] = "modifier"
                var ModifiersUsage: [UInt16] = []
                var ModifiersPage: [UInt16] = []
                
                if flags.contains(.command) || flags.contains(.shift) || flags.contains(.control) || flags.contains(.option) {
                    let hid = KeycodeTransfer.hidFromMacKeyCode(nsEvent.keyCode)
                    ModifiersUsage.append(hid.usage)
                    ModifiersPage.append(hid.page)
                }
                
                info["ModifiersUsage"] = ModifiersUsage
                info["ModifiersPage"] = ModifiersPage
            }
        case .mouseMoved, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                .leftMouseDragged, .rightMouseDragged, .scrollWheel, .otherMouseDown, .otherMouseDragged, .otherMouseUp:
            info["eventType"] = "\(event.type.rawValue)"
            let x: CGFloat = CGFloat(event.getIntegerValueField(.mouseEventDeltaX))
            let y: CGFloat = CGFloat(event.getIntegerValueField(.mouseEventDeltaY))

            info["position"] = ["x": x, "y": y]
            if event.type == .scrollWheel {
                info["scrollDeltaY"] = event.getDoubleValueField(.scrollWheelEventDeltaAxis1)
            }
            postMouseMove(to: lastMousePosition)
        default:
            return
        }

        if let json = try? JSONSerialization.data(withJSONObject: info),
           let jsonString = String(data: json, encoding: .utf8) {
            guard let ConnectSocket = self.ConnectSocket else {
                DispatchQueue.main.async {
                    let alert = NSAlert()
                    alert.messageText = "連線失敗"
                    alert.informativeText = "socket server還沒啟動"
                    alert.alertStyle = .warning
                    alert.addButton(withTitle: "確定")
                    alert.runModal()
                }
                stopControl()
                return
            }
            
            let now = CACurrentMediaTime()
            let shouldProbeAlive = isKeyboardEvent || (now - lastAliveCheckTime > 0.5)
            if shouldProbeAlive {
                lastAliveCheckTime = now
                if !ConnectSocket.isAlive(info: self.clientInfo) {
                    showDisconnectedAlertAndStop()
                    return
                }
            }
            
            if !ConnectSocket.sendResponse(jsonString, to: clientInfo) {
                showDisconnectedAlertAndStop()
            }
        }
    }
    
    private func showDisconnectedAlertAndStop() {
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = "連線失敗"
            alert.informativeText = "被控端已斷線"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "確定")
            alert.runModal()
        }
        stopControl()
    }

    func stopControl() {
        CGAssociateMouseAndMouseCursorPosition(1)
        IslandTypeManager.shared.OutsideChangeIslandType(to: lastTimeIslandType)
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap = eventTap {
            CFMachPortInvalidate(tap)
        }
        runLoopSource = nil
        eventTap = nil
        isControling = false
        SwitchToCurrent()
    }

    func startFoundOtherComputer(DetectionTime: Double = RemoteInputInterceptor.DetectionTime, DetectionInterval: Double = RemoteInputInterceptor.DetectionInterval) {
        stopBroadcastWorkItem?.cancel()
        stopBroadcastWorkItem = nil
        activeBroadcaster?.stopBroadcasting()
        
        let broadcaster = UDPBroadcaster(message: "Remote Control is finding other computer")
        activeBroadcaster = broadcaster
        broadcaster.startBroadcasting(interval: DetectionInterval)
        ConnectSocket = ConnectSocket ?? SocketServer()
        ConnectSocket?.start()
        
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
    
    func ReconnectToLastComputer(DetectionTime: Double = 1, DetectionInterval: Double = 0.1) {
        startFoundOtherComputer(DetectionTime: DetectionTime, DetectionInterval: DetectionInterval)
        stopReconnectWorkItem?.cancel()
        stopReconnectWorkItem = nil
        ReconnectTimer?.invalidate()
        ReconnectTimer = nil
        ReconnectTimer = Timer.scheduledTimer(withTimeInterval: DetectionInterval, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.startContorl() {
                self.stopReconnectWorkItem?.cancel()
                self.stopReconnectWorkItem = nil
                self.ReconnectTimer?.invalidate()
                self.ReconnectTimer = nil
            }
        }
        let stopWork = DispatchWorkItem { [weak self] in
            self?.ReconnectTimer?.invalidate()
            self?.ReconnectTimer = nil
            self?.stopReconnectWorkItem = nil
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
    }
    
    private func tagAsSelfEvent(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: selfEventTag)
    }
    
    func postMouseMove(to point: CGPoint) {
        CGAssociateMouseAndMouseCursorPosition(1)
        guard let src = CGEventSource(stateID: .hidSystemState),
              let e = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) else {
            print("Move failed")
            return
        }
        tagAsSelfEvent(e) // 標記為本程式事件
        e.post(tap: .cghidEventTap)
//        DispatchQueue.main.async {
            CGWarpMouseCursorPosition(point)
//            
//        }
        
    }
    
    fileprivate func handleTapDisabled() {
        if let tap = eventTap, isControling {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }
    
    fileprivate func isSelfGenerated(_ event: CGEvent) -> Bool {
        // 第一層：PID 比對（本程式產生的 Quartz 事件，通常會帶本 PID）
        let pid = event.getIntegerValueField(.eventSourceUnixProcessID)
        if pid == selfPID { return true }

        // 第二層：自訂 userData 標記
        let tag = event.getIntegerValueField(.eventSourceUserData)
        if tag == selfEventTag { return true }

        return false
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
    if interceptor.isSelfGenerated(event) {
        return Unmanaged.passUnretained(event)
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
        HotKeyManager.shared.registerHotKey(
            keyCode: UInt32(kVK_ANSI_U),
            modifiers: UInt32(cmdKey | optionKey | controlKey)
        ) { [weak self] in
            let t: Double = 1
            let i: Double = 0.1
            RemoteInputInterceptor.shared.ReconnectToLastComputer(DetectionTime: t, DetectionInterval: i)
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
                if !RemoteInputInterceptor.shared.isControling {
                    self?.showRemoteControlChooseWindow()
                }
            }
        }
    }
}
