//
//  GPUDetail.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/9/29.
//

import SwiftUI
import AppKit
import Darwin

// MARK: - Persistent GPU Detail Store

final class GPUDetailStore: ObservableObject {
    static let shared = GPUDetailStore()
    
    struct Sample: Equatable {
        let total: Double
        let renderer: Double
        let tiler: Double
    }
    
    struct ProcessItem: Identifiable {
        let id: Int
        let pid: Int
        let name: String
        let usage: Double
        let icon: NSImage
        let revealURL: URL?
        let canForceQuit: Bool
    }
    
    struct DisplaySnapshot: Equatable {
        var pixelWidth: Int = 0
        var pixelHeight: Int = 0
        var maxRefreshHz: Int = 60
        var supportsHDR: Bool = false
        var screenCount: Int = 1
    }
    
    static let maxHistoryCount = 60
    
    @Published private(set) var gpus: [GPU_Info] = []
    @Published var selectedGPUIndex: Int = 0
    @Published private(set) var telemetry: GPU_Telemetry = GPU_Telemetry()
    @Published private(set) var history: [Sample] = []
    @Published private(set) var topProcesses: [ProcessItem] = []
    @Published private(set) var displayInfo: DisplaySnapshot = DisplaySnapshot()
    
    var currentGPU: GPU_Info? {
        guard !gpus.isEmpty else { return nil }
        let idx = min(max(0, selectedGPUIndex), gpus.count - 1)
        return gpus[idx]
    }
    
    private let workerQueue = DispatchQueue(label: "com.jason.DynamicHelper.GPUDetailQueue", qos: .utility)
    private var timer: Timer?
    private var isUpdating = false
    private var tickCount: Int = 0
    private var iconCache: [Int: NSImage] = [:]
    private var urlCache: [Int: URL] = [:]
    private let selfPID = Int(ProcessInfo.processInfo.processIdentifier)
    
    private init() {}
    
    func startMonitoring() {
        stopMonitoring()
        tickCount = 0
        refreshDisplaySnapshot()
        refresh(includeProcesses: true)
        let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !IslandTypeManager.shared.checkNowIslandTypeIs(.Hardware) || StatusModel.shared.nowType != .GPU {
                self.stopMonitoring()
                return
            }
            self.tickCount += 1
            if self.tickCount % 3 == 0 {
                self.refreshDisplaySnapshot()
            }
            self.refresh(includeProcesses: self.tickCount % 2 == 0)
        }
        t.tolerance = 0.1
        timer = t
    }
    
    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }
    
    func cycleSelectedGPU() {
        guard gpus.count > 1 else { return }
        selectedGPUIndex = (selectedGPUIndex + 1) % gpus.count
        history.removeAll(keepingCapacity: true)
    }
    
    func refreshProcessesNow() {
        workerQueue.async { [weak self] in
            guard let self else { return }
            let rawProcesses = GPUProcessReader.shared.read(limit: 8)
            DispatchQueue.main.async {
                self.applyProcesses(rawProcesses)
            }
        }
    }
    
    private func refreshDisplaySnapshot() {
        let screens = NSScreen.screens
        let activeScreen = ScreenMonitor.getNowScreen()
        let scale = activeScreen.backingScaleFactor
        let pw = Int((activeScreen.frame.width * scale).rounded())
        let ph = Int((activeScreen.frame.height * scale).rounded())
        let maxHz = max(1, activeScreen.maximumFramesPerSecond)
        let hdr = activeScreen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.01
        let snap = DisplaySnapshot(
            pixelWidth: pw,
            pixelHeight: ph,
            maxRefreshHz: maxHz,
            supportsHDR: hdr,
            screenCount: max(1, screens.count)
        )
        if snap != self.displayInfo {
            self.displayInfo = snap
        }
    }
    
    private func refresh(includeProcesses: Bool) {
        guard !isUpdating else { return }
        isUpdating = true
        
        workerQueue.async { [weak self] in
            guard let self else { return }
            let gpuList = GPUsInfoReader.shared.read() ?? []
            let tel = GPUTelemetryReader.shared.readTelemetry()
            let rawProcesses: [TopProcess]? = includeProcesses ? GPUProcessReader.shared.read(limit: 8) : nil
            
            DispatchQueue.main.async {
                self.isUpdating = false
                self.gpus = gpuList
                if !gpuList.isEmpty && self.selectedGPUIndex >= gpuList.count {
                    self.selectedGPUIndex = 0
                }
                self.telemetry = tel
                
                if let active = self.currentGPU {
                    let total = min(max(active.utilization ?? 0, 0), 1)
                    let renderer = min(max(active.renderUtilization ?? total, 0), 1)
                    let tiler = min(max(active.tilerUtilization ?? 0, 0), 1)
                    self.history.append(Sample(total: total, renderer: renderer, tiler: tiler))
                    if self.history.count > Self.maxHistoryCount {
                        self.history.removeFirst(self.history.count - Self.maxHistoryCount)
                    }
                }
                
                if let rawProcesses {
                    self.applyProcesses(rawProcesses)
                }
            }
        }
    }
    
    private func applyProcesses(_ rawProcesses: [TopProcess]) {
        var activePIDs = Set<Int>()
        self.topProcesses = rawProcesses.map { proc in
            activePIDs.insert(proc.pid)
            let runningApp = NSRunningApplication(processIdentifier: pid_t(proc.pid))
            
            let icon: NSImage
            if let cached = self.iconCache[proc.pid] {
                icon = cached
            } else {
                let resolved = runningApp?.icon ?? Constants.defaultProcessIcon
                self.iconCache[proc.pid] = resolved
                icon = resolved
            }
            
            let revealURL: URL?
            if let cachedURL = self.urlCache[proc.pid] {
                revealURL = cachedURL
            } else {
                let resolvedURL = Self.resolveProcessURL(pid: proc.pid, runningApp: runningApp)
                if let resolvedURL {
                    self.urlCache[proc.pid] = resolvedURL
                }
                revealURL = resolvedURL
            }
            
            return ProcessItem(
                id: proc.pid,
                pid: proc.pid,
                name: proc.name,
                usage: proc.usage,
                icon: icon,
                revealURL: revealURL,
                canForceQuit: proc.pid > 0 && proc.pid != self.selfPID
            )
        }
        
        if self.iconCache.count > 64 {
            self.iconCache = self.iconCache.filter { activePIDs.contains($0.key) }
        }
        if self.urlCache.count > 64 {
            self.urlCache = self.urlCache.filter { activePIDs.contains($0.key) }
        }
    }
    
    private static func resolveProcessURL(pid: Int, runningApp: NSRunningApplication?) -> URL? {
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
}

// MARK: - Horizontal Trackpad Swipe Pager Controller

final class GPUPageSwipeController: ObservableObject {
    @Published var currentPage: Int = 0
    @Published var dragOffset: CGFloat = 0
    
    let pageCount: Int = 2
    var isHovering: Bool = false
    var maxSwipeWidth: CGFloat = 540
    
    private enum LockedAxis {
        case horizontal
        case vertical
    }
    
    private var monitorToken: Any?
    private var lockedAxis: LockedAxis?
    private var rawOffset: CGFloat = 0
    private var lastDiscreteSwipeTime: TimeInterval = 0
    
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
        
        // Ignore momentum phase so a single swipe never double-flips
        if !event.momentumPhase.isEmpty {
            if abs(dx) > abs(dy) {
                return nil
            }
            return event
        }
        
        // Discrete horizontal scroll wheel (e.g. non-trackpad mouse)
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
                if abs(dx) >= abs(dy) * 1.15 {
                    lockedAxis = .horizontal
                } else {
                    lockedAxis = .vertical
                }
            }
            guard lockedAxis == .horizontal else { return event }
            
            rawOffset += dx
            let maxPull = max(120, maxSwipeWidth)
            rawOffset = min(max(rawOffset, -maxPull), maxPull)
            // Rubber-band resistance when pulling past first or last page
            let pullingPastStart = (currentPage == 0 && rawOffset > 0)
            let pullingPastEnd = (currentPage == pageCount - 1 && rawOffset < 0)
            if pullingPastStart || pullingPastEnd {
                dragOffset = rawOffset * 0.25
            } else {
                dragOffset = rawOffset
            }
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

// MARK: - GPU Detail View (2 Full-Width Swipeable Pages)

struct GPUDetail: View {
    @ObservedObject private var store = GPUDetailStore.shared
    @StateObject private var pager = GPUPageSwipeController()
    
    @State private var hoveredChartIndex: Int? = nil
    @State private var isHoveringFreq: Bool = false
    @State private var hoveredProcessPID: Int? = nil
    @State private var copiedPIDFeedback: Bool = false
    @State private var copyFeedbackWorkItem: DispatchWorkItem? = nil
    @State private var mouseDragOffset: CGFloat = 0
    
    private static let totalColor = Color(red: 0.66, green: 0.46, blue: 1.0)
    private static let rendererColor = Color(red: 1.0, green: 0.44, blue: 0.58)
    private static let tilerColor = Color(red: 0.28, green: 0.80, blue: 0.96)
    
    private static let pageGap: CGFloat = 12
    
    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let pageWidth = max(1, geo.size.width)
                let pageStride = pageWidth + Self.pageGap
                let combinedDrag = min(max(pager.dragOffset + mouseDragOffset, -pageStride), pageStride)
                
                HStack(spacing: Self.pageGap) {
                    pageOneOverview
                        .frame(width: pageWidth, height: geo.size.height)
                    
                    pageTwoProcessesAndDisplay
                        .frame(width: pageWidth, height: geo.size.height)
                }
                .offset(x: -CGFloat(pager.currentPage) * pageStride + combinedDrag)
                .hardwarePagerViewport(width: pageWidth, height: geo.size.height)
                .contentShape(Rectangle())
                .onAppear {
                    pager.maxSwipeWidth = pageStride
                }
                .onChange(of: pageWidth) { _, newWidth in
                    pager.maxSwipeWidth = newWidth + Self.pageGap
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 22)
                        .onChanged { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            guard abs(dx) > abs(dy) * 1.35 else { return }
                            let pullingPastEdge = (pager.currentPage == 0 && dx > 0) || (pager.currentPage == pager.pageCount - 1 && dx < 0)
                            mouseDragOffset = pullingPastEdge ? dx * 0.25 : min(max(dx, -pageStride), pageStride)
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
            
            // Minimal bottom page indicator strip
            HStack(spacing: 6) {
                pageIndicatorPill(index: 0, label: "效能與顯存")
                pageIndicatorPill(index: 1, label: "程式與輸出")
            }
            .frame(height: 11)
        }
        .padding(.top, 4)
        .padding(.bottom, 3)
        .onHover { hovering in
            pager.isHovering = hovering
        }
        .onAppear {
            store.startMonitoring()
            pager.install()
        }
        .onDisappear {
            copyFeedbackWorkItem?.cancel()
            copyFeedbackWorkItem = nil
            pager.uninstall()
            store.stopMonitoring()
        }
    }
    
    private func pageIndicatorPill(index: Int, label: String) -> some View {
        let isSelected = pager.currentPage == index
        return Button {
            pager.selectPage(index)
        } label: {
            HStack(spacing: 4) {
                Capsule()
                    .fill(isSelected ? Self.totalColor : Color.white.opacity(0.28))
                    .frame(width: isSelected ? 14 : 5, height: 4)
                Text(label)
                    .font(.system(size: 7.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .white.opacity(0.88) : .white.opacity(0.4))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    
    // MARK: - Page 1: Pipelines + 60s Trend Chart + GPU Memory
    
    private var pageOneOverview: some View {
        HStack(spacing: 8) {
            gpuPipelinesAndTelemetryCard
                .frame(width: 152)
            
            gpuHistoryChartCard
                .frame(maxWidth: .infinity)
            
            gpuMemoryCard
                .frame(width: 162)
        }
    }
    
    // MARK: - Page 2: Active GPU Processes (2x4 Grid, No Scroll) + Display & FPS Output
    
    private var pageTwoProcessesAndDisplay: some View {
        HStack(spacing: 8) {
            gpuProcessesGridCard
                .frame(maxWidth: .infinity)
            
            displayOutputCard
                .frame(width: 186)
        }
    }
    
    // MARK: - Page 1 Left: GPU Pipelines + Frequency / Power / FPS / Temp
    
    private var gpuPipelinesAndTelemetryCard: some View {
        let gpu = store.currentGPU
        let total = min(max(gpu?.utilization ?? 0, 0), 1)
        let renderer = min(max(gpu?.renderUtilization ?? 0, 0), 1)
        let tiler = min(max(gpu?.tilerUtilization ?? 0, 0), 1)
        let temp = gpu?.temperature
        let clockMHz = store.telemetry.frequencyMHz ?? gpu?.coreClock.map(Double.init)
        
        return VStack(spacing: 3.5) {
            leftHeader(gpu: gpu, total: total)
                .padding(.horizontal, 8)
                .padding(.top, 5)
            
            VStack(spacing: 4) {
                pipelineBarRow(label: "總計", value: total, color: Self.totalColor)
                pipelineBarRow(label: "渲染", value: renderer, color: Self.rendererColor)
                pipelineBarRow(label: "分塊", value: tiler, color: Self.tilerColor)
            }
            .padding(.horizontal, 8)
            .frame(maxHeight: .infinity, alignment: .center)
            
            HStack(spacing: 4) {
                telemetryTile(
                    title: "頻率",
                    value: formattedFrequency(clockMHz),
                    accent: Color(red: 0.72, green: 0.56, blue: 1.0)
                )
                .onHover { isHoveringFreq = $0 }
                
                telemetryTile(
                    title: "功耗",
                    value: formattedPower(store.telemetry.powerWatts),
                    accent: powerColor(store.telemetry.powerWatts)
                )
            }
            .padding(.horizontal, 6)
            
            HStack(spacing: 4) {
                HStack(spacing: 3) {
                    Circle()
                        .fill(fpsAccentColor(store.telemetry.swapFPS))
                        .frame(width: 4.5, height: 4.5)
                    Text(formattedFPS(store.telemetry.swapFPS))
                        .foregroundStyle(.white.opacity(0.9))
                        .fontWeight(.semibold)
                }
                Spacer(minLength: 2)
                if let temp, temp > 0 {
                    Text(String(format: "%.0fºC", temp))
                        .foregroundStyle(tempColor(temp))
                        .fontWeight(.semibold)
                } else {
                    Text("\(store.displayInfo.maxRefreshHz) Hz")
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .font(.system(size: 8.5, design: .rounded))
            .monospacedDigit()
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(vectorCardBackground(cornerRadius: 10))
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) {
                PowerMonitor.openActivityMonitor()
            }
        }
    }
    
    @ViewBuilder
    private func leftHeader(gpu: GPU_Info?, total: Double) -> some View {
        if isHoveringFreq, let maxMHz = store.telemetry.maxFrequencyMHz, maxMHz > 0 {
            HStack(spacing: 4) {
                Text("最高時脈")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
                Spacer()
                Text(formattedFrequency(maxMHz))
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color(red: 0.72, green: 0.56, blue: 1.0))
            }
        } else {
            HStack(spacing: 4) {
                Text("GPU")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.65))
                Text(String(format: "%.0f%%", total * 100))
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(total >= 0.90 ? .red : (total >= 0.70 ? .orange : .white))
                Spacer(minLength: 2)
                if store.gpus.count > 1 {
                    Button {
                        store.cycleSelectedGPU()
                    } label: {
                        Text("GPU \(store.selectedGPUIndex + 1)/\(store.gpus.count)")
                            .font(.system(size: 8, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(
                                VectorRoundedRect(cornerRadius: 6)
                                    .fill(Self.vectorFill(.white, opacity: 0.12))
                            )
                    }
                    .buttonStyle(.plain)
                } else if let cores = gpu?.cores, cores > 0 {
                    Text("\(cores)核")
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
        }
    }
    
    private func pipelineBarRow(label: String, value: Double, color: Color) -> some View {
        let clamped = min(max(value, 0), 1)
        let pctColor: Color = clamped >= 0.90 ? .red : (clamped >= 0.75 ? .orange : .white.opacity(0.9))
        
        return HStack(spacing: 5) {
            Text(label)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 22, alignment: .leading)
            
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    VectorRoundedRect(cornerRadius: 3)
                        .fill(Self.vectorFill(.white, opacity: 0.09))
                    VectorRoundedRect(cornerRadius: 3)
                        .fill(
                            LinearGradient(
                                colors: [color.opacity(0.75), color],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(clamped > 0.005 ? 4 : 2, geo.size.width * clamped))
                        .animation(.easeOut(duration: 0.25), value: clamped)
                }
            }
            .frame(height: 6)
            
            Text(String(format: "%.0f%%", clamped * 100))
                .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(pctColor)
                .frame(width: 25, alignment: .trailing)
        }
        .frame(height: 11)
    }
    
    private func telemetryTile(title: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 7.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
            Text(value)
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            VectorRoundedRect(cornerRadius: 6)
                .fill(Self.vectorFill(.white, opacity: 0.06))
        )
    }
    
    // MARK: - Page 1 Middle: 60s GPU History Line Chart
    
    private var gpuHistoryChartCard: some View {
        let samples = store.history
        let inspected: GPUDetailStore.Sample? = {
            guard let idx = hoveredChartIndex, samples.indices.contains(idx) else { return nil }
            return samples[idx]
        }()
        let peakPct = (samples.map(\.total).max() ?? 0) * 100
        let avgPct = samples.isEmpty ? 0 : (samples.reduce(0.0) { $0 + $1.total } / Double(samples.count)) * 100
        
        return VStack(spacing: 3) {
            HStack(spacing: 6) {
                Text("使用率趨勢")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                if let sample = inspected {
                    Text(String(format: "總 %.0f%% · 渲 %.0f%%", sample.total * 100, sample.renderer * 100))
                        .font(.system(size: 8.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.9))
                } else {
                    HStack(spacing: 6) {
                        legendDot(color: Self.totalColor, text: "總計")
                        legendDot(color: Self.rendererColor, text: "渲染")
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            GPULineChart(
                samples: samples,
                maxPoints: GPUDetailStore.maxHistoryCount,
                hoveredIndex: $hoveredChartIndex
            )
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            
            HStack {
                Text("\(GPUDetailStore.maxHistoryCount)s 前")
                Spacer()
                Text(String(format: "峰值 %.0f%% · 均 %.0f%%", peakPct, avgPct))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.65))
                Spacer()
                Text("現在")
            }
            .font(.system(size: 8))
            .foregroundStyle(.white.opacity(0.45))
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(vectorCardBackground(cornerRadius: 10))
    }
    
    private func legendDot(color: Color, text: String) -> some View {
        HStack(spacing: 3) {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
            Text(text)
                .font(.system(size: 8))
                .foregroundStyle(.white.opacity(0.65))
        }
    }
    
    // MARK: - Page 1 Right: GPU Memory (VRAM / Unified Memory) Card
    
    private var gpuMemoryCard: some View {
        let gpu = store.currentGPU
        let inUse = Double(gpu?.inUseMemory ?? 0)
        let alloc = Double(gpu?.allocMemory ?? 0)
        let maxWS = Double(gpu?.maxWorkingSetSize ?? 0)
        let denom = max(maxWS, max(alloc, 1))
        let inUseRatio = min(max(inUse / denom, 0), 1)
        let allocRatio = min(max(alloc / denom, 0), 1)
        let pct = maxWS > 0 ? min(100, (inUse / maxWS) * 100) : 0
        
        return VStack(spacing: 5) {
            HStack {
                Text("GPU 記憶體")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Text(maxWS > 0 ? String(format: "%.1f%%", pct) : "--")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(pct >= 85 ? .red : (pct >= 65 ? .orange : Color(red: 0.72, green: 0.56, blue: 1.0)))
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    VectorRoundedRect(cornerRadius: 3.5)
                        .fill(Self.vectorFill(.white, opacity: 0.09))
                    VectorRoundedRect(cornerRadius: 3.5)
                        .fill(Self.vectorFill(.blue, opacity: 0.45))
                        .frame(width: max(alloc > 0 ? 4 : 0, geo.size.width * allocRatio))
                    VectorRoundedRect(cornerRadius: 3.5)
                        .fill(
                            LinearGradient(
                                colors: [Self.totalColor, Self.rendererColor],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(inUse > 0 ? 4 : 0, geo.size.width * inUseRatio))
                }
            }
            .frame(height: 7)
            .padding(.horizontal, 8)
            
            VStack(spacing: 4) {
                compactInfoRow(dot: Self.totalColor, title: "使用中", value: formattedBytes(gpu?.inUseMemory), valueColor: .white)
                compactInfoRow(dot: .blue.opacity(0.8), title: "已配置", value: formattedBytes(gpu?.allocMemory), valueColor: .white.opacity(0.88))
                compactInfoRow(dot: .gray.opacity(0.6), title: "建議上限", value: formattedBytes(gpu?.maxWorkingSetSize), valueColor: .white.opacity(0.75))
            }
            .padding(.horizontal, 8)
            
            Spacer(minLength: 0)
            
            Button {
                pager.selectPage(1)
            } label: {
                HStack(spacing: 3) {
                    Text("左滑看程式與輸出")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 7.5, weight: .semibold))
                }
                .font(.system(size: 8))
                .foregroundStyle(.white.opacity(0.45))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(vectorCardBackground(cornerRadius: 10))
    }
    
    // MARK: - Page 2 Left: Active GPU Processes (2x4 Grid, Zero Scrolling)
    
    private var gpuProcessesGridCard: some View {
        let leftColumn = Array(store.topProcesses.prefix(4))
        let rightColumn = Array(store.topProcesses.dropFirst(4).prefix(4))
        
        return VStack(spacing: 4) {
            HStack {
                Button {
                    pager.selectPage(0)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.65))
                        .frame(width: 16, height: 15)
                        .background(
                            VectorRoundedRect(cornerRadius: 4)
                                .fill(Self.vectorFill(.white, opacity: 0.08))
                        )
                }
                .buttonStyle(.plain)
                
                Text("活躍 GPU 程式")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                
                Spacer()
                
                if copiedPIDFeedback {
                    Text("已複製 PID")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.green)
                } else {
                    Text("%GPU · 右鍵操作")
                        .font(.system(size: 8))
                        .foregroundStyle(.white.opacity(0.48))
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            if store.topProcesses.isEmpty {
                Spacer()
                Text("目前無活躍 GPU 程式")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
            } else {
                HStack(alignment: .top, spacing: 6) {
                    VStack(spacing: 3) {
                        ForEach(leftColumn) { proc in
                            gpuProcessRow(proc)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    
                    VStack(spacing: 3) {
                        ForEach(rightColumn) { proc in
                            gpuProcessRow(proc)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 7)
                .padding(.bottom, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(vectorCardBackground(cornerRadius: 10))
    }
    
    private func gpuProcessRow(_ proc: GPUDetailStore.ProcessItem) -> some View {
        let ratio = min(max(proc.usage / 100.0, 0), 1)
        let accent: Color = proc.usage >= 70 ? .red : (proc.usage >= 25 ? .orange : Self.totalColor)
        let isHovered = hoveredProcessPID == proc.pid
        
        return ZStack(alignment: .leading) {
            GeometryReader { geo in
                VectorRoundedRect(cornerRadius: 4)
                    .fill(Self.vectorFill(accent, opacity: isHovered ? 0.32 : 0.22))
                    .frame(width: geo.size.width * ratio)
            }
            
            HStack(spacing: 5) {
                Image(nsImage: proc.icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 13, height: 13)
                
                Text(proc.name)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)
                
                Spacer(minLength: 4)
                
                Text(String(format: "%.1f%%", proc.usage))
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(proc.usage >= 70 ? .red : (proc.usage >= 25 ? .orange : .white.opacity(0.9)))
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
        }
        .frame(height: 20.5)
        .background(
            VectorRoundedRect(cornerRadius: 4)
                .fill(Self.vectorFill(.white, opacity: isHovered ? 0.12 : 0.05))
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredProcessPID = proc.pid
            } else if hoveredProcessPID == proc.pid {
                hoveredProcessPID = nil
            }
        }
        .help("\(proc.name) (PID: \(proc.pid)) · 右鍵顯示操作選單")
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) {
                PowerMonitor.openActivityMonitor()
            }
        }
        .contextMenu {
            Button {
                revealProcessInFinder(proc)
            } label: {
                Label("在 Finder 中顯示", systemImage: "folder")
            }
            .disabled(proc.revealURL == nil)
            
            Button {
                copyProcessPID(proc.pid)
            } label: {
                Label("複製 PID (\(proc.pid))", systemImage: "doc.on.doc")
            }
            
            Button {
                PowerMonitor.openActivityMonitor()
            } label: {
                Label("開啟活動監視器", systemImage: "waveform.path.ecg")
            }
            
            Divider()
            
            Button(role: .destructive) {
                confirmAndForceQuit(proc)
            } label: {
                Label("強制結束「\(proc.name)」…", systemImage: "xmark.octagon")
            }
            .disabled(!proc.canForceQuit)
        }
    }
    
    // MARK: - Page 2 Right: Display & FPS Output Card
    
    private var displayOutputCard: some View {
        let info = store.displayInfo
        let fps = store.telemetry.swapFPS
        let maxHz = max(1, info.maxRefreshHz)
        let scanHz = store.telemetry.scanoutHz.map { Int($0.rounded()) } ?? maxHz
        let fpsRatio = min(max((fps ?? 0) / Double(maxHz), 0), 1)
        let resText = info.pixelWidth > 0 ? "\(info.pixelWidth)×\(info.pixelHeight)" : "--"
        let hdrText = info.supportsHDR ? "HDR · \(info.screenCount) 螢幕" : "SDR · \(info.screenCount) 螢幕"
        let chipText: String = {
            let model = store.currentGPU?.model ?? "Apple GPU"
            if let cores = store.currentGPU?.cores, cores > 0 {
                return "\(model) · \(cores)核"
            }
            return model
        }()
        
        return VStack(spacing: 4) {
            HStack {
                Text("畫面與幀率")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer()
                Text(maxHz >= 120 ? "ProMotion" : "\(maxHz) Hz")
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Self.tilerColor)
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            // Live FPS hero block
            VStack(spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(fps != nil ? "\(Int((fps ?? 0).rounded()))" : "--")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(fpsAccentColor(fps))
                    Text("FPS")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.55))
                    Spacer()
                    Text("掃描 \(scanHz) Hz")
                        .font(.system(size: 8.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.65))
                }
                
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        VectorRoundedRect(cornerRadius: 2.25)
                            .fill(Self.vectorFill(.white, opacity: 0.09))
                        VectorRoundedRect(cornerRadius: 2.25)
                            .fill(Self.vectorFill(fpsAccentColor(fps), opacity: 1.0))
                            .frame(width: max(fpsRatio > 0.01 ? 4 : 2, geo.size.width * fpsRatio))
                            .animation(.easeOut(duration: 0.25), value: fpsRatio)
                    }
                }
                .frame(height: 4.5)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                VectorRoundedRect(cornerRadius: 7)
                    .fill(Self.vectorFill(.white, opacity: 0.06))
            )
            .padding(.horizontal, 6)
            
            VStack(spacing: 3.5) {
                compactInfoRow(dot: .white.opacity(0.45), title: "解析度", value: resText, valueColor: .white.opacity(0.92))
                compactInfoRow(
                    dot: info.supportsHDR ? .orange : .gray.opacity(0.6),
                    title: "動態範圍",
                    value: hdrText,
                    valueColor: info.supportsHDR ? .orange : .white.opacity(0.82)
                )
                compactInfoRow(dot: Self.totalColor, title: "晶片", value: chipText, valueColor: .white.opacity(0.82))
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(vectorCardBackground(cornerRadius: 10))
    }
    
    private func compactInfoRow(dot: Color?, title: String, value: String, valueColor: Color) -> some View {
        HStack(spacing: 4) {
            if let dot {
                Circle()
                    .fill(dot)
                    .frame(width: 5, height: 5)
            }
            Text(title)
                .font(.system(size: 8.5))
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 9, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
    
    // MARK: - Context Menu Actions
    
    private func revealProcessInFinder(_ proc: GPUDetailStore.ProcessItem) {
        guard let url = proc.revealURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    
    private func copyProcessPID(_ pid: Int) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString("\(pid)", forType: .string)
        
        copyFeedbackWorkItem?.cancel()
        withAnimation(.easeInOut(duration: 0.15)) {
            copiedPIDFeedback = true
        }
        let work = DispatchWorkItem {
            withAnimation(.easeInOut(duration: 0.2)) {
                copiedPIDFeedback = false
            }
        }
        copyFeedbackWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }
    
    private func confirmAndForceQuit(_ proc: GPUDetailStore.ProcessItem) {
        guard proc.canForceQuit else { return }
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.icon = proc.icon
            alert.messageText = "強制結束「\(proc.name)」？"
            alert.informativeText = "PID: \(proc.pid)\n強制結束程式可能會導致尚未儲存的資料遺失。"
            
            let cancelBtn = alert.addButton(withTitle: "取消")
            cancelBtn.keyEquivalent = "\u{1b}"
            let forceBtn = alert.addButton(withTitle: "強制結束")
            forceBtn.hasDestructiveAction = true
            
            alert.window.level = NSWindow.Level(rawValue: 205)
            NSApp.activate(ignoringOtherApps: true)
            
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            self.executeForceQuit(proc)
        }
    }
    
    private func executeForceQuit(_ proc: GPUDetailStore.ProcessItem) {
        var terminated = false
        if let app = NSRunningApplication(processIdentifier: pid_t(proc.pid)) {
            terminated = app.forceTerminate()
        }
        if !terminated {
            let res = Darwin.kill(pid_t(proc.pid), SIGKILL)
            if res == 0 || errno == ESRCH {
                terminated = true
            } else if errno == EPERM {
                let errAlert = NSAlert()
                errAlert.alertStyle = .informational
                errAlert.icon = proc.icon
                errAlert.messageText = "無法強制結束「\(proc.name)」"
                errAlert.informativeText = "此行程（PID: \(proc.pid)）需要系統管理員權限，請改用「活動監視器」處理。"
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
                store.refreshProcessesNow()
            }
        }
    }
    
    // MARK: - Formatters & Colors
    
    private func formattedFrequency(_ mhz: Double?) -> String {
        guard let mhz, mhz.isFinite else { return "-- MHz" }
        if mhz <= 0.5 { return "待機" }
        if mhz >= 1000 {
            return String(format: "%.2f GHz", mhz / 1000.0)
        }
        return String(format: "%.0f MHz", mhz)
    }
    
    private func formattedPower(_ watts: Double?) -> String {
        guard let watts, watts.isFinite else { return "-- W" }
        if watts >= 100 {
            return String(format: "%.0f W", watts)
        }
        return String(format: "%.1f W", watts)
    }
    
    private func formattedFPS(_ fps: Double?) -> String {
        guard let fps, fps.isFinite else { return "-- FPS" }
        return "\(Int(fps.rounded())) FPS"
    }
    
    private func formattedBytes(_ bytes: UInt64?) -> String {
        guard let bytes, bytes > 0 else { return "--" }
        let gb = Double(bytes) / 1_073_741_824.0
        if gb >= 1.0 {
            return String(format: "%.2f GB", gb)
        }
        let mb = Double(bytes) / 1_048_576.0
        return String(format: "%.0f MB", mb)
    }
    
    private func powerColor(_ watts: Double?) -> Color {
        guard let watts else { return .white.opacity(0.6) }
        if watts >= 18 { return .red }
        if watts >= 8 { return .orange }
        return Color(red: 0.45, green: 0.92, blue: 0.65)
    }
    
    private func fpsAccentColor(_ fps: Double?) -> Color {
        guard let fps else { return .white.opacity(0.5) }
        if fps >= 55 { return Color(red: 0.45, green: 0.92, blue: 0.65) }
        if fps >= 24 { return Self.tilerColor }
        return .white.opacity(0.75)
    }
    
    private func tempColor(_ temp: Double) -> Color {
        if temp > 85 { return .red }
        if temp > 65 { return .orange }
        return .white
    }
    
    /// Uses a custom Path Shape + 2-stop LinearGradient so SwiftUI draws backgrounds directly
    /// in the RenderBox Metal display list instead of promoting solid RoundedRectangles to
    /// separate CALayers (which clip incorrectly during horizontal offset inside NSPanel).
    private func vectorCardBackground(cornerRadius: CGFloat) -> some View {
        VectorRoundedRect(cornerRadius: cornerRadius)
            .fill(Self.vectorFill(.gray, opacity: 0.20))
    }
    
    private static func vectorFill(_ color: Color, opacity: Double) -> LinearGradient {
        let top = min(1.0, opacity * 1.02)
        let bottom = max(0.0, opacity * 0.98)
        return LinearGradient(
            colors: [color.opacity(top), color.opacity(bottom)],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

private struct VectorRoundedRect: Shape {
    let cornerRadius: CGFloat
    
    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, min(rect.width, rect.height) * 0.5)
        return Path(roundedRect: rect, cornerRadius: r, style: .continuous)
    }
}

// MARK: - Pure Vector SwiftUI GPU Line Chart (No Offscreen Canvas Layer)

private struct GPULineChart: View {
    let samples: [GPUDetailStore.Sample]
    let maxPoints: Int
    @Binding var hoveredIndex: Int?
    
    private let totalLineColor = Color(red: 0.66, green: 0.46, blue: 1.0)
    private let rendererLineColor = Color(red: 1.0, green: 0.44, blue: 0.58)
    
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let stepX = w / CGFloat(max(1, maxPoints - 1))
            let startOffset = maxPoints - samples.count
            
            ZStack(alignment: .topLeading) {
                // Dashed 0% / 50% / 100% grid lines
                Path { path in
                    for level in [0.0, 0.5, 1.0] {
                        let y = h * (1.0 - level)
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: w, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 0.6, dash: [3, 3]))
                
                if !samples.isEmpty, w > 1, h > 1 {
                    // Total area + line
                    GPUSeriesAreaPath(samples: samples, maxPoints: maxPoints, series: .total)
                        .fill(
                            LinearGradient(
                                colors: [totalLineColor.opacity(0.35), totalLineColor.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    GPUSeriesLinePath(samples: samples, maxPoints: maxPoints, series: .total)
                        .stroke(totalLineColor, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                    
                    // Renderer area + line
                    GPUSeriesAreaPath(samples: samples, maxPoints: maxPoints, series: .renderer)
                        .fill(
                            LinearGradient(
                                colors: [rendererLineColor.opacity(0.24), rendererLineColor.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    GPUSeriesLinePath(samples: samples, maxPoints: maxPoints, series: .renderer)
                        .stroke(rendererLineColor.opacity(0.88), style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
                    
                    // Latest point glow + dot
                    if let latest = samples.last {
                        let lastX = CGFloat(startOffset + samples.count - 1) * stepX
                        let lastY = h * (1.0 - CGFloat(min(max(latest.total, 0), 1)))
                        Circle()
                            .fill(totalLineColor.opacity(0.35))
                            .frame(width: 9, height: 9)
                            .position(x: lastX, y: lastY)
                        Circle()
                            .fill(Color.white)
                            .frame(width: 4.4, height: 4.4)
                            .position(x: lastX, y: lastY)
                    }
                    
                    // Hover vertical scrubber
                    if let idx = hoveredIndex, samples.indices.contains(idx) {
                        let x = CGFloat(startOffset + idx) * stepX
                        let y = h * (1.0 - CGFloat(min(max(samples[idx].total, 0), 1)))
                        Rectangle()
                            .fill(Color.white.opacity(0.35))
                            .frame(width: 0.8, height: h)
                            .position(x: x, y: h * 0.5)
                        Circle()
                            .fill(Color.white)
                            .frame(width: 5.2, height: 5.2)
                            .position(x: x, y: y)
                    }
                }
                
                Text("100%")
                    .font(.system(size: 7, design: .rounded))
                    .foregroundStyle(.white.opacity(0.38))
                    .offset(x: 2, y: 0)
                
                Text("50%")
                    .font(.system(size: 7, design: .rounded))
                    .foregroundStyle(.white.opacity(0.38))
                    .offset(x: 2, y: max(0, h * 0.5 - 8))
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    guard !samples.isEmpty, w > 0 else {
                        hoveredIndex = nil
                        return
                    }
                    let slot = Int((location.x / stepX).rounded())
                    let idx = slot - startOffset
                    if samples.indices.contains(idx) {
                        if hoveredIndex != idx { hoveredIndex = idx }
                    } else {
                        hoveredIndex = nil
                    }
                case .ended:
                    hoveredIndex = nil
                }
            }
        }
    }
}

private enum GPUChartSeries: Sendable {
    case total
    case renderer
    
    func value(in sample: GPUDetailStore.Sample) -> Double {
        switch self {
        case .total: return sample.total
        case .renderer: return sample.renderer
        }
    }
}

private struct GPUSeriesLinePath: Shape {
    let samples: [GPUDetailStore.Sample]
    let maxPoints: Int
    let series: GPUChartSeries
    
    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard !samples.isEmpty, rect.width > 1, rect.height > 1 else { return path }
        let stepX = rect.width / CGFloat(max(1, maxPoints - 1))
        let startOffset = maxPoints - samples.count
        for (i, s) in samples.enumerated() {
            let x = CGFloat(startOffset + i) * stepX
            let v = min(max(series.value(in: s), 0), 1)
            let y = rect.height * (1.0 - CGFloat(v))
            if i == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        return path
    }
}

private struct GPUSeriesAreaPath: Shape {
    let samples: [GPUDetailStore.Sample]
    let maxPoints: Int
    let series: GPUChartSeries
    
    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard !samples.isEmpty, rect.width > 1, rect.height > 1 else { return path }
        let stepX = rect.width / CGFloat(max(1, maxPoints - 1))
        let startOffset = maxPoints - samples.count
        for (i, s) in samples.enumerated() {
            let x = CGFloat(startOffset + i) * stepX
            let v = min(max(series.value(in: s), 0), 1)
            let y = rect.height * (1.0 - CGFloat(v))
            if i == 0 {
                path.move(to: CGPoint(x: x, y: rect.height))
                path.addLine(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        let lastX = CGFloat(startOffset + samples.count - 1) * stepX
        path.addLine(to: CGPoint(x: lastX, y: rect.height))
        path.closeSubpath()
        return path
    }
}
