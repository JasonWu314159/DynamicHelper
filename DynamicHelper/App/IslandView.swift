//
//  IslandView.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/4/13.
//

import SwiftUI
import AppKit
import Combine

struct IslandView: View {
    @ObservedObject var island = IslandTypeManager.shared
    @ObservedObject private var musicMonitor = MusicPlaybackMonitor.shared
    @ObservedObject private var frontAppMonitor = FrontAppMonitor.shared
    @AppStorage(InteractionPreferences.musicCompact) private var musicCompact = true
    @AppStorage(InteractionPreferences.gameCompact) private var gameCompact = true
    @AppStorage(InteractionPreferences.countdownCompact) private var countdownCompact = true
    private let countdown = ClockCountdownStore.shared
    private let notifications = IslandNotificationMonitor.shared
    @State private var notificationPreview: IslandNotification?
    @State private var notificationQueue = IslandNotificationQueue()
    @State private var notificationDismissWork: DispatchWorkItem?
    @State private var dummyState = false
    @ObservedObject var hoverState: HoverState
    var appDelegate: AppDelegate
    @State private var windowWidth: CGFloat = 0
    @State private var windowHeight: CGFloat = 0
    @State private var windowUpRadius: CGFloat = 0
    @State private var windowDownRadius: CGFloat = 0
    
    @State private var windowPosX: CGFloat = 0
    @State private var windowPosY: CGFloat = 0

    @State private var resizeCompletionWorkItem: DispatchWorkItem? = nil
    @State private var dragPollWorkItem: DispatchWorkItem? = nil
    @State private var dragPollStartUptime: TimeInterval = 0
    @State private var pendingTargetType: IslandTypeManager.IslandType? = nil
    @State private var isContextMenuOpen: Bool = false
    @State private var menuCloseCheckWorkItem: DispatchWorkItem? = nil
    

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                let effectiveShadowHidden = (pendingTargetType ?? island.getNowIslandType()) == .hide
                let floating = IslandTypeManager.usesFloatingCapsule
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
                        case .onCountdown:
                            ClockCountdownCompactView()
                        case .onNotification:
                            ZStack {
                                if let notificationPreview {
                                    IslandNotificationView(notification: notificationPreview)
                                        .id(notificationPreview.id)
                                        .transition(.opacity)
                                }
                            }
                            .animation(.easeInOut(duration: 0.18), value: notificationPreview?.id)
                        case .onLogin:
                            LoginAnimation()
                        case .onMusicPlaying,.onMusicChanging:
                            MusicPlaying()
                        case .exten:
                            VStack{
                                MenuView(appDelegate: appDelegate).id(island.NowType)
                                HStack{
                                    MusicView()
                                    VStack(spacing: 6) {
                                        SmartAssistantCard()
                                        CopyBookScroller()
                                    }
                                    .frame(maxHeight: .infinity, alignment: .bottom)
                                    .padding(.top, -4)
                                    .padding(.bottom, 8)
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
                        case .onCopy:
                            CopyToastView()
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
                                ClockDashboardView()
                                    .frame(maxHeight: .infinity)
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
                .clipShape(IslandSurfaceShape(downRadius: windowDownRadius, upRadius: windowUpRadius,
                                              floating: floating))
                .onAppear(){
                    island.refreshIsland()
                    evaluateBackgroundModes()
                    notifications.start()
                }
                .onReceive(notifications.events) { batch in
                    enqueueNotifications(batch)
                }
                .onReceive(notifications.appFilterChanged) { _ in
                    applyNotificationAppFilter()
                }
                .onReceive(notifications.playbackSettingsChanged) { _ in
                    configureNotificationQueue()
                    advanceNotificationQueue()
                }
                .onReceive(notifications.clearQueueRequested) { _ in
                    notificationQueue.clear()
                }
                .onDisappear {
                    notificationQueue.clear()
                    notificationDismissWork?.cancel()
                    notificationDismissWork = nil
                    notificationPreview = nil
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
                        advanceNotificationQueue()
                    }
                    menuCloseCheckWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
                }
                .onChange(of: musicCompact) { _, _ in evaluateBackgroundModes() }
                .onChange(of: gameCompact) { _, _ in evaluateBackgroundModes() }
                .onChange(of: countdownCompact) { _, _ in evaluateBackgroundModes() }
                .onChange(of: frontAppMonitor.isFrontAppGame) { _, _ in
                    evaluateBackgroundModes()
                    advanceNotificationQueue()
                }
                .onChange(of: musicMonitor.isPlaying) { _, _ in
                    evaluateBackgroundModes()
                    advanceNotificationQueue()
                }
                .onReceive(countdown.$phase.removeDuplicates().receive(on: DispatchQueue.main)) { _ in
                    evaluateBackgroundModes()
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                    countdown.reconcileDeadline()
                }
                .onChange(of: island.isTypeChanging) { _, changing in
                    if !changing {
                        evaluateBackgroundModes()
                        advanceNotificationQueue()
                    }
                }
                .onChange(of: island.isLock) { _, locked in
                    if !locked { advanceNotificationQueue() }
                }
                .onChange(of: hoverState.isDragger) {
                    if hoverState.isDragger {
                        dragPollStartUptime = ProcessInfo.processInfo.systemUptime
                        getMousePosition()
                        onDraggerEvent(hoverState.isDragger)
                    } else {
                        dragPollWorkItem?.cancel()
                        dragPollWorkItem = nil
                        advanceNotificationQueue()
                    }
                }
                .onReceive(island.outsideChangePublisher) { change in
                    refreshWindowSize(change)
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
        
        // Safety guard: if an external drag was aborted (e.g. Esc / Space switch) and SwiftUI left isDragger stuck true,
        // release it once mouse button is no longer held or after 15s so the 20Hz loop can never spin forever.
        let elapsed = ProcessInfo.processInfo.systemUptime - dragPollStartUptime
        if hoverState.isDragger && ((NSEvent.pressedMouseButtons == 0 && elapsed > 0.35) || elapsed > 15.0) {
            hoverState.isDragger = false
            ViewSpace.AirDrop.isHovering = false
            ViewSpace.FileDrop.isHovering = false
            onHoverEvent(nil)
            return
        }
        
        let currentPoint = getMousePoint()
        ViewSpace.AirDrop.checkHovering(currentPoint)
        ViewSpace.FileDrop.checkHovering(currentPoint)
        if hoverState.isDragger {
            let work = DispatchWorkItem {
                getMousePosition()
            }
            dragPollWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
        }
    }
    
    private func resolveEffectiveType(_ rawType: IslandTypeManager.IslandType) -> IslandTypeManager.IslandType {
        var resolved = rawType == .onCountdown ? .hide : rawType
        if !musicCompact && (resolved == .onMusicPlaying || resolved == .onMusicChanging) { resolved = .hide }
        if !gameCompact && resolved == .gameMode { resolved = .hide }
        if resolved == .hide && RemoteInputInterceptor.shared.isControling { resolved = .RemoteControl }
        if resolved == .hide && gameCompact && frontAppMonitor.isFrontAppGame { resolved = .gameMode }
        if resolved == .hide && musicCompact && musicMonitor.isPlaying { resolved = .onMusicPlaying }
        if resolved == .hide && countdownCompact && countdown.isRunning { resolved = .onCountdown }
        return resolved
    }
    
    private func enqueueNotifications(_ batch: [IslandNotification]?) {
        guard let batch else {
            notificationQueue.clear()
            notificationDismissWork?.cancel()
            notificationDismissWork = nil
            notificationPreview = nil
            if (pendingTargetType ?? island.getNowIslandType()) == .onNotification {
                refreshWindowSize(.init(type: .hide, animate: true, Enforce: false))
            }
            return
        }
        configureNotificationQueue()
        notificationQueue.enqueue(batch.filter { $0.id != notificationPreview?.id && notifications.allows($0) }.map { notifications.sanitized($0) })
        advanceNotificationQueue()
    }

    private func configureNotificationQueue() {
        notificationQueue.configure(capacity: IslandNotificationPreferences.capacity, maximumAge: IslandNotificationPreferences.maximumAge)
    }

    private func applyNotificationAppFilter() {
        notificationQueue.remove { !notifications.allows($0) }
        notificationQueue.transform { notifications.sanitized($0) }
        guard let current = notificationPreview else { return }
        if notifications.allows(current) {
            notificationPreview = notifications.sanitized(current)
            return
        }
        notificationDismissWork?.cancel()
        notificationDismissWork = nil
        notificationPreview = nil
        if !advanceNotificationQueue(),
           (pendingTargetType ?? island.getNowIslandType()) == .onNotification {
            refreshWindowSize(.init(type: .hide, animate: true, Enforce: false))
        }
    }

    // Called when a batch arrives, a toast finishes, or a higher-priority
    // panel relinquishes the island. A blocked queue waits without polling.
    @discardableResult
    private func advanceNotificationQueue() -> Bool {
        configureNotificationQueue()
        notificationQueue.remove { !notifications.allows($0) }
        let current = pendingTargetType ?? island.getNowIslandType()
        guard notificationPreview == nil, !island.isTypeChanging,
              !island.isLock, !hoverState.isDragger, !isContextMenuOpen,
              !RemoteInputInterceptor.shared.isControling,
              IslandNotificationPreferences.allowsPlayback(music: musicMonitor.isPlaying, game: frontAppMonitor.isFrontAppGame),
              [.hide, .onCountdown, .onMusicPlaying, .onMusicChanging, .gameMode, .onNotification].contains(current),
              let notification = notificationQueue.dequeue() else { return false }

        notificationPreview = notifications.sanitized(notification)
        if current != .onNotification {
            refreshWindowSize(.init(type: .onNotification, animate: true, Enforce: false))
        }
        let duration = UserDefaults.standard.integer(forKey: IslandNotificationMonitor.durationKey)
        let delay = [3, 4, 5, 7, 10].contains(duration) ? duration : 4
        let work = DispatchWorkItem {
            guard notificationPreview?.id == notification.id else { return }
            notificationDismissWork = nil
            notificationPreview = nil
            // Keep the island expanded while queued items crossfade.
            if !advanceNotificationQueue(),
               (pendingTargetType ?? island.getNowIslandType()) == .onNotification {
                refreshWindowSize(.init(type: .hide, animate: true, Enforce: false))
            }
        }
        notificationDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(delay), execute: work)
        return true
    }

    func refreshWindowSize(_ change: IslandTypeManager.outsideChangeInfo) {
        let type = resolveEffectiveType(change.type)
        let effectiveCurrentType = pendingTargetType ?? island.getNowIslandType()
        if effectiveCurrentType == .onNotification && type != .onNotification {
            // Background music/countdown events must not cancel a visible toast.
            if change.type != .hide && type.level < IslandTypeManager.IslandType.onNotification.level { return }
            notificationDismissWork?.cancel()
            notificationDismissWork = nil
            notificationPreview = nil
        }
        
        // 避免目標狀態與目前（或正在切換中的目標）完全相同時重複縮放視窗造成畫面裁切
        if !change.Enforce && type == effectiveCurrentType {
            return
        }
        
        let isAnimated = change.animate && InteractionPreferences.animationSeconds > 0
        
        resizeCompletionWorkItem?.cancel()
        resizeCompletionWorkItem = nil
        island.setIslandViewChangeState(isChanging: true)
        
        let hasnotch = IslandTypeManager.hasNotch
        let LastTypeSize = IslandTypeManager.getWindowSize(effectiveCurrentType)
        let NewTypeSize = IslandTypeManager.getWindowSize(type)
        let NewTypeRadius = IslandTypeManager.getWindowRadius(type)
        let floating = IslandTypeManager.usesFloatingCapsule
        if !floating && !hasnotch && effectiveCurrentType == .hide { windowWidth = 190; windowHeight = 1 }
        
        let isToSmall = IslandTypeManager.isIslandTypeToSmall(from: effectiveCurrentType, to: type)
        let isToBig = IslandTypeManager.isIslandTypeToBig(from: effectiveCurrentType, to: type)
        let animateTime = isAnimated ? InteractionPreferences.animationSeconds : 0
        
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
        
        withAnimation(isAnimated ? .spring(response: animateTime, dampingFraction: isToBig ? 0.5 : 0.75) : nil) {
            if !floating && !hasnotch && type == .hide { windowWidth = 10 }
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
            withAnimation(isAnimated ? .easeInOut(duration: animateTime) : nil) {
                island.changeIslandType(type)
            }
        }
        
        island.changelastIslandType(type)
        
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
                windowHeight = finalSize.height
                let radius = IslandTypeManager.getWindowRadius(finalType)
                windowUpRadius = radius.up
                windowDownRadius = radius.down
                windowPosY = finalSize.height / 2 + radius.up / 2
            }
            if isToSmall && isAnimated && finalType != .hide {
                withAnimation(.easeInOut(duration: 0.2)) {
                    island.changeIslandType(finalType)
                }
            }
            pendingTargetType = nil
            island.setIslandViewChangeState(isChanging: false)
            // Also handle non-animated transitions whose state changes may
            // be coalesced by SwiftUI before the onChange handler runs.
            DispatchQueue.main.async {
                evaluateBackgroundModes()
                advanceNotificationQueue()
            }
        }
        resizeCompletionWorkItem = completionWork
        if settleDelay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + settleDelay, execute: completionWork)
        } else {
            completionWork.perform()
        }
    }
    
    func onHoverEvent(_ hovering: Bool? = nil) {
        let localPoint = pointerInIsland()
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
    
    private func pointerInIsland() -> CGPoint {
        let mouse = NSEvent.mouseLocation
        let screen = ScreenMonitor.getNowScreen()
        let top = IslandTypeManager.usesFloatingCapsule
            ? IslandTypeManager.windowTopInset + windowUpRadius / 2 : 0
        return CGPoint(x: mouse.x - screen.frame.midX + windowWidth / 2,
                       y: screen.frame.maxY - mouse.y - top)
    }

    func onDraggerEvent(_ hovering:Bool? = nil){
        let WindowRect = NSRect(
            origin: NSPoint(x: -1,y: -1),
            size: CGSize(width: windowWidth, height: windowHeight)
        )        
        let h = WindowRect.contains(pointerInIsland())
        island.OutsideChangeIslandType(to: h ? .Drop : .hide)
    }
    
    private func evaluateBackgroundModes() {
        if island.isTypeChanging { return }
        let current = island.getNowIslandType()
        if (!musicCompact && (current == .onMusicPlaying || current == .onMusicChanging)) ||
            (!gameCompact && current == .gameMode) ||
            (!countdownCompact && current == .onCountdown) {
            island.OutsideChangeIslandType(to: .hide, EnforceChange: true)
            return
        }
        MonitorIsPlayingGame()
        MonitorIsMusicPlaying()
        MonitorCountdown()
    }

    // Only transition between ordinary hidden and countdown modes here.
    // Higher-priority modes keep their existing lifetimes and return through .hide.
    private func MonitorCountdown() {
        let current = island.getNowIslandType()
        if current == .hide && countdownCompact && countdown.isRunning {
            island.OutsideChangeIslandType(to: .hide)
        } else if current == .onCountdown && !countdown.isRunning {
            island.OutsideChangeIslandType(to: .hide)
        }
    }
    
    func MonitorIsPlayingGame() {
        let playingGame = gameCompact && frontAppMonitor.isFrontAppGame
        if !playingGame && island.checkNowIslandTypeIs(.gameMode) {
            island.OutsideChangeIslandType(to: .hide, EnforceChange: true)
        }
        if island.getNowIslandType().level < IslandTypeManager.IslandType.gameMode.level && playingGame {
            island.OutsideChangeIslandType(to: .gameMode, EnforceChange: true)
        }
    }
    
    func MonitorIsMusicPlaying() {
        if musicCompact && musicMonitor.isPlaying && island.getNowIslandType().level < IslandTypeManager.IslandType.onMusicPlaying.level {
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
