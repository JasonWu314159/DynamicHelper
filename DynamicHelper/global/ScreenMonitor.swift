//
//  ScreenMonitor.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/5/29.
//

import AppKit
import Cocoa

class ScreenMonitor {
    weak var appDelegate: AppDelegate?
    static var nowScreen: NSScreen = NSScreen.main ?? NSScreen()
    private static var cachedScreen: NSScreen?
    private static var cachedPos: Int = Int.min
    
    init(_ app: AppDelegate) {
        appDelegate = app
        ScreenMonitor.invalidateCache()
        ScreenMonitor.nowScreen = ScreenMonitor.getNowScreen()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
    
    static func invalidateCache() {
        cachedScreen = nil
        cachedPos = Int.min
    }
    
    @objc private func handleScreenChange(notification: Notification) {
        ScreenMonitor.invalidateCache()
        ScreenMonitor.nowScreen = ScreenMonitor.getNowScreen()
        DispatchQueue.main.async {
            IslandTypeManager.shared.refreshIsland()
        }
    }
    
    func refreshWindowSize(
        window: NSWindow,
        winType: IslandTypeManager.IslandType = IslandTypeManager.shared.getNowIslandType()
    ) {
        var size = IslandTypeManager.getWindowSize(winType)
        size.width += 2 * abs(IslandTypeManager.getWindowCenterOffset(winType))
        let sizeDelta: CGFloat = IslandTypeManager.getWindowRadius(winType).up * 2
        size.height += sizeDelta
        refreshWindowSize(window: window, size: size)
    }
    
    func refreshWindowSize(window: NSWindow, size: CGSize = IslandTypeManager.shared.getNowWindowSize()) {
        let screen = ScreenMonitor.getNowScreen()
        let frame = NSRect(
            origin: NSPoint(
                x: screen.frame.origin.x + screen.frame.size.width / 2 - size.width / 2,
                y: screen.frame.origin.y + screen.frame.size.height - size.height + IslandTypeManager.EdgeToTop - IslandTypeManager.windowTopInset
            ),
            size: size
        )
        window.setFrame(frame, display: true, animate: false)
    }
    
    static func getNowScreen() -> NSScreen {
        if let cached = cachedScreen, cachedPos == defaultWindowPos {
            return cached
        }
        
        let screens = getAllScreenInfo()
        guard !screens.isEmpty else {
            return NSScreen.main ?? nowScreen
        }
        
        let screen: NSScreen
        if defaultWindowPos == -1 {
            if let builtin = screens.first(where: { $0.isBuiltin }) {
                screen = builtin.screen
            } else {
                screen = screens[0].screen
            }
        } else if defaultWindowPos >= 0 && defaultWindowPos < screens.count {
            screen = screens[defaultWindowPos].screen
        } else {
            screen = screens[screens.count - 1].screen
        }
        
        cachedScreen = screen
        cachedPos = defaultWindowPos
        nowScreen = screen
        return screen
    }
}
