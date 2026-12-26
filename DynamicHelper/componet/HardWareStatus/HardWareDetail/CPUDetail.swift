//
//  CPUDetail.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/9/28.
//

import SwiftUI
import AppKit
import Darwin

// MARK: - Persistent CPU Detail Store

final class CPUDetailStore: ObservableObject {
    static let shared = CPUDetailStore()
    
    struct Sample: Equatable {
        let total: Double
        let system: Double
        let user: Double
    }
    
    struct CoreDescriptor: Identifiable, Equatable {
        let id: Int          // logical CPU index in usagePerCore
        let type: coreType   // .efficiency, .performance, .unknown
        let label: String    // e.g. "E1", "P1", "C1"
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
    
    static let maxHistoryCount = 60
    
    @Published private(set) var cpuLoad: CPU_Load = CPU_Load()
    @Published private(set) var history: [Sample] = []
    @Published private(set) var topProcesses: [ProcessItem] = []
    @Published private(set) var cpuTemperature: Double? = nil
    @Published private(set) var cpuFrequency: CPU_Frequency? = nil
    @Published private(set) var cpuPowerWatts: Double? = nil
    
    let coreDescriptors: [CoreDescriptor]
    let hasHybridCores: Bool
    
    private let workerQueue = DispatchQueue(label: "com.jason.DynamicHelper.CPUDetailQueue", qos: .utility)
    private var timer: Timer?
    private var isUpdating = false
    private var tickCount: Int = 0
    private var iconCache: [Int: NSImage] = [:]
    private var urlCache: [Int: URL] = [:]
    private let selfPID = Int(ProcessInfo.processInfo.processIdentifier)
    
    private init() {
        let (descriptors, hybrid) = Self.buildCoreDescriptors()
        self.coreDescriptors = descriptors
        self.hasHybridCores = hybrid
    }
    
    private static func buildCoreDescriptors() -> ([CoreDescriptor], Bool) {
        if let rawCores = SystemKit.shared.device.info.cpu?.cores, !rawCores.isEmpty {
            let valid = rawCores.filter { $0.id >= 0 }
            let eCores = valid.filter { $0.type == .efficiency }.sorted { $0.id < $1.id }
            let pCores = valid.filter { $0.type == .performance }.sorted { $0.id < $1.id }
            let otherCores = valid.filter { $0.type == .unknown }.sorted { $0.id < $1.id }
            
            var result: [CoreDescriptor] = []
            for (idx, c) in eCores.enumerated() {
                result.append(CoreDescriptor(id: Int(c.id), type: .efficiency, label: "E\(idx + 1)"))
            }
            for (idx, c) in pCores.enumerated() {
                result.append(CoreDescriptor(id: Int(c.id), type: .performance, label: "P\(idx + 1)"))
            }
            for (idx, c) in otherCores.enumerated() {
                result.append(CoreDescriptor(id: Int(c.id), type: .unknown, label: "C\(idx + 1)"))
            }
            if !result.isEmpty {
                return (result, !eCores.isEmpty && !pCores.isEmpty)
            }
        }
        
        let logicalCount = max(1, Int(ProcessInfo.processInfo.processorCount))
        let fallback = (0..<logicalCount).map { CoreDescriptor(id: $0, type: .unknown, label: "C\($0 + 1)") }
        return (fallback, false)
    }
    
    func startMonitoring() {
        stopMonitoring()
        tickCount = 0
        refresh(includeProcesses: true)
        let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !IslandTypeManager.shared.checkNowIslandTypeIs(.Hardware) || StatusModel.shared.nowType != .CPU {
                self.stopMonitoring()
                return
            }
            self.tickCount += 1
            // 每秒更新 CPU 核心、折線圖、頻率與功耗；每 2 秒更新高耗能程式清單（降低 /bin/ps 負擔）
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
            let rawProcesses = CPUProcessReader.shared.read()
            DispatchQueue.main.async {
                self.applyProcesses(rawProcesses)
            }
        }
    }
    
    private func refresh(includeProcesses: Bool) {
        guard !isUpdating else { return }
        isUpdating = true
        
        workerQueue.async { [weak self] in
            guard let self else { return }
            let load = CPULoadReader.shared.read() ?? CPU_Load()
            let telemetry = FrequencyReader.shared.readTelemetry(cpuLoad: load)
            let temp = TemperatureReader.shared.read()
            let rawProcesses: [TopProcess]? = includeProcesses ? CPUProcessReader.shared.read() : nil
            
            DispatchQueue.main.async {
                self.isUpdating = false
                self.cpuLoad = load
                self.cpuTemperature = temp
                if let freq = telemetry.frequency {
                    self.cpuFrequency = freq
                }
                if let watts = telemetry.cpuPowerWatts {
                    self.cpuPowerWatts = watts
                }
                
                let sample = Sample(
                    total: min(max(load.totalUsage, 0), 1),
                    system: min(max(load.systemLoad, 0), 1),
                    user: min(max(load.userLoad, 0), 1)
                )
                self.history.append(sample)
                if self.history.count > Self.maxHistoryCount {
                    self.history.removeFirst(self.history.count - Self.maxHistoryCount)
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

// MARK: - CPU Detail View

struct CPUDetail: View {
    @ObservedObject private var store = CPUDetailStore.shared
    @State private var hoveredChartIndex: Int? = nil
    @State private var hoveredCoreIndex: Int? = nil
    @State private var isHoveringFreq: Bool = false
    @State private var hoveredProcessPID: Int? = nil
    @State private var copiedPIDFeedback: Bool = false
    @State private var copyFeedbackWorkItem: DispatchWorkItem? = nil
    
    private static let eCoreColor = Color(red: 0.20, green: 0.82, blue: 0.68)
    private static let pCoreColor = Color(red: 0.30, green: 0.64, blue: 1.0)
    
    var body: some View {
        HStack(spacing: 8) {
            cpuCoresAndTelemetryCard
                .frame(width: 152)
            
            cpuHistoryChartCard
                .frame(maxWidth: .infinity)
            
            topProcessesCard
                .frame(width: 166)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 5)
        .onAppear {
            store.startMonitoring()
        }
        .onDisappear {
            copyFeedbackWorkItem?.cancel()
            copyFeedbackWorkItem = nil
            store.stopMonitoring()
        }
    }
    
    // MARK: - Left: Per-Core Bars + Frequency & Power Card
    
    private var cpuCoresAndTelemetryCard: some View {
        let total = min(max(store.cpuLoad.totalUsage, 0), 1)
        let system = min(max(store.cpuLoad.systemLoad, 0), 1)
        let user = min(max(store.cpuLoad.userLoad, 0), 1 - system)
        let perCore = store.cpuLoad.usagePerCore
        let descriptors = activeCoreDescriptors(for: perCore)
        
        return VStack(spacing: 4) {
            // Header: total CPU / hovered core / hovered P·E frequency
            leftCardHeader(total: total, perCore: perCore, descriptors: descriptors)
                .padding(.horizontal, 8)
                .padding(.top, 5)
            
            // Per-Core vertical bar chart
            CPUPerCoreBarChart(
                descriptors: descriptors,
                usagePerCore: perCore,
                hoveredSlot: $hoveredCoreIndex
            )
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            
            // Real-time Frequency & Power mini tiles
            HStack(spacing: 4) {
                telemetryTile(
                    title: "頻率",
                    value: formattedFrequency(store.cpuFrequency),
                    accent: Color(red: 0.44, green: 0.82, blue: 1.0)
                )
                .onHover { isHoveringFreq = $0 }
                
                telemetryTile(
                    title: "功耗",
                    value: formattedPower(store.cpuPowerWatts),
                    accent: powerColor(store.cpuPowerWatts)
                )
            }
            .padding(.horizontal, 6)
            
            // Bottom micro row: System/User breakdown + Temperature
            HStack(spacing: 4) {
                HStack(spacing: 2.5) {
                    Circle().fill(.red).frame(width: 4.5, height: 4.5)
                    Text(String(format: "系%.0f%%", system * 100))
                }
                HStack(spacing: 2.5) {
                    Circle().fill(.blue).frame(width: 4.5, height: 4.5)
                    Text(String(format: "用%.0f%%", user * 100))
                }
                Spacer(minLength: 2)
                if let temp = store.cpuTemperature, temp > 0 {
                    Text(String(format: "%.0fºC", temp))
                        .foregroundStyle(tempColor(temp))
                        .fontWeight(.semibold)
                }
            }
            .font(.system(size: 8.5, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            Color.gray.opacity(0.2)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        )
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) {
                PowerMonitor.openActivityMonitor()
            }
        }
    }
    
    @ViewBuilder
    private func leftCardHeader(
        total: Double,
        perCore: [Double],
        descriptors: [CPUDetailStore.CoreDescriptor]
    ) -> some View {
        if let slot = hoveredCoreIndex, descriptors.indices.contains(slot) {
            let core = descriptors[slot]
            let usage = perCore.indices.contains(core.id) ? min(max(perCore[core.id], 0), 1) : 0
            let dotColor: Color = core.type == .efficiency ? Self.eCoreColor : Self.pCoreColor
            HStack(spacing: 4) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 5.5, height: 5.5)
                Text(core.label)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.9))
                Text(String(format: "%.0f%%", usage * 100))
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(usage >= 0.85 ? .red : (usage >= 0.65 ? .orange : .white))
                Spacer(minLength: 2)
                Text(String(format: "總 %.0f%%", total * 100))
                    .font(.system(size: 8.5, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.55))
            }
        } else if isHoveringFreq,
                  let freq = store.cpuFrequency,
                  freq.pCore > 0, freq.eCore > 0 {
            HStack(spacing: 4) {
                Text(String(format: "P %.2f · E %.2f GHz", freq.pCore / 1000.0, freq.eCore / 1000.0))
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color(red: 0.44, green: 0.82, blue: 1.0))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
        } else {
            HStack(spacing: 4) {
                Text("CPU")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.65))
                Text(String(format: "%.1f%%", total * 100))
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(total >= 0.85 ? .red : (total >= 0.65 ? .orange : .white))
                Spacer(minLength: 2)
                if store.hasHybridCores {
                    HStack(spacing: 4) {
                        legendDot(color: Self.eCoreColor, text: "E")
                        legendDot(color: Self.pCoreColor, text: "P")
                    }
                } else {
                    Text("\(descriptors.count)核")
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
        }
    }
    
    private func telemetryTile(title: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 7.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
            Text(value)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.vertical, 3.5)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
    
    private func activeCoreDescriptors(for perCore: [Double]) -> [CPUDetailStore.CoreDescriptor] {
        guard !perCore.isEmpty else { return store.coreDescriptors }
        let matched = store.coreDescriptors.filter { perCore.indices.contains($0.id) }
        if matched.count == perCore.count {
            return matched
        }
        return perCore.indices.map { CPUDetailStore.CoreDescriptor(id: $0, type: .unknown, label: "C\($0 + 1)") }
    }
    
    private func formattedFrequency(_ freq: CPU_Frequency?) -> String {
        guard let freq, freq.value > 0 else { return "-- GHz" }
        return String(format: "%.2f GHz", freq.value / 1000.0)
    }
    
    private func formattedPower(_ watts: Double?) -> String {
        guard let watts, watts.isFinite else { return "-- W" }
        if watts >= 100 {
            return String(format: "%.0f W", watts)
        }
        return String(format: "%.1f W", watts)
    }
    
    private func powerColor(_ watts: Double?) -> Color {
        guard let watts else { return .white.opacity(0.6) }
        if watts >= 25 { return .red }
        if watts >= 12 { return .orange }
        return Color(red: 0.45, green: 0.92, blue: 0.65)
    }
    
    private func tempColor(_ temp: Double) -> Color {
        if temp > 85 { return .red }
        if temp > 65 { return .orange }
        return .white
    }
    
    // MARK: - Middle: CPU Usage History Line Chart Card
    
    private var cpuHistoryChartCard: some View {
        let samples = store.history
        let inspectedSample: CPUDetailStore.Sample? = {
            guard let idx = hoveredChartIndex, samples.indices.contains(idx) else { return nil }
            return samples[idx]
        }()
        
        return VStack(spacing: 3) {
            HStack(spacing: 6) {
                Text("使用率趨勢")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                if let sample = inspectedSample {
                    Text(String(format: "總 %.0f%% · 系統 %.0f%%", sample.total * 100, sample.system * 100))
                        .font(.system(size: 8.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.9))
                } else {
                    HStack(spacing: 6) {
                        legendDot(color: Color(red: 0.28, green: 0.68, blue: 1.0), text: "總計")
                        legendDot(color: .red, text: "系統")
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            CPULineChart(
                samples: samples,
                maxPoints: CPUDetailStore.maxHistoryCount,
                hoveredIndex: $hoveredChartIndex
            )
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            
            HStack {
                Text("\(CPUDetailStore.maxHistoryCount)s 前")
                Spacer()
                if let pCore = store.cpuLoad.usagePCores, let eCore = store.cpuLoad.usageECores,
                   pCore.isFinite, eCore.isFinite {
                    Text(String(format: "P核 %.0f%% · E核 %.0f%%", pCore * 100, eCore * 100))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.65))
                }
                Spacer()
                Text("現在")
            }
            .font(.system(size: 8))
            .foregroundStyle(.white.opacity(0.45))
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            Color.gray.opacity(0.2)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        )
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
    
    // MARK: - Right: Top CPU Processes Card
    
    private var topProcessesCard: some View {
        VStack(spacing: 3) {
            HStack {
                Text("高耗能程式")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                if copiedPIDFeedback {
                    Text("已複製 PID")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.green)
                        .transition(.opacity)
                } else {
                    Text("%CPU")
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            if store.topProcesses.isEmpty {
                Spacer()
                Text("讀取中...")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 2.5) {
                        ForEach(store.topProcesses) { proc in
                            processRow(proc)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            Color.gray.opacity(0.2)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        )
    }
    
    private func processRow(_ proc: CPUDetailStore.ProcessItem) -> some View {
        let ratio = min(max(proc.usage / 100.0, 0), 1)
        let accentColor: Color = proc.usage >= 80 ? .red : (proc.usage >= 30 ? .orange : .blue)
        let isHovered = hoveredProcessPID == proc.pid
        
        return ZStack(alignment: .leading) {
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(accentColor.opacity(isHovered ? 0.30 : 0.22))
                    .frame(width: geo.size.width * ratio)
            }
            
            HStack(spacing: 5) {
                Image(nsImage: proc.icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 13, height: 13)
                
                Text(proc.name)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)
                
                Spacer(minLength: 4)
                
                Text(String(format: "%.1f%%", proc.usage))
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(proc.usage >= 80 ? .red : (proc.usage >= 30 ? .orange : .white.opacity(0.9)))
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 2.5)
        }
        .frame(height: 19)
        .background(
            Color.white.opacity(isHovered ? 0.12 : 0.05),
            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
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
    
    // MARK: - Process Context Menu Actions
    
    private func revealProcessInFinder(_ proc: CPUDetailStore.ProcessItem) {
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
    
    private func confirmAndForceQuit(_ proc: CPUDetailStore.ProcessItem) {
        guard proc.canForceQuit else { return }
        // Delay slightly so the context menu dismisses cleanly before showing confirmation alert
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
            
            alert.window.level = .floating
            NSApp.activate(ignoringOtherApps: true)
            
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            self.executeForceQuit(proc)
        }
    }
    
    private func executeForceQuit(_ proc: CPUDetailStore.ProcessItem) {
        var terminated = false
        if let app = NSRunningApplication(processIdentifier: pid_t(proc.pid)) {
            terminated = app.forceTerminate()
        }
        
        if !terminated {
            let result = Darwin.kill(pid_t(proc.pid), SIGKILL)
            if result == 0 || errno == ESRCH {
                terminated = true
            } else if errno == EPERM {
                let errAlert = NSAlert()
                errAlert.alertStyle = .informational
                errAlert.icon = proc.icon
                errAlert.messageText = "無法強制結束「\(proc.name)」"
                errAlert.informativeText = "此行程（PID: \(proc.pid)）需要系統管理員權限，請改用「活動監視器」處理。"
                errAlert.addButton(withTitle: "好")
                errAlert.addButton(withTitle: "開啟活動監視器")
                errAlert.window.level = .floating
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
}

// MARK: - Lightweight Canvas Per-Core Bar Chart

private struct CPUPerCoreBarChart: View {
    let descriptors: [CPUDetailStore.CoreDescriptor]
    let usagePerCore: [Double]
    @Binding var hoveredSlot: Int?
    
    private let eCoreColor = Color(red: 0.20, green: 0.82, blue: 0.68)
    private let pCoreColor = Color(red: 0.30, green: 0.64, blue: 1.0)
    
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let count = descriptors.count
            
            Canvas { context, size in
                guard count > 0, size.width > 1, size.height > 4 else { return }
                
                // Subtle 50% reference line
                var midLine = Path()
                midLine.move(to: CGPoint(x: 0, y: size.height * 0.5))
                midLine.addLine(to: CGPoint(x: size.width, y: size.height * 0.5))
                context.stroke(
                    midLine,
                    with: .color(.white.opacity(0.10)),
                    style: StrokeStyle(lineWidth: 0.6, dash: [2.5, 2.5])
                )
                
                let layout = computeBarLayout(width: size.width)
                let cornerRadius = min(3.0, layout.barWidth * 0.4)
                
                // Optional subtle separator between E-core and P-core clusters
                if let sepX = layout.clusterSeparatorX {
                    var sep = Path()
                    sep.move(to: CGPoint(x: sepX, y: 2))
                    sep.addLine(to: CGPoint(x: sepX, y: size.height - 2))
                    context.stroke(sep, with: .color(.white.opacity(0.14)), lineWidth: 0.7)
                }
                
                for (slot, desc) in descriptors.enumerated() {
                    let x = layout.xPositions[slot]
                    let isHovered = (hoveredSlot == slot)
                    let trackRect = CGRect(x: x, y: 0, width: layout.barWidth, height: size.height)
                    let trackPath = Path(roundedRect: trackRect, cornerRadius: cornerRadius)
                    context.fill(trackPath, with: .color(.white.opacity(isHovered ? 0.16 : 0.07)))
                    
                    let rawUsage = usagePerCore.indices.contains(desc.id) ? usagePerCore[desc.id] : 0
                    let clamped = min(max(rawUsage, 0), 1)
                    let barHeight = max(clamped > 0.005 ? 2.5 : 1.5, size.height * CGFloat(clamped))
                    let barRect = CGRect(
                        x: x,
                        y: size.height - barHeight,
                        width: layout.barWidth,
                        height: barHeight
                    )
                    let barPath = Path(roundedRect: barRect, cornerRadius: cornerRadius)
                    
                    let baseColor: Color = barColor(for: desc.type, usage: clamped)
                    context.fill(
                        barPath,
                        with: .linearGradient(
                            Gradient(colors: [baseColor, baseColor.opacity(0.55)]),
                            startPoint: CGPoint(x: x, y: barRect.minY),
                            endPoint: CGPoint(x: x, y: size.height)
                        )
                    )
                    
                    if isHovered {
                        context.stroke(trackPath, with: .color(.white.opacity(0.45)), lineWidth: 0.8)
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    guard count > 0, w > 0 else {
                        hoveredSlot = nil
                        return
                    }
                    let layout = computeBarLayout(width: w)
                    var bestSlot: Int? = nil
                    var bestDist = CGFloat.greatestFiniteMagnitude
                    for (slot, x) in layout.xPositions.enumerated() {
                        let center = x + layout.barWidth * 0.5
                        let dist = abs(location.x - center)
                        if dist < bestDist {
                            bestDist = dist
                            bestSlot = slot
                        }
                    }
                    if hoveredSlot != bestSlot {
                        hoveredSlot = bestSlot
                    }
                case .ended:
                    hoveredSlot = nil
                }
            }
        }
    }
    
    private struct BarLayout {
        let barWidth: CGFloat
        let xPositions: [CGFloat]
        let clusterSeparatorX: CGFloat?
    }
    
    private func computeBarLayout(width: CGFloat) -> BarLayout {
        let count = descriptors.count
        guard count > 0 else { return BarLayout(barWidth: 0, xPositions: [], clusterSeparatorX: nil) }
        
        // Check if there is a clean E -> P cluster boundary
        var boundaryIndex: Int? = nil
        for i in 1..<count {
            if descriptors[i - 1].type == .efficiency && descriptors[i].type == .performance {
                boundaryIndex = i
                break
            }
        }
        
        let spacing: CGFloat = count <= 10 ? 3.5 : (count <= 16 ? 2.5 : 1.5)
        let extraClusterGap: CGFloat = boundaryIndex != nil ? 4.0 : 0
        let totalSpacing = spacing * CGFloat(max(0, count - 1)) + extraClusterGap
        let barWidth = max(2.0, (width - totalSpacing) / CGFloat(count))
        
        var positions: [CGFloat] = []
        positions.reserveCapacity(count)
        var cursor: CGFloat = 0
        var separatorX: CGFloat? = nil
        
        for i in 0..<count {
            if i == boundaryIndex {
                separatorX = cursor + extraClusterGap * 0.5 - spacing * 0.5
                cursor += extraClusterGap
            }
            positions.append(cursor)
            cursor += barWidth + spacing
        }
        
        return BarLayout(barWidth: barWidth, xPositions: positions, clusterSeparatorX: separatorX)
    }
    
    private func barColor(for type: coreType, usage: Double) -> Color {
        if usage >= 0.90 { return .red }
        if usage >= 0.75 { return .orange }
        switch type {
        case .efficiency: return eCoreColor
        case .performance: return pCoreColor
        case .unknown: return pCoreColor
        }
    }
}

// MARK: - Lightweight Canvas Line Chart

private struct CPULineChart: View {
    let samples: [CPUDetailStore.Sample]
    let maxPoints: Int
    @Binding var hoveredIndex: Int?
    
    private let totalLineColor = Color(red: 0.28, green: 0.68, blue: 1.0)
    
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    drawGrid(in: &context, size: size)
                    drawSeries(in: &context, size: size)
                    drawHoverOverlay(in: &context, size: size)
                }
                
                // 極簡刻度標示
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
                    let stepX = w / CGFloat(max(1, maxPoints - 1))
                    let startOffset = maxPoints - samples.count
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
    
    private func drawGrid(in context: inout GraphicsContext, size: CGSize) {
        let dashStyle = StrokeStyle(lineWidth: 0.6, dash: [3, 3])
        for level in [0.0, 0.5, 1.0] {
            let y = size.height * (1.0 - level)
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y))
            line.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(line, with: .color(.white.opacity(level == 0 ? 0.18 : 0.11)), style: dashStyle)
        }
    }
    
    private func drawSeries(in context: inout GraphicsContext, size: CGSize) {
        guard !samples.isEmpty, size.width > 1, size.height > 1 else { return }
        
        let stepX = size.width / CGFloat(max(1, maxPoints - 1))
        let startOffset = maxPoints - samples.count
        
        func pointX(_ i: Int) -> CGFloat {
            CGFloat(startOffset + i) * stepX
        }
        func pointY(_ v: Double) -> CGFloat {
            let clamped = min(max(v, 0), 1)
            return size.height * (1.0 - CGFloat(clamped))
        }
        
        var totalLine = Path()
        var totalArea = Path()
        var sysLine = Path()
        var sysArea = Path()
        
        for (i, s) in samples.enumerated() {
            let x = pointX(i)
            let yTotal = pointY(s.total)
            let ySys = pointY(s.system)
            
            if i == 0 {
                totalLine.move(to: CGPoint(x: x, y: yTotal))
                totalArea.move(to: CGPoint(x: x, y: size.height))
                totalArea.addLine(to: CGPoint(x: x, y: yTotal))
                
                sysLine.move(to: CGPoint(x: x, y: ySys))
                sysArea.move(to: CGPoint(x: x, y: size.height))
                sysArea.addLine(to: CGPoint(x: x, y: ySys))
            } else {
                totalLine.addLine(to: CGPoint(x: x, y: yTotal))
                totalArea.addLine(to: CGPoint(x: x, y: yTotal))
                
                sysLine.addLine(to: CGPoint(x: x, y: ySys))
                sysArea.addLine(to: CGPoint(x: x, y: ySys))
            }
        }
        
        let lastX = pointX(samples.count - 1)
        totalArea.addLine(to: CGPoint(x: lastX, y: size.height))
        totalArea.closeSubpath()
        sysArea.addLine(to: CGPoint(x: lastX, y: size.height))
        sysArea.closeSubpath()
        
        // 總計面積與折線
        context.fill(
            totalArea,
            with: .linearGradient(
                Gradient(colors: [totalLineColor.opacity(0.35), totalLineColor.opacity(0.02)]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: size.height)
            )
        )
        context.stroke(
            totalLine,
            with: .color(totalLineColor),
            style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round)
        )
        
        // 系統面積與折線
        context.fill(
            sysArea,
            with: .linearGradient(
                Gradient(colors: [Color.red.opacity(0.32), Color.red.opacity(0.02)]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: size.height)
            )
        )
        context.stroke(
            sysLine,
            with: .color(.red.opacity(0.9)),
            style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round)
        )
        
        // 最新點光點
        if let latest = samples.last {
            let dotCenter = CGPoint(x: lastX, y: pointY(latest.total))
            let glowRect = CGRect(x: dotCenter.x - 4.5, y: dotCenter.y - 4.5, width: 9, height: 9)
            context.fill(Path(ellipseIn: glowRect), with: .color(totalLineColor.opacity(0.35)))
            let dotRect = CGRect(x: dotCenter.x - 2.2, y: dotCenter.y - 2.2, width: 4.4, height: 4.4)
            context.fill(Path(ellipseIn: dotRect), with: .color(.white))
        }
    }
    
    private func drawHoverOverlay(in context: inout GraphicsContext, size: CGSize) {
        guard let idx = hoveredIndex, samples.indices.contains(idx) else { return }
        let stepX = size.width / CGFloat(max(1, maxPoints - 1))
        let startOffset = maxPoints - samples.count
        let x = CGFloat(startOffset + idx) * stepX
        let y = size.height * (1.0 - CGFloat(min(max(samples[idx].total, 0), 1)))
        
        var vLine = Path()
        vLine.move(to: CGPoint(x: x, y: 0))
        vLine.addLine(to: CGPoint(x: x, y: size.height))
        context.stroke(vLine, with: .color(.white.opacity(0.35)), lineWidth: 0.8)
        
        let dotRect = CGRect(x: x - 2.6, y: y - 2.6, width: 5.2, height: 5.2)
        context.fill(Path(ellipseIn: dotRect), with: .color(.white))
    }
}
