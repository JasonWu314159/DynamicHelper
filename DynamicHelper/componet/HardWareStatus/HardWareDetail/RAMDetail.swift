//
//  RAMDetail.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/9/29.
//

import SwiftUI
import AppKit

// MARK: - Persistent RAM Detail Store

final class RAMDetailStore: ObservableObject {
    static let shared = RAMDetailStore()
    
    struct Sample: Equatable, Sendable {
        let usedRatio: Double
        let compressedRatio: Double
        let usedGB: Double
        let compressedGB: Double
    }
    
    struct ProcessItem: Identifiable {
        let id: Int
        let pid: Int
        let name: String
        let bytes: Double
        let icon: NSImage
        let revealURL: URL?
        let canForceQuit: Bool
    }
    
    static let maxHistoryCount = 60
    
    @Published private(set) var ramUsage: RAM_Usage? = nil
    @Published private(set) var history: [Sample] = []
    @Published private(set) var topProcesses: [ProcessItem] = []
    @Published private(set) var swapInPerSec: Double = 0
    @Published private(set) var swapOutPerSec: Double = 0
    
    private let workerQueue = DispatchQueue(label: "com.jason.DynamicHelper.RAMDetailQueue", qos: .utility)
    private var timer: Timer?
    private var isUpdating = false
    private var tickCount: Int = 0
    private var prevSwap: (ins: Int64, outs: Int64, time: TimeInterval)? = nil
    private var iconCache: [Int: NSImage] = [:]
    private var urlCache: [Int: URL] = [:]
    private let selfPID = Int(ProcessInfo.processInfo.processIdentifier)
    
    private init() {}
    
    func startMonitoring() {
        stopMonitoring()
        tickCount = 0
        refresh(includeProcesses: true)
        let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !IslandTypeManager.shared.checkNowIslandTypeIs(.Hardware) || StatusModel.shared.nowType != .RAM {
                self.stopMonitoring()
                return
            }
            self.tickCount += 1
            self.refresh(includeProcesses: self.tickCount % 2 == 0)
        }
        t.tolerance = 0.1
        timer = t
    }
    
    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }
    
    func refreshProcessesNow() {
        workerQueue.async { [weak self] in
            guard let self else { return }
            let raw = RAMProcessReader.shared.read()
            DispatchQueue.main.async {
                self.applyProcesses(raw)
            }
        }
    }
    
    private func refresh(includeProcesses: Bool) {
        guard !isUpdating else { return }
        isUpdating = true
        
        workerQueue.async { [weak self] in
            guard let self else { return }
            let usage = RAMStateMonitor.shared.read()
            let now = ProcessInfo.processInfo.systemUptime
            var inRate: Double = 0
            var outRate: Double = 0
            if let usage {
                if let prev = self.prevSwap {
                    let elapsed = now - prev.time
                    if elapsed > 0.1 && elapsed < 10.0 {
                        inRate = Double(max(0, usage.swapins - prev.ins)) / elapsed
                        outRate = Double(max(0, usage.swapouts - prev.outs)) / elapsed
                    }
                }
                self.prevSwap = (usage.swapins, usage.swapouts, now)
            }
            
            let rawProcs: [TopProcess]? = includeProcesses ? RAMProcessReader.shared.read() : nil
            
            DispatchQueue.main.async {
                self.isUpdating = false
                self.ramUsage = usage
                self.swapInPerSec = inRate
                self.swapOutPerSec = outRate
                
                if let usage, usage.total > 0 {
                    let usedRatio = min(max(usage.used / usage.total, 0), 1)
                    let compRatio = min(max(usage.compressed / usage.total, 0), 1)
                    let sample = Sample(
                        usedRatio: usedRatio,
                        compressedRatio: compRatio,
                        usedGB: usage.used / 1_073_741_824.0,
                        compressedGB: usage.compressed / 1_073_741_824.0
                    )
                    self.history.append(sample)
                    if self.history.count > Self.maxHistoryCount {
                        self.history.removeFirst(self.history.count - Self.maxHistoryCount)
                    }
                }
                
                if let rawProcs {
                    self.applyProcesses(rawProcs)
                }
            }
        }
    }
    
    private func applyProcesses(_ rawProcs: [TopProcess]) {
        var activePIDs = Set<Int>()
        self.topProcesses = rawProcs.prefix(8).map { proc in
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
                let resolvedURL = HardwareProcessActions.resolveURL(pid: proc.pid, runningApp: runningApp)
                if let resolvedURL {
                    self.urlCache[proc.pid] = resolvedURL
                }
                revealURL = resolvedURL
            }
            
            return ProcessItem(
                id: proc.pid,
                pid: proc.pid,
                name: proc.name,
                bytes: max(0, proc.usage),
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
}

// MARK: - RAM Detail View (2 Full-Width Swipeable Pages, Zero ScrollView)

struct RAMDetail: View {
    @ObservedObject private var store = RAMDetailStore.shared
    @StateObject private var pager = HardwarePageSwipeController(pageCount: 2)
    
    @State private var hoveredChartIndex: Int? = nil
    @State private var hoveredProcessPID: Int? = nil
    @State private var copiedPIDFeedback: Bool = false
    @State private var copyFeedbackWorkItem: DispatchWorkItem? = nil
    
    private static let appColor = Color(red: 0.28, green: 0.66, blue: 1.0)
    private static let wiredColor = Color(red: 1.0, green: 0.38, blue: 0.44)
    private static let compressedColor = Color(red: 1.0, green: 0.64, blue: 0.24)
    private static let cacheColor = Color(red: 0.68, green: 0.48, blue: 1.0)
    private static let normalGreen = Color(red: 0.34, green: 0.88, blue: 0.60)
    
    var body: some View {
        HardwareTwoPageContainer(
            pager: pager,
            accentColor: pressureAccentColor(),
            page1Title: "壓力與結構",
            page2Title: "程式與細項"
        ) {
            pageOnePressureAndSwap
        } page2: {
            pageTwoProcessesAndDetails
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
    
    // MARK: - Page 1: Pressure + Structure Bar | 60s Trend | Swap Summary
    
    private var pageOnePressureAndSwap: some View {
        HStack(spacing: 8) {
            ramStructureCard
                .frame(width: 156)
            
            ramHistoryChartCard
                .frame(maxWidth: .infinity)
            
            swapAndSummaryCard
                .frame(width: 160)
        }
    }
    
    // MARK: - Page 2: Top 8 RAM Processes (2x4 Grid) | Detailed Breakdown
    
    private var pageTwoProcessesAndDetails: some View {
        HStack(spacing: 8) {
            ramProcessesGridCard
                .frame(maxWidth: .infinity)
            
            ramDetailsCard
                .frame(width: 186)
        }
    }
    
    // MARK: - Page 1 Left: Pressure + Multi-Segment Breakdown Card
    
    private var ramStructureCard: some View {
        let u = store.ramUsage
        let total = max(1.0, u?.total ?? 1.0)
        let usedPct = min(max((u?.used ?? 0) / total, 0), 1)
        let appFrac = min(max((u?.app ?? 0) / total, 0), 1)
        let wiredFrac = min(max((u?.wired ?? 0) / total, 0), 1)
        let compFrac = min(max((u?.compressed ?? 0) / total, 0), 1)
        let cacheFrac = min(max((u?.cache ?? 0) / total, 0), max(0, 1 - appFrac - wiredFrac - compFrac))
        let pressureCol = pressureAccentColor()
        
        return VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text("RAM")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.65))
                Text(String(format: "%.0f%%", usedPct * 100))
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                Spacer(minLength: 2)
                Text(pressureLabel())
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(pressureCol)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        HardwareVectorRoundedRect(cornerRadius: 4)
                            .fill(HardwareVectorStyle.fill(pressureCol, opacity: 0.20))
                    )
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            // 4-segment stacked structure bar
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    HardwareVectorRoundedRect(cornerRadius: 3.5)
                        .fill(HardwareVectorStyle.fill(.white, opacity: 0.09))
                    HStack(spacing: 1) {
                        if appFrac > 0.005 {
                            HardwareVectorRoundedRect(cornerRadius: 2)
                                .fill(HardwareVectorStyle.fill(Self.appColor, opacity: 0.95))
                                .frame(width: max(2, w * appFrac))
                        }
                        if wiredFrac > 0.005 {
                            HardwareVectorRoundedRect(cornerRadius: 2)
                                .fill(HardwareVectorStyle.fill(Self.wiredColor, opacity: 0.95))
                                .frame(width: max(2, w * wiredFrac))
                        }
                        if compFrac > 0.005 {
                            HardwareVectorRoundedRect(cornerRadius: 2)
                                .fill(HardwareVectorStyle.fill(Self.compressedColor, opacity: 0.95))
                                .frame(width: max(2, w * compFrac))
                        }
                        if cacheFrac > 0.005 {
                            HardwareVectorRoundedRect(cornerRadius: 2)
                                .fill(HardwareVectorStyle.fill(Self.cacheColor, opacity: 0.65))
                                .frame(width: max(2, w * cacheFrac))
                        }
                    }
                }
            }
            .frame(height: 7.5)
            .padding(.horizontal, 8)
            
            VStack(spacing: 3) {
                compactInfoRow(dot: Self.appColor, title: "App", value: formattedGB(u?.app), valueColor: .white.opacity(0.92))
                compactInfoRow(dot: Self.wiredColor, title: "固定", value: formattedGB(u?.wired), valueColor: .white.opacity(0.88))
                compactInfoRow(dot: Self.compressedColor, title: "壓縮", value: formattedGB(u?.compressed), valueColor: .white.opacity(0.88))
                compactInfoRow(dot: Self.cacheColor, title: "快取", value: formattedGB(u?.cache), valueColor: .white.opacity(0.75))
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HardwareVectorStyle.cardBackground(cornerRadius: 10))
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) {
                PowerMonitor.openActivityMonitor()
            }
        }
    }
    
    // MARK: - Page 1 Middle: 60s Memory Usage & Compression Trend
    
    private var ramHistoryChartCard: some View {
        let samples = store.history
        let inspected: RAMDetailStore.Sample? = {
            guard let idx = hoveredChartIndex, samples.indices.contains(idx) else { return nil }
            return samples[idx]
        }()
        let lineColor = pressureAccentColor()
        let freeText = formattedGB(store.ramUsage?.free)
        let totalText = formattedTotalGB(store.ramUsage?.total)
        
        return VStack(spacing: 3) {
            HStack(spacing: 6) {
                Text("記憶體趨勢")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                if let s = inspected {
                    Text(String(format: "用 %.1fG · 壓 %.1fG", s.usedGB, s.compressedGB))
                        .font(.system(size: 8.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.9))
                } else {
                    HStack(spacing: 6) {
                        legendDot(color: lineColor, text: "已用")
                        legendDot(color: Self.compressedColor, text: "壓縮")
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            RAMLineChart(
                samples: samples,
                maxPoints: RAMDetailStore.maxHistoryCount,
                primaryColor: lineColor,
                hoveredIndex: $hoveredChartIndex
            )
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            
            HStack {
                Text("\(RAMDetailStore.maxHistoryCount)s 前")
                Spacer()
                Text("可用 \(freeText) / \(totalText)")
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
        .background(HardwareVectorStyle.cardBackground(cornerRadius: 10))
    }
    
    // MARK: - Page 1 Right: Swap & Summary Card
    
    private var swapAndSummaryCard: some View {
        let u = store.ramUsage
        let swapUsed = u?.swap.used ?? 0
        let swapTotal = u?.swap.total ?? 0
        let swapRatio = swapTotal > 0 ? min(max(swapUsed / swapTotal, 0), 1) : 0
        let swapColor: Color = swapUsed >= 4 * 1_073_741_824 ? .red : (swapUsed >= 1_073_741_824 ? .orange : Self.normalGreen)
        let pageRate = Int((store.swapInPerSec + store.swapOutPerSec).rounded())
        
        return VStack(spacing: 4.5) {
            HStack {
                Text("Swap 交換")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer()
                Text(swapUsed > 10_485_760 ? "使用中" : "極低")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(swapColor)
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    HardwareVectorRoundedRect(cornerRadius: 3)
                        .fill(HardwareVectorStyle.fill(.white, opacity: 0.09))
                    HardwareVectorRoundedRect(cornerRadius: 3)
                        .fill(HardwareVectorStyle.fill(swapColor, opacity: 0.92))
                        .frame(width: max(swapUsed > 0 ? 4 : 0, geo.size.width * swapRatio))
                }
            }
            .frame(height: 6.5)
            .padding(.horizontal, 8)
            
            VStack(spacing: 3.5) {
                compactInfoRow(dot: swapColor, title: "已用 Swap", value: formattedGB(swapUsed), valueColor: .white.opacity(0.92))
                compactInfoRow(dot: .gray.opacity(0.6), title: "總配置", value: formattedGB(swapTotal), valueColor: .white.opacity(0.8))
                compactInfoRow(dot: Self.compressedColor, title: "換頁頻率", value: "\(pageRate) 頁/s", valueColor: .white.opacity(0.82))
            }
            .padding(.horizontal, 8)
            
            Spacer(minLength: 0)
            
            Button {
                pager.selectPage(1)
            } label: {
                HStack(spacing: 3) {
                    Text("左滑看程式與細項")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 7.5, weight: .semibold))
                }
                .font(.system(size: 7.5))
                .foregroundStyle(.white.opacity(0.45))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HardwareVectorStyle.cardBackground(cornerRadius: 10))
    }
    
    // MARK: - Page 2 Left: Top 8 RAM Processes (2x4 Grid, Zero ScrollView)
    
    private var ramProcessesGridCard: some View {
        let leftCol = Array(store.topProcesses.prefix(4))
        let rightCol = Array(store.topProcesses.dropFirst(4).prefix(4))
        let maxBytes = max(256 * 1_048_576.0, store.topProcesses.map(\.bytes).max() ?? 1)
        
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
                            HardwareVectorRoundedRect(cornerRadius: 4)
                                .fill(HardwareVectorStyle.fill(.white, opacity: 0.08))
                        )
                }
                .buttonStyle(.plain)
                
                Text("高記憶體程式")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                
                Spacer()
                
                if copiedPIDFeedback {
                    Text("已複製 PID")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(Self.normalGreen)
                } else {
                    Text("記憶體 · 右鍵操作")
                        .font(.system(size: 8))
                        .foregroundStyle(.white.opacity(0.48))
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            if store.topProcesses.isEmpty {
                Spacer()
                Text("讀取中…")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
            } else {
                HStack(alignment: .top, spacing: 6) {
                    VStack(spacing: 3) {
                        ForEach(leftCol) { proc in
                            ramProcessRow(proc, maxBytes: maxBytes)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    
                    VStack(spacing: 3) {
                        ForEach(rightCol) { proc in
                            ramProcessRow(proc, maxBytes: maxBytes)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 7)
                .padding(.bottom, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(HardwareVectorStyle.cardBackground(cornerRadius: 10))
    }
    
    private func ramProcessRow(_ proc: RAMDetailStore.ProcessItem, maxBytes: Double) -> some View {
        let ratio = min(max(proc.bytes / maxBytes, 0), 1)
        let accent: Color = proc.bytes >= 2 * 1_073_741_824 ? .orange : Self.appColor
        let isHovered = hoveredProcessPID == proc.pid
        
        return ZStack(alignment: .leading) {
            GeometryReader { geo in
                HardwareVectorRoundedRect(cornerRadius: 4)
                    .fill(HardwareVectorStyle.fill(accent, opacity: isHovered ? 0.30 : 0.22))
                    .frame(width: max(3, geo.size.width * ratio))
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
                
                Text(formattedGB(proc.bytes))
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(proc.bytes >= 2 * 1_073_741_824 ? .orange : .white.opacity(0.9))
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
        }
        .frame(height: 20.5)
        .background(
            HardwareVectorRoundedRect(cornerRadius: 4)
                .fill(HardwareVectorStyle.fill(.white, opacity: isHovered ? 0.12 : 0.05))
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
                HardwareProcessActions.revealInFinder(proc.revealURL)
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
                HardwareProcessActions.confirmAndForceQuit(pid: proc.pid, name: proc.name, icon: proc.icon) {
                    store.refreshProcessesNow()
                }
            } label: {
                Label("強制結束「\(proc.name)」…", systemImage: "xmark.octagon")
            }
            .disabled(!proc.canForceQuit)
        }
    }
    
    // MARK: - Page 2 Right: Detailed Memory Counters
    
    private var ramDetailsCard: some View {
        let u = store.ramUsage
        let pressureCol = pressureAccentColor()
        
        return VStack(spacing: 4.5) {
            HStack {
                Text("記憶體細項")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer()
                Text(formattedTotalGB(u?.total))
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Self.appColor)
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            VStack(spacing: 4) {
                compactInfoRow(dot: Self.appColor, title: "活躍 Active", value: formattedGB(u?.active), valueColor: .white.opacity(0.92))
                compactInfoRow(dot: .white.opacity(0.45), title: "非活躍", value: formattedGB(u?.inactive), valueColor: .white.opacity(0.82))
                compactInfoRow(dot: Self.normalGreen, title: "剩餘可用", value: formattedGB(u?.free), valueColor: Self.normalGreen)
                compactInfoRow(dot: Self.compressedColor, title: "Swap 累計", value: formattedGB(u?.swap.used), valueColor: .white.opacity(0.85))
                compactInfoRow(dot: pressureCol, title: "壓力等級", value: pressureLabel(), valueColor: pressureCol)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(HardwareVectorStyle.cardBackground(cornerRadius: 10))
    }
    
    // MARK: - Helpers
    
    private func legendDot(color: Color, text: String) -> some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text).font(.system(size: 8)).foregroundStyle(.white.opacity(0.65))
        }
    }
    
    private func compactInfoRow(dot: Color?, title: String, value: String, valueColor: Color) -> some View {
        HStack(spacing: 4) {
            if let dot { Circle().fill(dot).frame(width: 5, height: 5) }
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
        }
    }
    
    private func copyProcessPID(_ pid: Int) {
        HardwareProcessActions.copyToPasteboard("\(pid)")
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
    
    private func pressureAccentColor() -> Color {
        switch store.ramUsage?.pressure.value {
        case .critical: return .red
        case .warning: return .orange
        default: return Self.normalGreen
        }
    }
    
    private func pressureLabel() -> String {
        switch store.ramUsage?.pressure.value {
        case .critical: return "危急"
        case .warning: return "偏高"
        default: return "正常"
        }
    }
    
    private func formattedGB(_ bytes: Double?) -> String {
        guard let bytes, bytes.isFinite, bytes >= 0 else { return "--" }
        let gb = bytes / 1_073_741_824.0
        if gb >= 1.0 { return String(format: "%.2f GB", gb) }
        let mb = bytes / 1_048_576.0
        return String(format: "%.0f MB", mb)
    }
    
    private func formattedTotalGB(_ bytes: Double?) -> String {
        guard let bytes, bytes > 0 else { return "--" }
        let gb = bytes / 1_073_741_824.0
        return String(format: "%.0f GB", gb.rounded())
    }
}

// MARK: - Pure Vector RAM Line Chart

private enum RAMChartSeries: Sendable {
    case used
    case compressed
    
    func value(in sample: RAMDetailStore.Sample) -> Double {
        switch self {
        case .used: return sample.usedRatio
        case .compressed: return sample.compressedRatio
        }
    }
}

private struct RAMLineChart: View {
    let samples: [RAMDetailStore.Sample]
    let maxPoints: Int
    let primaryColor: Color
    @Binding var hoveredIndex: Int?
    
    private let compressedColor = Color(red: 1.0, green: 0.64, blue: 0.24)
    
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let stepX = w / CGFloat(max(1, maxPoints - 1))
            let startOffset = maxPoints - samples.count
            
            ZStack(alignment: .topLeading) {
                Path { path in
                    for level in [0.0, 0.5, 1.0] {
                        let y = h * (1.0 - level)
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: w, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 0.6, dash: [3, 3]))
                
                if !samples.isEmpty, w > 1, h > 1 {
                    RAMSeriesAreaPath(samples: samples, maxPoints: maxPoints, series: .used)
                        .fill(
                            LinearGradient(
                                colors: [primaryColor.opacity(0.32), primaryColor.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    RAMSeriesLinePath(samples: samples, maxPoints: maxPoints, series: .used)
                        .stroke(primaryColor, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                    
                    RAMSeriesAreaPath(samples: samples, maxPoints: maxPoints, series: .compressed)
                        .fill(
                            LinearGradient(
                                colors: [compressedColor.opacity(0.28), compressedColor.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    RAMSeriesLinePath(samples: samples, maxPoints: maxPoints, series: .compressed)
                        .stroke(compressedColor.opacity(0.9), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                    
                    if let latest = samples.last {
                        let lastX = CGFloat(startOffset + samples.count - 1) * stepX
                        let lastY = h * (1.0 - CGFloat(min(max(latest.usedRatio, 0), 1)))
                        Circle().fill(primaryColor.opacity(0.35)).frame(width: 9, height: 9).position(x: lastX, y: lastY)
                        Circle().fill(Color.white).frame(width: 4.4, height: 4.4).position(x: lastX, y: lastY)
                    }
                    
                    if let idx = hoveredIndex, samples.indices.contains(idx) {
                        let x = CGFloat(startOffset + idx) * stepX
                        let y = h * (1.0 - CGFloat(min(max(samples[idx].usedRatio, 0), 1)))
                        Rectangle().fill(Color.white.opacity(0.35)).frame(width: 0.8, height: h).position(x: x, y: h * 0.5)
                        Circle().fill(Color.white).frame(width: 5.2, height: 5.2).position(x: x, y: y)
                    }
                }
                
                Text("100%").font(.system(size: 7, design: .rounded)).foregroundStyle(.white.opacity(0.38)).offset(x: 2, y: 0)
                Text("50%").font(.system(size: 7, design: .rounded)).foregroundStyle(.white.opacity(0.38)).offset(x: 2, y: max(0, h * 0.5 - 8))
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    guard !samples.isEmpty, w > 0 else { hoveredIndex = nil; return }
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

private struct RAMSeriesLinePath: Shape {
    let samples: [RAMDetailStore.Sample]
    let maxPoints: Int
    let series: RAMChartSeries
    
    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard !samples.isEmpty, rect.width > 1, rect.height > 1 else { return path }
        let stepX = rect.width / CGFloat(max(1, maxPoints - 1))
        let startOffset = maxPoints - samples.count
        for (i, s) in samples.enumerated() {
            let x = CGFloat(startOffset + i) * stepX
            let v = min(max(series.value(in: s), 0), 1)
            let y = rect.height * (1.0 - CGFloat(v))
            if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
            else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        return path
    }
}

private struct RAMSeriesAreaPath: Shape {
    let samples: [RAMDetailStore.Sample]
    let maxPoints: Int
    let series: RAMChartSeries
    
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
