//
//  HardwareDetailShared.swift
//  DynamicHelper
//
//  Shared pure-vector shapes, horizontal swipe pager, and process action helpers
//  for CPU, GPU, RAM, Battery, and Network detail pages.
//

import SwiftUI
import AppKit
import Darwin

// MARK: - Pure Vector Rounded Rect & Fill (Avoids macOS CALayer Promotion Clip Bugs)

struct HardwareVectorRoundedRect: Shape {
    let cornerRadius: CGFloat
    
    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, min(rect.width, rect.height) * 0.5)
        return Path(roundedRect: rect, cornerRadius: r, style: .continuous)
    }
}

enum HardwareVectorStyle {
    static func fill(_ color: Color, opacity: Double) -> LinearGradient {
        let top = min(1.0, opacity * 1.02)
        let bottom = max(0.0, opacity * 0.98)
        return LinearGradient(
            colors: [color.opacity(top), color.opacity(bottom)],
            startPoint: .top,
            endPoint: .bottom
        )
    }
    
    static func cardBackground(cornerRadius: CGFloat = 10) -> some View {
        HardwareVectorRoundedRect(cornerRadius: cornerRadius)
            .fill(fill(.gray, opacity: 0.20))
    }
}

// MARK: - Reusable Trackpad Horizontal Swipe Pager Controller

final class HardwarePageSwipeController: ObservableObject {
    @Published var currentPage: Int = 0
    @Published var dragOffset: CGFloat = 0
    
    let pageCount: Int
    var isHovering: Bool = false
    var maxSwipeWidth: CGFloat = 540
    
    private enum LockedAxis { case horizontal, vertical }
    
    private var monitorToken: Any?
    private var lockedAxis: LockedAxis?
    private var rawOffset: CGFloat = 0
    private var lastDiscreteSwipeTime: TimeInterval = 0
    
    init(pageCount: Int = 2) {
        self.pageCount = max(1, pageCount)
    }
    
    deinit {
        uninstall()
    }
    
    func install() {
        guard monitorToken == nil else { return }
        monitorToken = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handleScrollEvent(event)
        }
    }
    
    func uninstall() {
        if let token = monitorToken {
            NSEvent.removeMonitor(token)
            monitorToken = nil
        }
        lockedAxis = nil
        rawOffset = 0
        dragOffset = 0
    }
    
    func selectPage(_ target: Int) {
        let clamped = min(max(0, target), pageCount - 1)
        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
            currentPage = clamped
            dragOffset = 0
        }
        rawOffset = 0
        lockedAxis = nil
    }
    
    private func handleScrollEvent(_ event: NSEvent) -> NSEvent? {
        guard isHovering else { return event }
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        
        if !event.momentumPhase.isEmpty {
            return abs(dx) > abs(dy) ? nil : event
        }
        
        if event.phase.isEmpty {
            guard abs(dx) > 0.5 && abs(dx) > abs(dy) else { return event }
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastDiscreteSwipeTime > 0.32 else { return nil }
            lastDiscreteSwipeTime = now
            if dx < 0 && currentPage < pageCount - 1 {
                selectPage(currentPage + 1)
            } else if dx > 0 && currentPage > 0 {
                selectPage(currentPage - 1)
            }
            return nil
        }
        
        switch event.phase {
        case .began, .mayBegin:
            lockedAxis = nil
            rawOffset = 0
            return event
        case .changed:
            if lockedAxis == nil {
                guard abs(dx) + abs(dy) > 1.5 else { return event }
                lockedAxis = (abs(dx) >= abs(dy) * 1.15) ? .horizontal : .vertical
            }
            guard lockedAxis == .horizontal else { return event }
            rawOffset += dx
            let maxPull = max(120, maxSwipeWidth)
            rawOffset = min(max(rawOffset, -maxPull), maxPull)
            let pastEdge = (currentPage == 0 && rawOffset > 0) || (currentPage == pageCount - 1 && rawOffset < 0)
            dragOffset = pastEdge ? rawOffset * 0.25 : rawOffset
            return nil
        case .ended, .cancelled:
            guard lockedAxis == .horizontal else {
                lockedAxis = nil
                return event
            }
            let threshold: CGFloat = 42
            var target = currentPage
            if rawOffset < -threshold && currentPage < pageCount - 1 {
                target = currentPage + 1
            } else if rawOffset > threshold && currentPage > 0 {
                target = currentPage - 1
            }
            selectPage(target)
            return nil
        default:
            return event
        }
    }
}

// MARK: - Hardware Pager Rendering

extension View {
    /// Render the clipped pager as one opaque surface. In a transparent NSPanel,
    /// macOS can otherwise promote individual backgrounds to separate CALayers
    /// whose clipping no longer matches the foreground during horizontal motion.
    /// Keeping this local to the viewport avoids rasterizing the entire island.
    func hardwarePagerViewport(width: CGFloat, height: CGFloat) -> some View {
        self
            .frame(width: width, height: height, alignment: .leading)
            .clipped()
            .background(Color.black)
            .drawingGroup(opaque: true, colorMode: .nonLinear)
    }
}

// MARK: - Generic 2-Page Full-Width Swipe Container

struct HardwareTwoPageContainer<Page1: View, Page2: View>: View {
    @ObservedObject var pager: HardwarePageSwipeController
    let accentColor: Color
    let page1Title: String
    let page2Title: String
    @ViewBuilder let page1: () -> Page1
    @ViewBuilder let page2: () -> Page2
    
    @State private var mouseDragOffset: CGFloat = 0
    private let pageGap: CGFloat = 12
    
    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let pageWidth = max(1, geo.size.width)
                let pageStride = pageWidth + pageGap
                let combinedDrag = min(max(pager.dragOffset + mouseDragOffset, -pageStride), pageStride)
                
                HStack(spacing: pageGap) {
                    page1()
                        .frame(width: pageWidth, height: geo.size.height)
                    page2()
                        .frame(width: pageWidth, height: geo.size.height)
                }
                .offset(x: -CGFloat(pager.currentPage) * pageStride + combinedDrag)
                .hardwarePagerViewport(width: pageWidth, height: geo.size.height)
                .contentShape(Rectangle())
                .onAppear {
                    pager.maxSwipeWidth = pageStride
                }
                .onChange(of: pageWidth) { _, newWidth in
                    pager.maxSwipeWidth = newWidth + pageGap
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 22)
                        .onChanged { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            guard abs(dx) > abs(dy) * 1.35 else { return }
                            let pastEdge = (pager.currentPage == 0 && dx > 0) || (pager.currentPage == pager.pageCount - 1 && dx < 0)
                            mouseDragOffset = pastEdge ? dx * 0.25 : min(max(dx, -pageStride), pageStride)
                        }
                        .onEnded { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            if abs(dx) > abs(dy) * 1.35 {
                                if dx < -50 && pager.currentPage < pager.pageCount - 1 {
                                    pager.selectPage(pager.currentPage + 1)
                                } else if dx > 50 && pager.currentPage > 0 {
                                    pager.selectPage(pager.currentPage - 1)
                                }
                            }
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                mouseDragOffset = 0
                            }
                        }
                )
            }
            .padding(.horizontal, 18)
            
            HStack(spacing: 6) {
                indicatorPill(index: 0, label: page1Title)
                indicatorPill(index: 1, label: page2Title)
            }
            .frame(height: 11)
        }
        .padding(.top, 4)
        .padding(.bottom, 3)
        .onHover { hovering in
            pager.isHovering = hovering
        }
    }
    
    private func indicatorPill(index: Int, label: String) -> some View {
        let isSelected = pager.currentPage == index
        return Button {
            pager.selectPage(index)
        } label: {
            HStack(spacing: 4) {
                Capsule()
                    .fill(isSelected ? accentColor : Color.white.opacity(0.28))
                    .frame(width: isSelected ? 14 : 5, height: 4)
                Text(label)
                    .font(.system(size: 7.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .white.opacity(0.88) : .white.opacity(0.4))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Shared Process Actions (Reveal in Finder / Copy PID / Force Quit)

enum HardwareProcessActions {
    static func resolveURL(pid: Int, runningApp: NSRunningApplication?) -> URL? {
        if let bundleURL = runningApp?.bundleURL,
           FileManager.default.fileExists(atPath: bundleURL.path) {
            return bundleURL
        }
        if let execURL = runningApp?.executableURL,
           FileManager.default.fileExists(atPath: execURL.path) {
            return execURL
        }
        guard pid > 0 else { return nil }
        var pathBuffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid_t(pid), &pathBuffer, UInt32(pathBuffer.count))
        guard length > 0 else { return nil }
        let path = String(cString: pathBuffer)
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }
    
    static func revealInFinder(_ url: URL?) {
        guard let url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    
    static func copyToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
    
    static func confirmAndForceQuit(
        pid: Int,
        name: String,
        icon: NSImage,
        onTerminated: @escaping () -> Void
    ) {
        guard pid > 0 && pid != Int(ProcessInfo.processInfo.processIdentifier) else { return }
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.icon = icon
            alert.messageText = "強制結束「\(name)」？"
            alert.informativeText = "PID: \(pid)\n強制結束程式可能會導致尚未儲存的資料遺失。"
            
            let cancelBtn = alert.addButton(withTitle: "取消")
            cancelBtn.keyEquivalent = "\u{1b}"
            let forceBtn = alert.addButton(withTitle: "強制結束")
            forceBtn.hasDestructiveAction = true
            
            alert.window.level = NSWindow.Level(rawValue: 205)
            NSApp.activate(ignoringOtherApps: true)
            
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            
            var terminated = false
            if let app = NSRunningApplication(processIdentifier: pid_t(pid)) {
                terminated = app.forceTerminate()
            }
            if !terminated {
                let res = Darwin.kill(pid_t(pid), SIGKILL)
                if res == 0 || errno == ESRCH {
                    terminated = true
                } else if errno == EPERM {
                    let errAlert = NSAlert()
                    errAlert.alertStyle = .informational
                    errAlert.icon = icon
                    errAlert.messageText = "無法強制結束「\(name)」"
                    errAlert.informativeText = "此行程（PID: \(pid)）需要系統管理員權限，請改用「活動監視器」處理。"
                    errAlert.addButton(withTitle: "好")
                    errAlert.addButton(withTitle: "開啟活動監視器")
                    errAlert.window.level = NSWindow.Level(rawValue: 205)
                    NSApp.activate(ignoringOtherApps: true)
                    if errAlert.runModal() == .alertSecondButtonReturn {
                        PowerMonitor.openActivityMonitor()
                    }
                    return
                }
            }
            if terminated {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    onTerminated()
                }
            }
        }
    }
}
