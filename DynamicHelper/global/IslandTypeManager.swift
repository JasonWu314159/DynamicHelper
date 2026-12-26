//
//  IslandTypeManager.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/6/2.
//

import SwiftUI
import AppKit
import Combine



class IslandTypeManager: ObservableObject {
    static let shared = IslandTypeManager()
    
    static let StandardSizeLevel:Int = 10
    enum IslandType:String, Codable{
        case hide
        case onCountdown
        case onNotification
        case onLogin
        case onMusicPlaying
        case onMusicChanging
        case onCharge
        case onCopy
        case gameMode
        case exten
        case Music
        case Drop
        case Clock
        case Hardware
        case ForceFocus
        case RemoteControl
        
        var level: Int {
            switch self {
            case .onMusicPlaying, .onLogin, .onMusicChanging: return IslandTypeManager.StandardSizeLevel - 4
            case .gameMode: return IslandTypeManager.StandardSizeLevel - 3
            case .RemoteControl, .onNotification: return IslandTypeManager.StandardSizeLevel - 2
            case .onCharge, .onCopy: return IslandTypeManager.StandardSizeLevel - 1
            case .exten, .Drop, .Clock, .Hardware, .Music: return IslandTypeManager.StandardSizeLevel
            case .ForceFocus: return IslandTypeManager.StandardSizeLevel + 1
            case .onCountdown: return IslandTypeManager.StandardSizeLevel - 5
            case .hide: return IslandTypeManager.StandardSizeLevel - 6
            }
        }
    }
    
    static private let WindowSize:[IslandType:(width:CGFloat,height:CGFloat,downRadius:CGFloat,upRadius:CGFloat)] = [
        .hide:(width:0,height:0,downRadius:11,upRadius:6),
        .onCountdown:(width:156,height:1,downRadius:13,upRadius:8),
        .onNotification:(width:230,height:58,downRadius:19,upRadius:8),
        .onMusicPlaying:(width:70,height:2,downRadius:13,upRadius:8),
        .onMusicChanging:(width:70,height:20,downRadius:13,upRadius:8),
        .onLogin:(width:70,height:1,downRadius:13,upRadius:8),
        .onCharge:(width:210,height:1,downRadius:13,upRadius:8),
        .onCopy:(width:220,height:1,downRadius:13,upRadius:8),
        .RemoteControl:(width:210,height:1,downRadius:13,upRadius:8),
        .gameMode:(width:300,height:1,downRadius:13,upRadius:8),
        .exten:(width:410,height:168,downRadius:25,upRadius:20),
        .Music:(width:410,height:168,downRadius:25,upRadius:20),
        .Drop:(width:410,height:168,downRadius:25,upRadius:20),
        .Clock:(width:410,height:168,downRadius:25,upRadius:20),
        .Hardware:(width:410,height:168,downRadius:25,upRadius:20),
        .ForceFocus:(width:1470,height:960,downRadius:0,upRadius:0),
    ]
    
    struct outsideChangeInfo{
        var type:IslandType
        var animate:Bool
        var Enforce:Bool
    }
    
    @Published private(set) var NowType:IslandType = .hide
    @Published var isLock:Bool = false
    @Published var defaultWindowType:IslandType = .exten
    @Published var lastWindowType:IslandType = .exten
    @Published private(set) var isTypeChanging:Bool = false
    
    let outsideChangePublisher = PassthroughSubject<outsideChangeInfo, Never>()
    private var isPendingOutsideChange: Bool = false
    private var islandViewChangeQueue:[outsideChangeInfo] = []
    
    static var NotchHeight:CGFloat {
        if usesFloatingCapsule { return 32 }
        let screen = ScreenMonitor.getNowScreen()
        let safeAreaInsets = screen.safeAreaInsets
        return hasNotch ? safeAreaInsets.top : 32
    }
    
    static var Resize:CGFloat {
        return NotchHeight/32
    }

    static var hasNotch:Bool{
        let screen = ScreenMonitor.getNowScreen()
        let safeAreaInsets = screen.safeAreaInsets
        return safeAreaInsets.top > 0
    }

    // Hardware detection stays independent of the user-selected appearance.
    static var usesFloatingCapsule: Bool {
        IslandAppearance.isFloating(hasNotch: hasNotch)
    }

    static var hasObstructedCenter: Bool {
        hasNotch && !usesFloatingCapsule
    }

    // Floating capsules are available only on non-notched displays.
    static var windowTopInset: CGFloat {
        guard usesFloatingCapsule else { return 0 }
        return ScreenMonitor.getNowScreen().safeAreaInsets.top + CGFloat(InteractionPreferences.gap)
    }

    static let EdgeToTop:CGFloat = 0
    
    static func isIslandTypeToSmall(from:IslandType,to:IslandType) -> Bool{
        return from.level > to.level
    }
    
    static func isIslandTypeToBig(from:IslandType,to:IslandType) -> Bool{
        return from.level < to.level
    }
    
    static func getWindowSize(_ windowType:IslandType) -> CGSize {
        if usesFloatingCapsule { return IslandAppearance.floatingSize(for: windowType) }
        var w:CGFloat = self.WindowSize[windowType]?.width ?? 0
        var h:CGFloat = WindowSize[windowType]?.height ?? 0
        if(!hasNotch && windowType == .hide){h=1;w=ScreenMonitor.getNowScreen().frame.width}
        else if(!hasNotch && windowType != .hide){h += 32;w += 190}
        else {
            let screen = ScreenMonitor.getNowScreen()
            let safeAreaInsets = screen.safeAreaInsets
            w += Resize < 1 && windowType != .hide ? 190 : Resize*190
            h += safeAreaInsets.top
        }
        return CGSize(width: w, height: h)
    }

    
    func getNowWindowSize() -> CGSize {
        return IslandTypeManager.getWindowSize(NowType)
    }
    
    static func getWindowRadius(_ windowType:IslandType) -> (down:CGFloat, up:CGFloat) {
        if usesFloatingCapsule {
            let size = IslandAppearance.floatingSize(for: windowType)
            let expanded = windowType.level >= StandardSizeLevel
            return (down: min(size.height / 2, expanded ? 24 : 20),
                    up: expanded ? 20 : 8)
        }
        var down:CGFloat = WindowSize[windowType]?.downRadius ?? 0
        var up:CGFloat = WindowSize[windowType]?.upRadius ?? 0
        if(!hasNotch && windowType == .hide){down=1;up=0}
        else if(windowType == .hide){
            down *= Resize
            up *= Resize
        }
        return (down, up)
    }
    
    func getNowWindowRadius() -> (down:CGFloat, up:CGFloat) {
        return IslandTypeManager.getWindowRadius(NowType)
    }
    
    func OutsideChangeIslandType(to:IslandType,Animate:Bool = true ,EnforceChange:Bool = false){
        OutsideChangeIslandType(outsideChange: outsideChangeInfo(type: to, animate: Animate, Enforce: EnforceChange))
    }
    
    func OutsideChangeIslandType(outsideChange OusideChangeInfo: outsideChangeInfo, tofirst: Bool = false) {
        let enqueue = {
            self.islandViewChangeQueue.append(OusideChangeInfo)
            if !self.isPendingOutsideChange {
                self.isPendingOutsideChange = true
                // 合併同一幀內的多筆請求，於下一個 RunLoop 週期派發一次事件
                DispatchQueue.main.async {
                    guard var best = self.islandViewChangeQueue.first else {
                        self.isPendingOutsideChange = false
                        return
                    }
                    for item in self.islandViewChangeQueue.dropFirst() {
                        if item.type.level > best.type.level {
                            best = item
                        }
                    }
                    self.islandViewChangeQueue.removeAll(keepingCapacity: true)
                    self.isPendingOutsideChange = false
                    self.outsideChangePublisher.send(best)
                }
            }
        }
        if Thread.isMainThread {
            enqueue()
        } else {
            DispatchQueue.main.async(execute: enqueue)
        }
    }
    
    func setIslandViewChangeState(isChanging:Bool){
        isTypeChanging = isChanging
    }

    func getNowIslandType() -> IslandType {
        return NowType
    }
    
    func changeIslandType(_ type:IslandType){
        self.NowType = type
    }
    
    func checkNowIslandTypeIs(_ type:IslandType) -> Bool {
        return self.NowType == type
    }
    
    func refreshIsland(Animate:Bool = true){
        OutsideChangeIslandType(to: NowType,Animate: Animate, EnforceChange: true)
    }
    
    func changelastIslandType(_ typeOptional:IslandType?){
        guard let typeReal = typeOptional else{
            lastWindowType = lastWindowType.level >= IslandTypeManager.StandardSizeLevel ? lastWindowType : .exten
            return
        }
        
        if defaultWindowType == .hide, typeReal.level == IslandTypeManager.StandardSizeLevel,
           typeReal != lastWindowType {
            lastWindowType = typeReal
            UserDefaults.standard.set(typeReal.rawValue, forKey: "lastWindowType")
        }
    }
}

