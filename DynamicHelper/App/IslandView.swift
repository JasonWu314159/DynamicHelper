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
    @ObservedObject private var shelfDrag = ShelfDragSession.shared
    @State private var deferredShelfChange: IslandTypeManager.outsideChangeInfo?
    @ObservedObject private var musicMonitor = MusicPlaybackMonitor.shared
    @ObservedObject private var frontAppMonitor = FrontAppMonitor.shared
    @ObservedObject private var agentActivity = AgentActivityMonitor.shared
    @AppStorage(InteractionPreferences.activityPriority) private var activityPriority = CompactActivityKind.defaultOrderString
    @State private var musicRecentlyPaused = false
    @State private var musicPauseWork: DispatchWorkItem?
    @AppStorage(InteractionPreferences.musicCompact) private var musicCompact = true
    @AppStorage(InteractionPreferences.gameCompact) private var gameCompact = true
    @AppStorage(InteractionPreferences.countdownCompact) private var countdownCompact = true
    @AppStorage(InteractionPreferences.agentCompact) private var agentCompact = true
    private let countdown = ClockCountdownStore.shared
    private let notifications = IslandNotificationMonitor.shared
    @State private var notificationPreview: IslandNotification?
    @State private var notificationFadingOut = false
    @State private var notificationHoveredID: String?
    @State private var notificationReturnType: IslandTypeManager.IslandType?
    @State private var systemAdjustmentPreview: SystemAdjustmentSnapshot?
    @State private var headphonePreview: HeadphoneConnection?
    @State private var notificationQueue = IslandNotificationQueue()
    @State private var notificationDismissWork: DispatchWorkItem?
    @State private var pendingCompactHints: [IslandTypeManager.CompactHint] = []
    @State private var activeCompactHint: IslandTypeManager.IslandType?
    @State private var compactHintDismissWork: DispatchWorkItem?
    @State private var compactHintToken = UUID()
    @State private var activeCompactHintDuration: TimeInterval = 0
    @State private var dummyState = false
    @ObservedObject var hoverState: HoverState
    var appDelegate: AppDelegate
    @State private var windowWidth: CGFloat = 0
    @State private var windowHeight: CGFloat = 0
    @State private var windowUpRadius: CGFloat = 0
    @State private var windowDownRadius: CGFloat = 0
    
    @State private var windowPosX: CGFloat = 0
    @State private var windowPosY: CGFloat = 0
    @State private var windowCenterOffset: CGFloat = 0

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
                        case .compactActivities:
                            persistentHeader(.compactActivities) {
                                CompactActivitiesView(layout: island.compactLayout)
                            }
                        case .onCountdown:
                            ClockCountdownCompactView()
                        case .onAgentActivity:
                            persistentHeader(.onAgentActivity) {
                                AgentActivityView(detail: .full, standaloneGeometry: island.agentActivityGeometry)
                            }
                        case .onNotification:
                            notificationContent
                        case .onSystemAdjustment:
                            if let systemAdjustmentPreview {
                                SystemAdjustmentView(snapshot: systemAdjustmentPreview)
                            }
                        case .onHeadphones:
                            if let headphonePreview {
                                HeadphoneConnectionView(connection: headphonePreview)
                                    .id(headphonePreview.id)
                            }
                        case .onLogin:
                            LoginAnimation()
                        case .onMusicPlaying:
                            persistentHeader(.onMusicPlaying) { MusicPlaying() }
                        case .onMusicChanging:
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
                    enqueueCountdownCompletions(countdown.pendingCompletions)
                    HeadphoneConnectionMonitor.shared.start()
                    AgendaReminderCoordinator.shared.start()
                }
                .onReceive(island.compactHintPublisher) { hint in
                    enqueueCompactHint(hint)
                }
                .onReceive(AgendaReminderCoordinator.shared.notifications) { batch in
                    enqueueNotifications(batch)
                }
                .onReceive(notifications.events) { batch in
                    enqueueNotifications(batch)
                }
                .onReceive(agentActivity.$pendingNotifications.receive(on: DispatchQueue.main)) { _ in
                    let requests = agentActivity.takeNotifications()
                    guard !requests.isEmpty else { return }
                    enqueueNotifications(requests.map { request in
                        IslandNotification(id: "agent-notification-" + request.id.uuidString,
                            appIdentifier: "com.jason.DynamicHelper.agent",
                            title: request.title, body: request.message, date: request.recordedAt,
                            sourceDisplayName: request.source)
                    })
                }
                .onReceive(countdown.$pendingCompletions.receive(on: DispatchQueue.main)) { completions in
                    enqueueCountdownCompletions(completions)
                }
                .onReceive(notifications.appFilterChanged) { _ in
                    applyNotificationAppFilter()
                }
                .onReceive(notifications.playbackSettingsChanged) { _ in
                    configureNotificationQueue()
                    advanceCompactHints()
                }
                .onReceive(notifications.clearQueueRequested) { _ in
                    notifications.didDiscard(notificationQueue.clear(keepingAcknowledgements: true))
                }
                .onChange(of: notificationPreview) { previous, current in
                    island.isNotificationAwaitingAcknowledgement = current?.requiresAcknowledgement == true
                    if let previous, previous.id != current?.id {
                        notifications.didEndPresentation(id: previous.id)
                    }
                }
                .onDisappear {
                    island.isNotificationAwaitingAcknowledgement = false
                    notifications.didEndPresentation()
                    HeadphoneConnectionMonitor.shared.stop()
                    AgendaReminderCoordinator.shared.stop()
                    headphonePreview = nil
                    notificationQueue.clear()
                    notificationDismissWork?.cancel()
                    notificationDismissWork = nil
                    notificationPreview = nil
                    notificationFadingOut = false
                    notificationHoveredID = nil
                    notificationReturnType = nil
                    pendingCompactHints.removeAll()
                    cancelCompactHint()
                    island.setTrackBannerVisible(false)
                    resizeCompletionWorkItem?.cancel()
                    resizeCompletionWorkItem = nil
                    dragPollWorkItem?.cancel()
                    dragPollWorkItem = nil
                    menuCloseCheckWorkItem?.cancel()
                    menuCloseCheckWorkItem = nil
                    pendingTargetType = nil
                    musicPauseWork?.cancel()
                    musicPauseWork = nil
                    musicRecentlyPaused = false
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
                        advanceCompactHints()
                    }
                    menuCloseCheckWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
                }
                .onChange(of: musicCompact) { _, enabled in
                    if !enabled && activeCompactHint == .onMusicChanging {
                        cancelCompactHint()
                        if !advanceCompactHints() {
                            refreshWindowSize(.init(type: .hide, animate: true, Enforce: false))
                        }
                    }
                    evaluateBackgroundModes()
                }
                .onChange(of: agentActivity.events) { _, _ in evaluateBackgroundModes() }
                .onChange(of: agentCompact) { _, _ in evaluateBackgroundModes() }
                .onChange(of: activityPriority) { _, _ in evaluateBackgroundModes() }
                .onChange(of: gameCompact) { _, _ in evaluateBackgroundModes() }
                .onChange(of: countdownCompact) { _, _ in evaluateBackgroundModes() }
                .onChange(of: frontAppMonitor.isFrontAppGame) { _, _ in
                    evaluateBackgroundModes()
                    advanceCompactHints()
                }
                .onChange(of: musicMonitor.trackName) { oldTrack, newTrack in
                    guard musicCompact, IslandTypeManager.hasObstructedCenter,
                          musicMonitor.isPlaying, !newTrack.isEmpty, newTrack != oldTrack else { return }
                    island.showCompactHint(.onMusicChanging,
                                           duration: TimeInterval(InteractionPreferences.trackBannerSeconds))
                }
                .onChange(of: musicMonitor.isPlaying) { wasPlaying, playing in
                    musicPauseWork?.cancel()
                    musicPauseWork = nil
                    musicRecentlyPaused = wasPlaying && !playing
                    if musicRecentlyPaused {
                        let work = DispatchWorkItem {
                            musicRecentlyPaused = false
                            musicPauseWork = nil
                            evaluateBackgroundModes()
                        }
                        musicPauseWork = work
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
                    }
                    evaluateBackgroundModes()
                    advanceCompactHints()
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
                        advanceCompactHints()
                    }
                }
                .onChange(of: island.isLock) { _, locked in
                    if !locked { advanceCompactHints() }
                }
                .onChange(of: shelfDrag.isDragging) { _, dragging in
                    dragPollWorkItem?.cancel()
                    dragPollWorkItem = nil
                    guard !dragging else { return }
                    hoverState.isDragger = false
                    ViewSpace.AirDrop.isHovering = false
                    ViewSpace.FileDrop.isHovering = false
                    hoverState.isHovering = CGRect(x: 0, y: 0, width: windowWidth, height: windowHeight).contains(pointerInIsland())
                    if let change = deferredShelfChange {
                        deferredShelfChange = nil
                        refreshWindowSize(change)
                    } else if !island.isLock && !isContextMenuOpen {
                        onHoverEvent(nil)
                    }
                    advanceCompactHints()
                }
                .onChange(of: hoverState.isDragger) {
                    if hoverState.isDragger {
                        dragPollStartUptime = ProcessInfo.processInfo.systemUptime
                        getMousePosition()
                        if !shelfDrag.isDragging { onDraggerEvent(hoverState.isDragger) }
                    } else {
                        dragPollWorkItem?.cancel()
                        dragPollWorkItem = nil
                        advanceCompactHints()
                    }
                }
                .onReceive(island.outsideChangePublisher) { change in
                    refreshWindowSize(change)
                }
                .onHover { hovering in
                    if shelfDrag.isDragging { return }
                    if notificationPreview != nil {
                        hoverState.isHovering = hovering
                        handleNotificationHover(hovering)
                        return
                    }
                    if(hoverState.isDragger){return}
                    if((island.isLock || isContextMenuOpen) && !hovering){return}
                    onHoverEvent(hovering)
                    hoverState.isHovering = hovering
                }
                .onContinuousHover { phase in
                    // A combined pill can be wider than the expanded home page.
                    // Wait until the pointer moves into the expandable area,
                    // rather than repeatedly opening/closing at the outer edges.
                    guard case .active = phase, !hoverState.isDragger,
                          !island.isLock, !isContextMenuOpen,
                          !island.isTypeChanging,
                          island.getNowIslandType() == .compactActivities,
                          windowWidth > IslandTypeManager.getWindowSize(island.lastWindowType).width
                    else { return }
                    onHoverEvent(true)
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
            .position(x: windowPosX + windowCenterOffset, y: windowPosY)
        }
    }
    
    func getMousePosition() {
        dragPollWorkItem?.cancel()
        dragPollWorkItem = nil
        // Outgoing drags use AppKit's native position callback, never a
        // separate 20 Hz WindowServer mouse-position polling loop.
        guard !shelfDrag.isDragging else { return }
        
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
    
    private var notificationContent: some View {
        let size = IslandTypeManager.getWindowSize(.onNotification)
        let inset = IslandTypeManager.getWindowRadius(.onNotification).up
        let contentWidth = max(0, size.width - 2 * inset)
        return ZStack {
            if let notificationPreview {
                IslandNotificationView(
                    notification: notificationPreview,
                    onConfirm: { confirmCountdownNotification(id: notificationPreview.id) },
                    onOpen: { url in openNotificationApp(url, id: notificationPreview.id) },
                    isScrollEnabled: !island.isTypeChanging
                )
                    // Keep the notification at its fully expanded size, independent
                    // of the outer pill's spring-animated layout proposals.
                    .frame(width: contentWidth, height: size.height)
                    .transaction { $0.animation = nil; $0.disablesAnimations = true }
                    .opacity(notificationFadingOut ? 0 : 1)
                    .accessibilityHidden(notificationFadingOut)
                    .allowsHitTesting(!notificationFadingOut)
                    .id(notificationPreview.id)
                    // The normal dismissal explicitly fades before removing this
                    // view. An interrupted preview must disappear without sliding.
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
        }
        .frame(width: contentWidth, height: size.height)
        .animation(InteractionPreferences.animationSeconds > 0 ? .easeInOut(duration: 0.18) : nil,
                   value: notificationPreview?.id)
    }

    private func persistentHeader<Content: View>(_ type: IslandTypeManager.IslandType,
                                                   @ViewBuilder content: () -> Content) -> some View {
        let baseSize = IslandTypeManager.getBaseWindowSize(type)
        let inset = IslandTypeManager.getWindowRadius(type).up
        return content()
            .frame(height: baseSize.height)
            .frame(maxWidth: .infinity)
            // Keep the song row outside header layout and independent of
            // the intermediate width proposals from the resize animation.
            .overlay(alignment: .bottom) {
                CompactTrackBanner(isVisible: island.trackBannerVisible,
                                   width: max(0, baseSize.width - 2 * inset))
                    .offset(y: IslandTypeManager.trackBannerHeight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func currentActivityLayout(agentGeometry: AgentActivityGeometry? = nil) -> CompactActivityLayout {
        var active = Set<CompactActivityKind>()
        if musicCompact && (musicMonitor.isPlaying || musicRecentlyPaused || activeCompactHint == .onMusicChanging) {
            active.insert(.music)
        }
        if RemoteInputInterceptor.shared.isControling { active.insert(.remote) }
        if gameCompact && frontAppMonitor.isFrontAppGame { active.insert(.game) }
        if countdownCompact && countdown.isRunning { active.insert(.countdown) }
        if agentCompact && !agentActivity.events.isEmpty { active.insert(.agent) }

        let screen = ScreenMonitor.getNowScreen()
        let gap = PhysicalNotchSpacer.reservedWidth(on: screen)
        let priority = CompactActivityKind.decode(activityPriority)
        let primary = priority.first { active.contains($0) }
        let resolvedAgentGeometry = agentGeometry ?? currentAgentGeometry
        let baseWidth: CGFloat
        if let primary {
            if primary == .agent {
                baseWidth = resolvedAgentGeometry.width(notchGap: IslandTypeManager.hasObstructedCenter ? gap : 0)
            } else {
                baseWidth = IslandTypeManager.getWindowSize(IslandTypeManager.persistentType(for: primary)).width
            }
        } else {
            baseWidth = 0
        }
        return CompactActivityLayout.make(active: active, priority: priority,
            screenWidth: screen.frame.width, notchGap: gap,
            baseHeight: IslandTypeManager.getBaseWindowSize(.onMusicPlaying).height, baseWidth: baseWidth,
            agentSlotWidth: { resolvedAgentGeometry.slotWidth(for: $0) })
    }

    private var currentAgentGeometry: AgentActivityGeometry {
        AgentActivityGeometry(presentation: AgentActivityPresentation(events: agentActivity.events))
    }

    private func resolveEffectiveType(_ rawType: IslandTypeManager.IslandType,
                                      layout: CompactActivityLayout) -> IslandTypeManager.IslandType {
        // Legacy callers still issue individual persistent types, especially
        // remote entry/exit. Route all of them through the live activity set.
        if rawType == .hide || rawType.isPersistentCompact {
            return IslandTypeManager.persistentType(for: layout)
        }
        // A stored remote-return target may be a hint that has already expired.
        if rawType.isTransientHint && rawType != activeCompactHint &&
            !(rawType == .onNotification && notificationPreview != nil) {
            return IslandTypeManager.persistentType(for: layout)
        }
        if rawType == .onMusicChanging {
            // Unlike other toasts, a track change augments the persistent
            // header instead of replacing it with a separate island type.
            return IslandTypeManager.persistentType(for: layout)
        }
        return rawType
    }

    private func enqueueCountdownCompletions(_ completions: [ClockCountdownStore.Completion]) {
        guard !completions.isEmpty else { return }
        enqueueNotifications(completions.map { completion in
            IslandNotification(id: completion.id,
                appIdentifier: Bundle.main.bundleIdentifier ?? "com.jason.DynamicHelper",
                title: "計時完成",
                body: "\(ClockCountdownStore.formatted(completion.durationSeconds)) 已結束",
                date: completion.date, sourceDisplayName: "計時器", requiresAcknowledgement: true)
        })
    }

    private var awaitingNotificationAcknowledgement: Bool {
        notificationPreview?.requiresAcknowledgement == true || notificationQueue.containsAcknowledgement
    }

    private func enqueueNotifications(_ batch: [IslandNotification]?) {
        guard let batch else {
            // Restarting system notification monitoring (including lock/unlock)
            // must not dismiss an app-generated countdown alert or its backlog.
            if awaitingNotificationAcknowledgement { return }
            notificationQueue.remove { !$0.isAgentNotification || !notifications.allows($0) }
            if let current = notificationPreview, current.isAgentNotification, notifications.allows(current) { return }
            notificationDismissWork?.cancel()
            notificationDismissWork = nil
            notificationPreview = nil
            if !advanceCompactHints(),
               (pendingTargetType ?? island.getNowIslandType()) == .onNotification {
                refreshWindowSize(.init(type: .hide, animate: true, Enforce: false))
            }
            return
        }
        if batch.count == 1, let confirmation = batch.first, let sourceID = confirmation.verificationCodeSourceID {
            showVerificationCodeConfirmation(confirmation, sourceID: sourceID)
            return
        }
        if !awaitingNotificationAcknowledgement && !batch.contains(where: { $0.requiresAcknowledgement }) {
            configureNotificationQueue()
        }
        let admitted = notificationQueue.enqueue(
            batch.filter { $0.id != notificationPreview?.id && notifications.allows($0) }
                .map { notifications.sanitized($0) },
            awaitingAcknowledgement: awaitingNotificationAcknowledgement
        )
        configureNotificationQueue()
        // The FIFO has accepted these notifications; do not wait for previous hints
        // to finish before matching their native banners. Respect playback restrictions.
        if canPresentCompactHint,
           IslandNotificationPreferences.allowsPlayback(music: musicMonitor.isPlaying, game: frontAppMonitor.isFrontAppGame) {
            notifications.didAccept(admitted)
        }
        advanceCompactHints()
    }

    private func showVerificationCodeConfirmation(_ confirmation: IslandNotification, sourceID: String) {
        guard notifications.allows(confirmation) else { return }
        notifications.didCompletePresentation(id: sourceID)
        if var current = notificationPreview, current.id == sourceID {
            notificationQueue.remove { $0.id == sourceID || $0.isVerificationCodeConfirmation }
            notificationDismissWork?.cancel()
            notificationDismissWork = nil
            notificationFadingOut = false
            current.verificationCodeCopied = true
            notificationPreview = notifications.sanitized(current)
            startNotificationTimerIfNeeded()
            return
        }
        notificationQueue.prioritizeVerificationCodeConfirmation(confirmation)
        if notificationPreview?.isVerificationCodeConfirmation == true {
            notificationDismissWork?.cancel()
            notificationDismissWork = nil
            if let replacement = notificationQueue.dequeueVerificationCodeConfirmation() {
                presentNotification(replacement)
            }
            return
        }
        advanceCompactHints()
    }

    private func configureNotificationQueue() {
        notifications.didDiscard(notificationQueue.configure(capacity: IslandNotificationPreferences.capacity, maximumAge: IslandNotificationPreferences.maximumAge))
    }

    private func applyNotificationAppFilter() {
        notifications.didDiscard(notificationQueue.remove { !notifications.allows($0) })
        notificationQueue.transform { notifications.sanitized($0) }
        notifications.didDiscard(notificationQueue.notifications.filter { $0.title == nil && $0.body == nil })
        guard let current = notificationPreview else { return }
        if notifications.allows(current) {
            let sanitized = notifications.sanitized(current)
            if sanitized.title == nil && sanitized.body == nil { notifications.didDiscard([current]) }
            notificationPreview = sanitized
            return
        }
        notificationDismissWork?.cancel()
        notificationDismissWork = nil
        notificationPreview = nil
        if !advanceCompactHints(),
           (pendingTargetType ?? island.getNowIslandType()) == .onNotification {
            refreshWindowSize(.init(type: .hide, animate: true, Enforce: false))
        }
    }

    private var canPresentCompactHint: Bool {
        let current = pendingTargetType ?? island.getNowIslandType()
        return !shelfDrag.isDragging && current.level < IslandTypeManager.StandardSizeLevel &&
            !island.isLock && !hoverState.isDragger && !isContextMenuOpen
    }

    private func enqueueCompactHint(_ hint: IslandTypeManager.CompactHint) {
        let current = pendingTargetType ?? island.getNowIslandType()
        if let headphones = hint.headphones {
            HeadphoneDiagnostics.log("QUEUE id=\(headphones.id) current=\(current) activeHint=\(String(describing: activeCompactHint)) canPresent=\(canPresentCompactHint)")
        }
        guard current.level < IslandTypeManager.StandardSizeLevel else { return }
        if hint.type == .onSystemAdjustment && SystemAdjustmentController.remoteActive { return }
        if activeCompactHint == hint.type {
            if let adjustment = hint.systemAdjustment { systemAdjustmentPreview = adjustment }
            if let headphones = hint.headphones { headphonePreview = headphones }
            scheduleCompactHintDismissal(hint)
            return
        }
        // One pending entry per hint kind: repeated copies/track changes use latest content.
        if let index = pendingCompactHints.firstIndex(where: { $0.type == hint.type }) {
            var updated = hint
            updated.queuedAt = pendingCompactHints[index].queuedAt
            pendingCompactHints[index] = updated
        } else {
            pendingCompactHints.append(hint)
        }
        advanceCompactHints()
    }

    private func cancelCompactHint() {
        compactHintDismissWork?.cancel()
        compactHintDismissWork = nil
        compactHintToken = UUID()
        activeCompactHint = nil
        activeCompactHintDuration = 0
    }

    private func scheduleCompactHintDismissal(_ hint: IslandTypeManager.CompactHint) {
        compactHintDismissWork?.cancel()
        compactHintDismissWork = nil
        compactHintToken = UUID()
        activeCompactHintDuration = hint.duration
        startCompactHintTimerIfNeeded()
    }

    private func startCompactHintTimerIfNeeded() {
        // Start the lifetime after the resize settles, so shrinking to a hint
        // cannot consume its display time before its content appears.
        guard !island.isTypeChanging, compactHintDismissWork == nil,
              let type = activeCompactHint, activeCompactHintDuration > 0 else { return }
        let token = UUID()
        compactHintToken = token
        let work = DispatchWorkItem {
            guard compactHintToken == token, activeCompactHint == type else { return }
            cancelCompactHint()
            let current = pendingTargetType ?? island.getNowIslandType()
            if !advanceCompactHints(),
               current == type || (type == .onMusicChanging && current.isPersistentCompact) {
                refreshWindowSize(.init(type: .hide, animate: true, Enforce: false))
            }
        }
        compactHintDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + activeCompactHintDuration, execute: work)
    }

    // All transient hints share the top compact priority. Never interrupt an
    // active hint. Compare the heads of the two queues by arrival time, keeping
    // the notification queue's original order, capacity, age and filtering.
    @discardableResult
    private func advanceCompactHints() -> Bool {
        guard !shelfDrag.isDragging else { return false }
        let allowsNotificationPlayback = IslandNotificationPreferences.allowsPlayback(
            music: musicMonitor.isPlaying, game: frontAppMonitor.isFrontAppGame)
        if !allowsNotificationPlayback {
            // Don't keep a native banner hidden when the queued island preview
            // has become blocked by a playback preference.
            notifications.didDiscard(notificationQueue.notifications)
        }
        guard activeCompactHint == nil, notificationPreview == nil,
              !island.isTypeChanging else { return false }
        // The timer's own completion is independent of system-notification
        // playback preferences. If an expanded page blocks normal previews,
        // allow the alarm to take over (but not a drag, lock or ForceFocus).
        let current = pendingTargetType ?? island.getNowIslandType()
        if notificationQueue.containsAcknowledgement,
           !island.isLock, !hoverState.isDragger, !isContextMenuOpen, current != .ForceFocus,
           (!canPresentCompactHint || !allowsNotificationPlayback) {
            return advanceNotificationQueue(acknowledgementOnly: true)
        }
        guard canPresentCompactHint else { return false }
        pendingCompactHints.removeAll {
            ($0.type == .onMusicChanging && (!musicCompact || !musicMonitor.isPlaying)) ||
            ($0.type == .onHeadphones && !InteractionPreferences.enabled(InteractionPreferences.headphoneToast)) ||
            ($0.type == .onSystemAdjustment && (SystemAdjustmentController.remoteActive ||
                ($0.systemAdjustment.map { !SystemAdjustmentController.enabled($0.kind) } ?? true)))
        }
        configureNotificationQueue()
        notifications.didDiscard(notificationQueue.remove { !notifications.allows($0) })
        // A copy confirmation is action feedback, independent of ordinary notification playback.
        if let confirmation = notificationQueue.dequeueVerificationCodeConfirmation() {
            presentNotification(confirmation)
            return true
        }
        if allowsNotificationPlayback,
           let notificationTime = notificationQueue.nextQueuedAt(),
           pendingCompactHints.first.map({ notificationTime <= $0.queuedAt }) ?? true,
           advanceNotificationQueue() {
            return true
        }
        guard !pendingCompactHints.isEmpty else { return false }
        let hint = pendingCompactHints.removeFirst()
        activeCompactHint = hint.type
        if let adjustment = hint.systemAdjustment { systemAdjustmentPreview = adjustment }
        if let headphones = hint.headphones {
            HeadphoneDiagnostics.log("SHOW id=\(headphones.id) detected=\(headphones.device.kind)")
            headphonePreview = headphones
        }
        refreshWindowSize(.init(type: hint.type, animate: true, Enforce: false))
        scheduleCompactHintDismissal(hint)
        return true
    }

    private func advanceNotificationQueue(acknowledgementOnly: Bool = false) -> Bool {
        guard let notification = notificationQueue.dequeue(acknowledgementOnly: acknowledgementOnly) else { return false }
        presentNotification(notification)
        return true
    }

    private func presentNotification(_ notification: IslandNotification) {
        let current = pendingTargetType ?? island.getNowIslandType()
        if notification.requiresAcknowledgement, current.level >= IslandTypeManager.StandardSizeLevel {
            notificationReturnType = current
        }

        notificationHoveredID = nil
        notificationFadingOut = false
        notificationPreview = notifications.sanitized(notification)
        if current != .onNotification {
            refreshWindowSize(.init(type: .onNotification, animate: true, Enforce: false))
        }
        // The queue has committed this notification for display. Begin matching
        // during the existing resize, not after the animation has already settled.
        if let notificationPreview, notificationPreview.id == notification.id {
            notifications.didPresent(notificationPreview)
            if notificationPreview.isAgendaReminder { AgendaReminderCoordinator.shared.didPresent(notificationPreview) }
        }
        startNotificationTimerIfNeeded()
    }

    private func startNotificationTimerIfNeeded() {
        guard !island.isTypeChanging, notificationDismissWork == nil,
              let notification = notificationPreview,
              !notification.requiresAcknowledgement, notificationHoveredID != notification.id,
              !notificationFadingOut else { return }
        // A resize can reveal the notification beneath an already stationary
        // pointer; treat this exactly like entering the notification.
        if hoverState.isHovering {
            let point = pointerInIsland()
            if CGRect(x: 0, y: 0, width: windowWidth, height: windowHeight).contains(point) {
                notificationHoveredID = notification.id
                return
            }
        }
        let duration = UserDefaults.standard.integer(forKey: IslandNotificationMonitor.durationKey)
        let delay = [3, 4, 5, 7, 10].contains(duration) ? duration : 4
        let work = DispatchWorkItem {
            guard notificationPreview?.id == notification.id else { return }
            beginNotificationFadeOut(id: notification.id)
        }
        notificationDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(delay), execute: work)
    }

    private func handleNotificationHover(_ hovering: Bool) {
        guard let notification = notificationPreview, !notification.requiresAcknowledgement,
              !notificationFadingOut, !island.isTypeChanging,
              island.getNowIslandType() == .onNotification else { return }
        if hovering {
            notificationHoveredID = notification.id
            notificationDismissWork?.cancel()
            notificationDismissWork = nil
        } else if notificationHoveredID == notification.id {
            notificationHoveredID = nil
            beginNotificationFadeOut(id: notification.id)
        }
    }

    private func openNotificationApp(_ url: URL, id: String) {
        guard let notification = notificationPreview, notification.id == id,
              !notification.requiresAcknowledgement, !notificationFadingOut else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        beginNotificationFadeOut(id: id)
    }

    private func confirmCountdownNotification(id: String) {
        guard notificationPreview?.id == id, notificationPreview?.requiresAcknowledgement == true,
              !notificationFadingOut else { return }
        countdown.acknowledgeCompletion(id: id)
        beginNotificationFadeOut(id: id)
    }

    private func beginNotificationFadeOut(id: String) {
        guard notificationPreview?.id == id, !notificationFadingOut else { return }
        notificationDismissWork?.cancel()
        notificationDismissWork = nil
        notificationHoveredID = nil
        let duration = min(0.14, InteractionPreferences.animationSeconds)
        guard duration > 0 else {
            finishNotificationPresentation(id: id)
            return
        }
        // Retain the current preview (and its compact priority) until the fade
        // finishes. Do not begin the spring resize while the text is visible.
        withAnimation(.easeOut(duration: duration)) {
            notificationFadingOut = true
        }
        let work = DispatchWorkItem {
            finishNotificationPresentation(id: id)
        }
        notificationDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    private func finishNotificationPresentation(id: String) {
        guard notificationPreview?.id == id else { return }
        notifications.didCompletePresentation(id: id)
        notificationDismissWork = nil
        notificationPreview = nil
        // Consecutive notifications keep the pill open; the next one fades in
        // without resizing or interrupting FIFO arbitration.
        if !advanceCompactHints(),
           (pendingTargetType ?? island.getNowIslandType()) == .onNotification {
            let returnType = hoverState.isHovering ? notificationReturnType : nil
            notificationReturnType = nil
            refreshWindowSize(.init(type: returnType ?? .hide, animate: true, Enforce: false))
        }
    }

    func refreshWindowSize(_ change: IslandTypeManager.outsideChangeInfo) {
        // A native drag owns the source view and window until its end callback.
        // Do not remove the view or resize the overlay during cross-process handoff.
        if shelfDrag.isDragging {
            if change.Enforce || change.type.level >= IslandTypeManager.StandardSizeLevel {
                deferredShelfChange = change
            }
            return
        }
        if SystemAdjustmentController.remoteActive {
            pendingCompactHints.removeAll { $0.type == .onSystemAdjustment }
            if activeCompactHint == .onSystemAdjustment { cancelCompactHint() }
        }
        let liveAgentGeometry = currentAgentGeometry
        let layout = currentActivityLayout(agentGeometry: liveAgentGeometry)
        let type = resolveEffectiveType(change.type, layout: layout)
        let effectiveCurrentType = pendingTargetType ?? island.getNowIslandType()
        let visibleHint = activeCompactHint ?? (notificationPreview != nil ? .onNotification : nil)
        let keepsTrackHeader = visibleHint == .onMusicChanging && type.isPersistentCompact
        if notificationPreview?.requiresAcknowledgement == true, type != .onNotification { return }
        if let visibleHint, type != visibleHint && !keepsTrackHeader {
            // Compact/background requests (including remote enter/exit and .hide)
            // must not cut a timed hint short. Expanded panels still take precedence.
            if type.displayPriority < IslandTypeManager.StandardSizeLevel { return }
            cancelCompactHint()
            pendingCompactHints.removeAll()
            notificationDismissWork?.cancel()
            notificationDismissWork = nil
            notificationPreview = nil
            notificationHoveredID = nil
            notificationReturnType = nil
        }
        if type.level >= IslandTypeManager.StandardSizeLevel {
            pendingCompactHints.removeAll()
        }

        // 避免目標狀態與目前（或正在切換中的目標）完全相同時重複縮放視窗造成畫面裁切
        let layoutChanged = type == .compactActivities && island.compactLayout != layout
        let hasLiveAgent = !agentActivity.events.isEmpty
        let agentGeometry = hasLiveAgent ? liveAgentGeometry : island.agentActivityGeometry
        let agentGeometryChanged = agentGeometry != island.agentActivityGeometry
        let showTrackBanner = activeCompactHint == .onMusicChanging &&
            (type == .onMusicPlaying || type == .compactActivities) && musicCompact
        let bannerChanged = island.trackBannerVisible != showTrackBanner
        if !change.Enforce && type == effectiveCurrentType && !layoutChanged && !bannerChanged && !(type == .onAgentActivity && agentGeometryChanged) {
            return
        }
        
        let isAnimated = change.animate && InteractionPreferences.animationSeconds > 0
        
        resizeCompletionWorkItem?.cancel()
        resizeCompletionWorkItem = nil
        island.setIslandViewChangeState(isChanging: true)
        
        let hasnotch = IslandTypeManager.hasNotch
        let LastTypeSize = IslandTypeManager.getWindowSize(effectiveCurrentType)
        if type == .compactActivities { island.setCompactLayout(layout) }
        if agentGeometryChanged { island.setAgentActivityGeometry(agentGeometry) }
        withAnimation(isAnimated ? .easeInOut(duration: min(0.2, InteractionPreferences.animationSeconds)) : nil) {
            island.setTrackBannerVisible(showTrackBanner)
        }
        let NewTypeSize = IslandTypeManager.getWindowSize(type)
        let targetCenterOffset = IslandTypeManager.getWindowCenterOffset(type)
        let NewTypeRadius = IslandTypeManager.getWindowRadius(type)
        let floating = IslandTypeManager.usesFloatingCapsule
        if !floating && !hasnotch && effectiveCurrentType == .hide { windowWidth = 190; windowHeight = 1 }
        
        let isToSmall = IslandTypeManager.isIslandTypeToSmall(from: effectiveCurrentType, to: type)
        let isToBig = IslandTypeManager.isIslandTypeToBig(from: effectiveCurrentType, to: type)
        let animateTime = isAnimated ? InteractionPreferences.animationSeconds : 0
        
        // 確保外層 NSWindow 畫布在整個動畫期間始終大於目前與目標尺寸，避免收合時被裁切成方形
        // The native window stays centered even when the two visible wings have different widths.
        let currentCanvasWidth = max(LastTypeSize.width, windowWidth) + 2 * abs(windowCenterOffset)
        let targetCanvasWidth = NewTypeSize.width + 2 * abs(targetCenterOffset)
        let maxW = max(currentCanvasWidth, targetCanvasWidth)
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
            windowCenterOffset = targetCenterOffset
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
            let finalCenterOffset = IslandTypeManager.getWindowCenterOffset(finalType)
            appDelegate.update(type: finalType)
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                windowPosX = finalSize.width / 2 + abs(finalCenterOffset)
                windowCenterOffset = finalCenterOffset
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
            startCompactHintTimerIfNeeded()
            startNotificationTimerIfNeeded()
            // Also handle non-animated transitions whose state changes may
            // be coalesced by SwiftUI before the onChange handler runs.
            DispatchQueue.main.async {
                evaluateBackgroundModes()
                advanceCompactHints()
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
        if shelfDrag.isDragging { return }
        if notificationPreview != nil { return }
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
                let expanded = island.lastWindowType
                let expandedWidth = IslandTypeManager.getWindowSize(expanded).width
                if effectiveCurrentType != .compactActivities ||
                    abs(localPoint.x - windowWidth / 2) < expandedWidth / 2 {
                    targetType = expanded
                }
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
        return CGPoint(x: mouse.x - screen.frame.midX + windowWidth / 2 - windowCenterOffset,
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
        guard !island.isTypeChanging,
              activeCompactHint == nil || activeCompactHint == .onMusicChanging,
              notificationPreview == nil else { return }
        let current = island.getNowIslandType()
        // A background activity must never close an expanded page.
        guard current == .hide || current.isPersistentCompact else { return }
        let liveAgentGeometry = currentAgentGeometry
        let layout = currentActivityLayout(agentGeometry: liveAgentGeometry)
        let target: IslandTypeManager.IslandType = IslandTypeManager.persistentType(for: layout)
        let agentGeometryChanged = target == .onAgentActivity && liveAgentGeometry != island.agentActivityGeometry
        if target != current || (target == .compactActivities && layout != island.compactLayout) || agentGeometryChanged {
            refreshWindowSize(.init(type: .hide, animate: true, Enforce: false))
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
