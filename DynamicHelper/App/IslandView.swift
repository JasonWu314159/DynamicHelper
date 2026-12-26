//
//  IslandView.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/4/13.
//

import SwiftUI
import AppKit

struct IslandView: View {
    @ObservedObject var island = IslandTypeManager.shared
    @ObservedObject private var musicMonitor = MusicPlaybackMonitor.shared
    @ObservedObject private var frontAppMonitor = FrontAppMonitor.shared
    @State private var dummyState = false
    @State private var isPlayingGame: Bool = false
    @State private var isPlayingMusic: Bool = false
    @ObservedObject var hoverState: HoverState
    var appDelegate: AppDelegate
    @State private var windowWidth: CGFloat = 0
    @State private var windowHeight: CGFloat = 0
    @State private var windowUpRadius: CGFloat = 0
    @State private var windowDownRadius: CGFloat = 0
    
    @State private var windowPosX: CGFloat = 0
    @State private var windowPosY: CGFloat = 0

    @State private var mousePosition: CGPoint = CGPoint()
    
    @State private var idleKeepAliveTimer: Timer? = nil
    @State private var resizeCompletionWorkItem: DispatchWorkItem? = nil
    @State private var dragPollWorkItem: DispatchWorkItem? = nil
    @State private var pendingTargetType: IslandTypeManager.IslandType? = nil
    @State private var isContextMenuOpen: Bool = false
    @State private var menuCloseCheckWorkItem: DispatchWorkItem? = nil
    

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                let effectiveShadowHidden = (pendingTargetType ?? island.getNowIslandType()) == .hide
                RoundedRectangle(cornerRadius: windowDownRadius)
                    .fill(Color.black.opacity(effectiveShadowHidden ? 0.3 : 0.7))
                    .blur(radius: windowUpRadius/2) // 模糊模擬陰影散射
                    .frame(width: max(0, windowWidth - windowUpRadius * 2), height: windowHeight + windowUpRadius)
                    .offset(y: -windowUpRadius / 2)
                
                HStack {
                    HStack{
                        switch island.getNowIslandType() {
                        case .hide:
                            EmptyView()
                        case .onLogin:
                            LoginAnimation()
                        case .onMusicPlaying,.onMusicChanging:
                            MusicPlaying()
                        case .exten:
                            VStack{
                                MenuView(appDelegate: appDelegate).id(island.NowType)
                                HStack{
                                    MusicView()
                                    VStack{
#if DEBUG
                                        Spacer()
                                        Text("In Debug mode\nLaunch by Xcode")
                                            .foregroundStyle(.white)
#endif
                                        Spacer()
                                        CopyBookScroller()
                                    }
                                    ClockView()
                                }.frame(maxHeight:.infinity)
                            }.padding(.vertical,5)
                        case .Music:
                            VStack{
                                MenuView(appDelegate: appDelegate).id(island.NowType)
                                MusicView()
                            }.padding(.vertical,5)
                        case .onCharge:
                            VStack{
                                InputAnimation()
                                Spacer(minLength: 0)
                            }.padding(.leading,10)
                            Spacer()
                            VStack{
                                BatteryView()
                                Spacer(minLength: 0)
                            }
                        case .gameMode:
                            VStack{
                                HStack(spacing:0){
                                    GameModeHardwareInfoView()
                                    BatteryView()
                                }
                                Spacer(minLength: 0)
                            }
                        case .Drop:
                            VStack{
                                MenuView(appDelegate: appDelegate)
                                HStack(spacing:0){
                                    AirDropArea().padding(.leading)
                                    DroppableIslandView().padding(.trailing)
                                }.frame(maxHeight:.infinity)
                            }.padding(.vertical,5)
                        case .Clock:
                            VStack{
                                MenuView(appDelegate: appDelegate)
                                HStack{
                                    ClockView()
                                    Spacer()
                                }.padding(.horizontal).frame(maxHeight:.infinity)
                            }.padding(.vertical,5)
                        case .Hardware:
                            VStack(spacing:0){
                                MenuView(appDelegate: appDelegate)
                                HardWareDetailView().frame(maxHeight:.infinity)
                            }.padding(.vertical,5)
                            .frame(maxHeight: .infinity, alignment: .top)

                        case .RemoteControl:
                            RemoteControlHint()
                        default:
                            EmptyView()
                            
                        }
                        
                    }.id(island.NowType)
                }
                .padding(.horizontal, windowUpRadius)
                .frame(width: windowWidth, height: windowHeight+IslandTypeManager.EdgeToTop)
                .background(.black)
                .clipShape(TopRounded(Radius: (down:windowDownRadius, up:windowUpRadius)))
                .onAppear(){
                    island.refreshIsland()
                    startIdleKeepAlive()
                    evaluateBackgroundModes()
                }
                .onDisappear {
                    idleKeepAliveTimer?.invalidate()
                    idleKeepAliveTimer = nil
                    resizeCompletionWorkItem?.cancel()
                    resizeCompletionWorkItem = nil
                    dragPollWorkItem?.cancel()
                    dragPollWorkItem = nil
                    menuCloseCheckWorkItem?.cancel()
                    menuCloseCheckWorkItem = nil
                    pendingTargetType = nil
                }
                .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
                    menuCloseCheckWorkItem?.cancel()
                    menuCloseCheckWorkItem = nil
                    isContextMenuOpen = true
                }
                .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
                    isContextMenuOpen = false
                    menuCloseCheckWorkItem?.cancel()
                    let work = DispatchWorkItem {
                        guard !isContextMenuOpen, !island.isLock, !hoverState.isDragger else { return }
                        onHoverEvent(nil)
                    }
                    menuCloseCheckWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
                }
                .onChange(of: frontAppMonitor.isFrontAppGame) { _, _ in
                    evaluateBackgroundModes()
                }
                .onChange(of: musicMonitor.isPlaying) { _, _ in
                    evaluateBackgroundModes()
                }
                .onChange(of: island.isTypeChanging) { _, changing in
                    if !changing {
                        evaluateBackgroundModes()
                    }
                }
                .onChange(of: hoverState.isDragger) {
                    getMousePosition()
                    if hoverState.isDragger{
                        onDraggerEvent(hoverState.isDragger)
                    }
                }
                .onChange(of: island.outsideChange) {_,newValue in
                    DispatchQueue.main.async{
                        if(newValue != nil){
                            refreshWindowSize(isAnimated:island.ousideChangeWithAnimate)
                        }
                    }
                }
                .onHover { hovering in
                    if(hoverState.isDragger){return}
                    if((island.isLock || isContextMenuOpen) && !hovering){return}
                    onHoverEvent(hovering)
                    hoverState.isHovering = hovering
                }
                .onDrop(of: [.item], isTargeted: $hoverState.isDragger) { providers in
                    // 實際 drop 時會觸發這裡
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5)
                    {
                        withAnimation(.easeInOut(duration: 0.3)){
                            ViewSpace.AirDrop.isHovering = false
                            ViewSpace.FileDrop.isHovering = false
                        }
                    }
                    return fileStorage.handleDrop(providers: providers, airDropViewSpace: ViewSpace.AirDrop)
                }
            }
            .position(x: windowPosX,y: windowPosY)
        }
    }
    
    func getMousePosition() {
        dragPollWorkItem?.cancel()
        dragPollWorkItem = nil
        mousePosition = getMousePoint()
        ViewSpace.AirDrop.checkHovering(mousePosition)
        ViewSpace.FileDrop.checkHovering(mousePosition)
        if hoverState.isDragger {
            let work = DispatchWorkItem {
                getMousePosition()
            }
            dragPollWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
        }
    }
    
    private func resolveEffectiveType(_ rawType: IslandTypeManager.IslandType) -> IslandTypeManager.IslandType {
        var resolved = rawType
        isPlayingGame = frontAppMonitor.isFrontAppGame
        isPlayingMusic = musicMonitor.isPlaying
        if resolved == .hide && isPlayingGame { resolved = .gameMode }
        if resolved == .hide && isPlayingMusic { resolved = .onMusicPlaying }
        return resolved
    }
    
    func refreshWindowSize(isAnimated: Bool = true) {
        if !island.ShouldRefreshIsland() { island.resetOutsideChange(); return }
        
        let rawType = island.outsideChange ?? .hide
        let type = resolveEffectiveType(rawType)
        let effectiveCurrentType = pendingTargetType ?? island.getNowIslandType()
        
        // 避免目標狀態與目前（或正在切換中的目標）完全相同時重複縮放視窗造成畫面裁切
        if !island.ousideEnforceChange && type == effectiveCurrentType {
            island.resetOutsideChange()
            return
        }
        
        resizeCompletionWorkItem?.cancel()
        resizeCompletionWorkItem = nil
        island.setIslandViewChangeState(isChanging: true)
        
        let hasnotch = IslandTypeManager.hasNotch
        let LastTypeSize = IslandTypeManager.getWindowSize(effectiveCurrentType)
        let NewTypeSize = IslandTypeManager.getWindowSize(type)
        let NewTypeRadius = IslandTypeManager.getWindowRadius(type)
        if !hasnotch && effectiveCurrentType == .hide { windowWidth = 190; windowHeight = 1 }
        
        let isToSmall = IslandTypeManager.isIslandTypeToSmall(from: effectiveCurrentType, to: type)
        let isToBig = IslandTypeManager.isIslandTypeToBig(from: effectiveCurrentType, to: type)
        let animateTime: CGFloat = isAnimated ? 0.5 : 0
        
        // 確保外層 NSWindow 畫布在整個動畫期間始終大於目前與目標尺寸，避免收合時被裁切成方形
        let maxW = max(max(LastTypeSize.width, windowWidth), NewTypeSize.width)
        let maxH = max(max(LastTypeSize.height, windowHeight), NewTypeSize.height)
        let canvasSize = CGSize(width: maxW * 1.5, height: maxH * 1.5)
        appDelegate.update(size: canvasSize)
        var noAnimTx = Transaction()
        noAnimTx.disablesAnimations = true
        withTransaction(noAnimTx) {
            windowPosX = canvasSize.width / 2
        }
        
        withAnimation(.spring(response: animateTime, dampingFraction: isToBig ? 0.5 : 0.75)) {
            if !hasnotch && type == .hide { windowWidth = 10 }
            else { windowWidth = NewTypeSize.width }
            windowHeight = NewTypeSize.height
            windowUpRadius = NewTypeRadius.up
            windowDownRadius = NewTypeRadius.down
            windowPosY = windowHeight / 2 + windowUpRadius / 2
        }
        
        pendingTargetType = type
        
        if isToSmall && isAnimated {
            // 收合過程先快速淡出展開內容並維持純黑圓角平滑縮小，等收合完成再淡入音樂/遊戲等精簡畫面
            withAnimation(.easeOut(duration: 0.12)) {
                island.changeIslandType(.hide)
            }
        } else {
            if isToSmall || isToBig {
                island.changeIslandType(.hide)
            }
            withAnimation(.easeInOut(duration: animateTime)) {
                island.changeIslandType(type)
            }
        }
        
        island.changelastIslandType(type)
        island.resetOutsideChange()
        
        let settleDelay = isAnimated ? animateTime * (isToBig ? 1.5 : 1.05) : 0
        let completionWork = DispatchWorkItem {
            let finalType = pendingTargetType ?? island.getNowIslandType()
            let finalSize = IslandTypeManager.getWindowSize(finalType)
            appDelegate.update(type: finalType)
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                windowPosX = finalSize.width / 2
                windowWidth = finalSize.width
            }
            if isToSmall && isAnimated && finalType != .hide {
                withAnimation(.easeInOut(duration: 0.2)) {
                    island.changeIslandType(finalType)
                }
            }
            pendingTargetType = nil
            island.setIslandViewChangeState(isChanging: false)
        }
        resizeCompletionWorkItem = completionWork
        if settleDelay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + settleDelay, execute: completionWork)
        } else {
            completionWork.perform()
        }
    }
    
    func onHoverEvent(_ hovering: Bool? = nil) {
        let mouseLocation = NSEvent.mouseLocation
        let screen = ScreenMonitor.getNowScreen()
        let localPoint = CGPoint(
            x: mouseLocation.x - screen.frame.origin.x - screen.frame.width / 2 + windowWidth / 2,
            y: screen.frame.height - mouseLocation.y + screen.frame.origin.y
        )
        let WindowRect = NSRect(
            origin: NSPoint(x: -1, y: -1),
            size: CGSize(width: windowWidth, height: windowHeight + 1)
        )
        let h = WindowRect.contains(localPoint)
        let effectiveCurrentType = pendingTargetType ?? island.getNowIslandType()
        var targetType = effectiveCurrentType
        if effectiveCurrentType.level < IslandTypeManager.StandardSizeLevel {
            if h {
                targetType = island.lastWindowType
            }
        } else if !h {
            targetType = .hide
        }
        if targetType != effectiveCurrentType {
            island.OutsideChangeIslandType(to: targetType)
        }
    }
    
    func onDraggerEvent(_ hovering:Bool? = nil){
        let WindowRect = NSRect(
            origin: NSPoint(x: -1,y: -1),
            size: CGSize(width: windowWidth, height: windowHeight)
        )        
        let h = WindowRect.contains(getMousePoint())
        island.OutsideChangeIslandType(to: h ? .Drop : .hide)
    }
    
    func startIdleKeepAlive() {
        idleKeepAliveTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { _ in
            dummyState.toggle() // 這樣 SwiftUI 會 refresh 並避免 App Nap
        }
        timer.tolerance = 60
        idleKeepAliveTimer = timer
    }
    
    private func evaluateBackgroundModes() {
        if island.isTypeChanging { return }
        MonitorIsPlayingGame()
        MonitorIsMusicPlaying()
    }
    
    func MonitorIsPlayingGame() {
        isPlayingGame = frontAppMonitor.isFrontAppGame
        if !isPlayingGame && island.checkNowIslandTypeIs(.gameMode) {
            island.OutsideChangeIslandType(to: .hide, EnforceChange: true)
        }
        if island.getNowIslandType().level < IslandTypeManager.IslandType.gameMode.level && isPlayingGame {
            island.OutsideChangeIslandType(to: .gameMode, EnforceChange: true)
        }
    }
    
    func MonitorIsMusicPlaying() {
        isPlayingMusic = musicMonitor.isPlaying
        if isPlayingMusic && island.getNowIslandType().level < IslandTypeManager.IslandType.onMusicPlaying.level {
            island.OutsideChangeIslandType(to: .onMusicPlaying, EnforceChange: true)
        }
    }
    
}


struct TopRounded: Shape {
    var Radius: (down:CGFloat, up:CGFloat) = (11,6)
    let up = IslandTypeManager.EdgeToTop
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY+up))
        
        path.addQuadCurve(to: CGPoint(x: rect.maxX - Radius.up, y: rect.minY+Radius.up+up),control: CGPoint(x: rect.maxX - Radius.up, y: rect.minY+up))
        
        path.addLine(to: CGPoint(x: rect.maxX - Radius.up, y: rect.maxY-Radius.down))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - Radius.up-Radius.down, y: rect.maxY),
                          control: CGPoint(x: rect.maxX-Radius.up, y: rect.maxY))
        
        path.addLine(to: CGPoint(x: rect.minX+Radius.up+Radius.down, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX + Radius.up, y: rect.maxY-Radius.down),
                          control: CGPoint(x: rect.minX+Radius.up, y: rect.maxY))
        
        path.addLine(to: CGPoint(x: rect.minX + Radius.up, y: rect.minY+Radius.up))
        
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY+up),
                          control: CGPoint(x: rect.minX+Radius.up, y: rect.minY+up))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        
        path.closeSubpath()
        return path
    }
}

extension TopRounded: Animatable {
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(Radius.down, Radius.up) }
        set { Radius.down = newValue.first; Radius.up = newValue.second }
    }
}
