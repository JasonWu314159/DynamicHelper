//
//  Setting.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 4/23/25.
//

import SwiftUI
import AppKit
import CoreGraphics
import LaunchAtLogin

struct ScreenInfo: Identifiable, Hashable {
    var id: CGDirectDisplayID { displayID }
    let index: Int
    let screen: NSScreen
    let displayID: CGDirectDisplayID
    let isBuiltin: Bool
    var name: String {
        if index == 0{
            return "主要顯示器 \(screen.localizedName)"
        }
        return "延伸顯示器 \(index) (\(screen.localizedName))"
    }
}

func getAllScreenInfo() -> [ScreenInfo] {
    NSScreen.screens.enumerated().compactMap { (index, screen) in
        guard let screenID = screen.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID else {
            return nil
        }
        let isBuiltin = CGDisplayIsBuiltin(screenID) != 0
        return ScreenInfo(index: index, screen: screen, displayID: screenID, isBuiltin: isBuiltin)
    }
}

struct SettingsView: View {
    @State private var selectedItem: String = "home"
    
    
    var body: some View {
        NavigationSplitView {
            List(selection: $selectedItem) {
                NavigationLink(value: "home"){
                    Label("基本", systemImage: "gear")
                }
                NavigationLink(value: "IslandInteraction") {
                    Label("外觀與操作", systemImage: "slider.horizontal.3")
                }
                NavigationLink(value: "Activity") {
                    Label("小窗活動", systemImage: "music.note")
                }
                NavigationLink(value: "ClockPreferences") {
                    Label("時鐘與行事曆", systemImage: "clock")
                }
                NavigationLink(value: "CopyBook"){
                    Label("剪貼簿與檔案", systemImage: "document.on.clipboard")
                }
                NavigationLink(value: "Notifications") {
                    Label("通知", systemImage: "bell.badge")
                }
                NavigationLink(value: "AgentActivity") {
                    Label("Agent 整合", systemImage: "bolt.horizontal.circle")
                }
                NavigationLink(value: "Permissions") {
                    Label("權限管理", systemImage: "hand.raised")
                }
                NavigationLink(value: "SmartAssistant") {
                    Label("Smart Assistant", systemImage: "sparkles")
                }
            }
            .listStyle(SidebarListStyle())
            .toolbar(removing: .sidebarToggle)
            .frame(minWidth: 200, maxWidth: 200)
        } detail: {
            Group{
                switch selectedItem{
                case "home":
                    FundationSetting()
                case "IslandInteraction":
                    IslandInteractionSettings()
                case "Activity":
                    IslandActivitySettings()
                case "ClockPreferences":
                    ClockPreferenceSettings()
                case "CopyBook":
                    CopyBookSetting()
                case "Notifications":
                    IslandNotificationSettings()
                case "AgentActivity":
                    AgentActivitySettings()
                case "Permissions":
                    PermissionSettings()
                case "SmartAssistant":
                    SmartAssistantSettings()
                default:
                    FundationSetting()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        }
        //            .frame(minWidth: 200, maxWidth: 200)
        .onDisappear{
            saveSettings()
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar(removing: .sidebarToggle)
        .toolbar {
            Button(action: {
                saveSettings()
                NSApp.terminate(nil)
            })
            {
                Image( systemName: "power.circle.fill")
                    .resizable()
                    .scaledToFit()
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 700, minHeight: 420)
        .background(Color(NSColor.windowBackgroundColor))
        
    }
    
}

struct GlassEffectIfAvailable: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content//glassEffect()
        } else {
            content
        }
    }
}




//var defaultWindowType:WindowType = .exten
//var lastWindowType:WindowType = .exten
var shouldSaveCopyBook: Bool = false
var autoRecordCopyBook: Bool = true
var ignoreConcealedCopyBook: Bool = true
var showCopyToastWhenHidden: Bool = true
var copyBookMaxItems: Int = 20
var defaultWindowPos: Int = 0


func saveBasicSettings() {
    let defaults = UserDefaults.standard
    defaults.set(IslandTypeManager.shared.defaultWindowType.rawValue, forKey: "defaultWindowType")
    defaults.set(IslandTypeManager.shared.lastWindowType.rawValue, forKey: "lastWindowType")
    defaults.set(defaultWindowPos, forKey: "defaultWindowPos")
}

func saveSettings() {
    saveBasicSettings()
    let defaults = UserDefaults.standard
    defaults.set(shouldSaveCopyBook, forKey: "shouldSaveCopyBook")
    defaults.set(autoRecordCopyBook, forKey: "autoRecordCopyBook")
    defaults.set(ignoreConcealedCopyBook, forKey: "ignoreConcealedCopyBook")
    defaults.set(showCopyToastWhenHidden, forKey: "showCopyToastWhenHidden")
    defaults.set(copyBookMaxItems, forKey: "copyBookMaxItems")

    let manager = ClipboardManager.shared
    if manager.isAutoRecordEnabled != autoRecordCopyBook {
        manager.isAutoRecordEnabled = autoRecordCopyBook
    }
    if manager.ignoreConcealedItems != ignoreConcealedCopyBook {
        manager.ignoreConcealedItems = ignoreConcealedCopyBook
    }
    if manager.showCopyToastWhenHidden != showCopyToastWhenHidden {
        manager.showCopyToastWhenHidden = showCopyToastWhenHidden
    }
    if manager.maxUnpinnedItems != copyBookMaxItems {
        manager.updateMaxUnpinnedItems(copyBookMaxItems)
    }
    manager.saveToDisk()

    ScreenMonitor.invalidateCache()
}


func getSettings() {
    let defaults = UserDefaults.standard
    if let raw = defaults.string(forKey: "lastWindowType"),
       let type = IslandTypeManager.IslandType(rawValue: raw) {
        IslandTypeManager.shared.lastWindowType = type
    }
    if defaults.object(forKey: "defaultWindowPos") != nil {
        if let raw = defaults.string(forKey: "defaultWindowPos"), let pos = Int(raw) {
            defaultWindowPos = pos
        } else {
            defaultWindowPos = defaults.integer(forKey: "defaultWindowPos")
        }
    }
    if let raw = defaults.string(forKey: "defaultWindowType"),
       let type = IslandTypeManager.IslandType(rawValue: raw) {
        IslandTypeManager.shared.defaultWindowType = type
        if IslandTypeManager.shared.defaultWindowType != .hide {
            IslandTypeManager.shared.lastWindowType = IslandTypeManager.shared.defaultWindowType
        }
    }
    shouldSaveCopyBook = defaults.bool(forKey: "shouldSaveCopyBook")
    if defaults.object(forKey: "autoRecordCopyBook") != nil {
        autoRecordCopyBook = defaults.bool(forKey: "autoRecordCopyBook")
    } else {
        autoRecordCopyBook = true
    }
    if defaults.object(forKey: "ignoreConcealedCopyBook") != nil {
        ignoreConcealedCopyBook = defaults.bool(forKey: "ignoreConcealedCopyBook")
    } else {
        ignoreConcealedCopyBook = true
    }
    if defaults.object(forKey: "showCopyToastWhenHidden") != nil {
        showCopyToastWhenHidden = defaults.bool(forKey: "showCopyToastWhenHidden")
    } else {
        showCopyToastWhenHidden = true
    }
    let savedMax = defaults.integer(forKey: "copyBookMaxItems")
    copyBookMaxItems = savedMax >= 5 ? savedMax : 20

    let manager = ClipboardManager.shared
    manager.isAutoRecordEnabled = autoRecordCopyBook
    manager.ignoreConcealedItems = ignoreConcealedCopyBook
    manager.showCopyToastWhenHidden = showCopyToastWhenHidden
    manager.maxUnpinnedItems = copyBookMaxItems
    manager.loadFromDisk()

    ScreenMonitor.invalidateCache()
}


extension AppDelegate {
    func showSettingsWindow() {
        if settingsWindow == nil {
            let size: CGSize = .init(width: 760, height: 520)
            let origin: CGPoint = .init(x: (NSScreen.main?.frame.width ?? 0) / 2 - size.width / 2,
                                        y: (NSScreen.main?.frame.height ?? 0) / 2 - size.height / 2)
            
            let window = NSWindow(
                contentRect: NSRect(origin: origin, size: size),
                styleMask: [.titled,.closable,.resizable,.fullSizeContentView],
                backing: .buffered,
                defer: false)
            
            window.title = "設定"
            window.minSize = NSSize(width: 700, height: 450)
            window.isReleasedWhenClosed = false
//            window.styleMask.remove(.resizable) 
            window.contentView = NSHostingView(rootView: SettingsView())
            settingsWindowDelegate = SettingsWindowDelegate(appDelegate: self)
            window.delegate = settingsWindowDelegate
            WorkspaceWindowPolicy.shared.register(window)
            window.isMovableByWindowBackground = true
            window.isExcludedFromWindowsMenu = false
            window.toolbarStyle = .unified
            window.titleVisibility = .visible
            window.titlebarAppearsTransparent = true
//            window.windowToolbarSeparator = 
            window.identifier = NSUserInterfaceItemIdentifier("DynamicHelperSettingsWindow")

            
            settingsWindow = window
        }
        
        if let settingsWindow { WorkspaceWindowPolicy.shared.refresh(settingsWindow) }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    
}


final class SettingsWindowDelegate: NSObject, NSWindowDelegate {
    weak var appDelegate: AppDelegate?

    init(appDelegate: AppDelegate) {
        self.appDelegate = appDelegate
    }

    func windowWillClose(_ notification: Notification) {
        appDelegate?.settingsWindow = nil
        saveSettings()
    }
}



#Preview {
    SettingsView()
}
