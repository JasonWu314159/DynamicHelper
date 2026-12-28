//
//  AppDelegate.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/4/13.
//

import SwiftUI
import Carbon.HIToolbox

class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var settingsWindow: NSWindow?
    var RemoteControlChooseWindow: NSWindow?
    var space = CGSSpace(level: Int(INT_MAX))
    var settingsWindowDelegate: SettingsWindowDelegate!
    var powerMonitor: PowerMonitor?
    var loginObserverToken: NSObjectProtocol?
    
    var islandView: IslandView!
    var remoteControlChooseWindowDelegate: RemoteControlChooseWindowDelegate!
    var isProgrammaticallyClosingRemoteControlWindow = false
    var keepAliveTimer: Timer?
    var keepAliveActivity: NSObjectProtocol?
    
    var screenMonitor: ScreenMonitor!

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Clean any orphaned CopiedItems left behind if a previous session crashed or force-quit
        DeleteAllCopyFile()
        getSettings()
        Task { @MainActor in AppUpdateController.shared.start() }
        ClipboardManager.shared.startMonitoring()
        StorageRetentionCoordinator.shared.start()
        islandView = IslandView(
            hoverState: HoverState.IslandHoverState,
            appDelegate: self
        )
        powerMonitor = PowerMonitor.shared
        screenMonitor = ScreenMonitor(self)
        SetShortCutKey()
        LoginObserver(notification)
        
        // Pre-warm CPU reader & SystemKit in background so app window renders immediately
        DispatchQueue.global(qos: .utility).async {
            _ = CPULoadReader.shared.read()
        }
        
        let hostView = NSHostingView(rootView: islandView)
        let contentSize = hostView.fittingSize // 取得實際尺寸
        
        let targetScreen = ScreenMonitor.getNowScreen()
        let screenWidth = targetScreen.frame.width
        let windowWidth: CGFloat = contentSize.width
        let windowHeight: CGFloat = contentSize.height
        
        let rect = NSRect(x: targetScreen.frame.origin.x + (screenWidth - windowWidth) / 2,
                          y: targetScreen.frame.origin.y + targetScreen.frame.height - windowHeight + IslandTypeManager.EdgeToTop - IslandTypeManager.windowTopInset,
                          width: windowWidth,
                          height: windowHeight)
        
        window = DynamicWindow(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        window.level = NSWindow.Level(rawValue: 200)//min:102 max:500
        window.ignoresMouseEvents = false
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        
        window.contentView = hostView
        window.orderFrontRegardless()
        space.windows.insert(window)
        SystemAdjustmentController.shared.start()
        AgentActivityMonitor.shared.start()
        startKeepAliveTimer()
        preventAppNap()
    }
    
    func update(type: IslandTypeManager.IslandType) {
        guard let win = self.window else { return }
        screenMonitor.refreshWindowSize(window: win, winType: type)
    }
    
    func update(size: CGSize) {
        guard let win = self.window else { return }
        screenMonitor.refreshWindowSize(window: win, size: size)
    }
    
    func preventAppNap() {
        keepAliveActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "Prevent App Nap for Dynamic Island"
        )
    }
    
    func startKeepAliveTimer() {
        keepAliveTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            guard let self = self, !ShelfDragSession.shared.isDragging else { return }
            self.window?.orderFrontRegardless()
        }
        timer.tolerance = 60
        keepAliveTimer = timer
    }
    
    func applicationWillTerminate(_ notification: Notification) {
        keepAliveTimer?.invalidate()
        keepAliveTimer = nil
        if let activity = keepAliveActivity {
            ProcessInfo.processInfo.endActivity(activity)
            keepAliveActivity = nil
        }
        if let token = loginObserverToken {
            DistributedNotificationCenter.default().removeObserver(token)
            loginObserverToken = nil
        }
        SystemAdjustmentController.shared.stop()
        AgentActivityMonitor.shared.stop()
        HotKeyManager.shared.unregisterHotKey()
        SystemAudioSpectrumEngine.shared.shutdownImmediately()
        NetworkSpeedTester.shared.stopTest(resetToIdle: false)
        NetStateMonitor.shared.terminate()
        if RemoteInputInterceptor.shared.isControling {
            RemoteInputInterceptor.shared.stopControl()
        }
        RemoteInputInterceptor.shared.ConnectSocket?.stop()
        screenMonitor = nil
        StorageRetentionCoordinator.shared.stop()
        ClipboardManager.shared.handleAppWillTerminate()
        DeleteAllCopyFile()
        space.destroy()
    }
}


