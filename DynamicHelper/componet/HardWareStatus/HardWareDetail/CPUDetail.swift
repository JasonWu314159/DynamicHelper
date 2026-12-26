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
    
    struct Sample: Equatable, Sendable {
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
    @Published private(set) var hottestTemperature: Double? = nil
    @Published private(set) var cpuFrequency: CPU_Frequency? = nil
    @Published private(set) var cpuPowerWatts: Double? = nil
    @Published private(set) var loadAverage: (one: Double, five: Double, fifteen: Double) = (0, 0, 0)
    @Published private(set) var uptimeSeconds: TimeInterval = 0
    
    let coreDescriptors: [CoreDescriptor]
    let hasHybridCores: Bool
    let chipDisplayName: String
    let clusterSummary: String
    
    private let workerQueue = DispatchQueue(label: "com.jason.DynamicHelper.CPUDetailQueue", qos: .utility)
    private var timer: Timer?
    private var isUpdating = false
    private var tickCount: Int = 0
    private var iconCache: [Int: NSImage] = [:]
    private var urlCache: [Int: URL] = [:]
    private let selfPID = Int(ProcessInfo.processInfo.processIdentifier)
    
    private init() {
        let (descriptors, hybrid, eCount, pCount, sCount) = Self.buildCoreDescriptors()
        self.coreDescriptors = descriptors
        self.hasHybridCores = hybrid
        self.chipDisplayName = SystemKit.shared.device.info.cpu?.name ?? "Apple Silicon"
        if sCount > 0 {
            self.clusterSummary = "\(sCount)S + \(pCount)P + \(eCount)E"
        } else if hybrid {
            self.clusterSummary = "\(pCount)P + \(eCount)E"
        } else {
            self.clusterSummary = "\(descriptors.count) 核"
        }
    }
    
    private static func buildCoreDescriptors() -> ([CoreDescriptor], Bool, Int, Int, Int) {
        if let rawCores = SystemKit.shared.device.info.cpu?.cores, !rawCores.isEmpty {
            let valid = rawCores.filter { $0.id >= 0 }
            let eCores = valid.filter { $0.type == .efficiency }.sorted { $0.id < $1.id }
            let pCores = valid.filter { $0.type == .performance }.sorted { $0.id < $1.id }
            let sCores = valid.filter { $0.type == .super }.sorted { $0.id < $1.id }
            let otherCores = valid.filter { $0.type == .unknown }.sorted { $0.id < $1.id }
            
            var result: [CoreDescriptor] = []
            for (idx, c) in eCores.enumerated() {
                result.append(CoreDescriptor(id: Int(c.id), type: .efficiency, label: "E\(idx + 1)"))
            }
            for (idx, c) in pCores.enumerated() {
                result.append(CoreDescriptor(id: Int(c.id), type: .performance, label: "P\(idx + 1)"))
            }
            for (idx, c) in sCores.enumerated() {
                result.append(CoreDescriptor(id: Int(c.id), type: .super, label: "S\(idx + 1)"))
            }
            for (idx, c) in otherCores.enumerated() {
                result.append(CoreDescriptor(id: Int(c.id), type: .unknown, label: "C\(idx + 1)"))
            }
            if !result.isEmpty {
                let hasHybrid = !eCores.isEmpty && (!pCores.isEmpty || !sCores.isEmpty)
                return (result, hasHybrid, eCores.count, pCores.count, sCores.count)
            }
        }
        
        let logicalCount = max(1, Int(ProcessInfo.processInfo.processorCount))
        let fallback = (0..<logicalCount).map { CoreDescriptor(id: $0, type: .unknown, label: "C\($0 + 1)") }
        return (fallback, false, 0, 0, 0)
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
            let hottest = Self.readHottestCPUTemperature(fallback: temp)
            let loadAvg = Self.readLoadAverage()
            let uptime = ProcessInfo.processInfo.systemUptime
            let rawProcesses: [TopProcess]? = includeProcesses ? CPUProcessReader.shared.read() : nil
            
            DispatchQueue.main.async {
                self.isUpdating = false
                self.cpuLoad = load
                self.cpuTemperature = temp
                self.hottestTemperature = hottest
                self.loadAverage = loadAvg
                self.uptimeSeconds = uptime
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
    
    private static func readLoadAverage() -> (Double, Double, Double) {
        var vals: [Double] = [0, 0, 0]
        let count = getloadavg(&vals, 3)
        guard count == 3 else { return (0, 0, 0) }
        return (vals[0], vals[1], vals[2])
    }
    
    private static func readHottestCPUTemperature(fallback: Double?) -> Double? {
        let keys = TemperatureReader.shared.list
        var maxVal: Double = 0
        for key in keys {
            if let v = SMC.shared.getValue(key), v > 10 && v < 120 {
                if v > maxVal { maxVal = v }
            }
        }
        if maxVal > 0 { return maxVal }
        return fallback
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
}

// MARK: - CPU Detail View (2 Full-Width Swipeable Pages, Zero ScrollView)

struct CPUDetail: View {
    @ObservedObject private var store = CPUDetailStore.shared
    @StateObject private var pager = HardwarePageSwipeController(pageCount: 2)
    
    @State private var hoveredChartIndex: Int? = nil
    @State private var hoveredCoreIndex: Int? = nil
    @State private var isHoveringFreq: Bool = false
    @State private var hoveredProcessPID: Int? = nil
    @State private var copiedPIDFeedback: Bool = false
    @State private var copyFeedbackWorkItem: DispatchWorkItem? = nil
    
    private static let eCoreColor = Color(red: 0.20, green: 0.82, blue: 0.68)
    private static let pCoreColor = Color(red: 0.30, green: 0.64, blue: 1.0)
    
    var body: some View {
        HardwareTwoPageContainer(
            pager: pager,
            accentColor: Self.pCoreColor,
            page1Title: "總覽與負載",
            page2Title: "程式與核心"
        ) {
            pageOneOverview
        } page2: {
            pageTwoProcessesAndCores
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
    
    // MARK: - Page 1: Core Bars + 60s Trend + Load Average & Chip Info
    
    private var pageOneOverview: some View {
        HStack(spacing: 8) {
            cpuCoresAndTelemetryCard
                .frame(width: 152)
            
            cpuHistoryChartCard
                .frame(maxWidth: .infinity)
            
            loadAndSystemCard
                .frame(width: 166)
        }
    }
    
    // MARK: - Page 2: Top 8 CPU Processes (2x4 Grid) + Per-Core Detail Matrix
    
    private var pageTwoProcessesAndCores: some View {
        HStack(spacing: 8) {
            topProcessesGridCard
                .frame(maxWidth: .infinity)
            
            perCoreDetailMatrixCard
                .frame(width: 196)
        }
    }
    
    // MARK: - Page 1 Left: Per-Core Bars + Frequency & Power Card
    
    private var cpuCoresAndTelemetryCard: some View {
        let total = min(max(store.cpuLoad.totalUsage, 0), 1)
        let system = min(max(store.cpuLoad.systemLoad, 0), 1)
        let user = min(max(store.cpuLoad.userLoad, 0), 1 - system)
        let perCore = store.cpuLoad.usagePerCore
        let descriptors = activeCoreDescriptors(for: perCore)
        
        return VStack(spacing: 3.5) {
            leftCardHeader(total: total, perCore: perCore, descriptors: descriptors)
                .padding(.horizontal, 8)
                .padding(.top, 5)
            
            CPUPerCoreBarChart(
                descriptors: descriptors,
                usagePerCore: perCore,
                hoveredSlot: $hoveredCoreIndex
            )
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            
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
        .background(HardwareVectorStyle.cardBackground(cornerRadius: 10))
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
            HardwareVectorRoundedRect(cornerRadius: 6)
                .fill(HardwareVectorStyle.fill(.white, opacity: 0.06))
        )
    }
    
    // MARK: - Page 1 Middle: 60s Pure-Vector CPU History Line Chart
    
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
        .background(HardwareVectorStyle.cardBackground(cornerRadius: 10))
    }
    
    // MARK: - Page 1 Right: Load Average, Thermals & Chip Info
    
    private var loadAndSystemCard: some View {
        let cores = max(1.0, Double(store.coreDescriptors.count))
        let tempText: String = {
            if let avg = store.cpuTemperature, avg > 0 {
                if let hot = store.hottestTemperature, hot > avg + 0.5 {
                    return String(format: "%.0fº / 峰 %.0fº", avg, hot)
                }
                return String(format: "%.0fºC", avg)
            }
            return "--"
        }()
        
        return VStack(spacing: 4) {
            HStack {
                Text("負載與晶片")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer()
                Text(store.clusterSummary)
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Self.pCoreColor)
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            // 1m / 5m / 15m Load Average tiles
            HStack(spacing: 4) {
                loadAvgTile(label: "1分", value: store.loadAverage.one, cores: cores)
                loadAvgTile(label: "5分", value: store.loadAverage.five, cores: cores)
                loadAvgTile(label: "15分", value: store.loadAverage.fifteen, cores: cores)
            }
            .padding(.horizontal, 6)
            
            VStack(spacing: 3) {
                compactInfoRow(dot: .orange, title: "溫度", value: tempText, valueColor: .white.opacity(0.92))
                compactInfoRow(dot: Self.pCoreColor, title: "晶片", value: store.chipDisplayName, valueColor: .white.opacity(0.85))
                compactInfoRow(dot: .white.opacity(0.45), title: "已開機", value: formattedUptime(store.uptimeSeconds), valueColor: .white.opacity(0.8))
            }
            .padding(.horizontal, 8)
            
            Spacer(minLength: 0)
            
            Button {
                pager.selectPage(1)
            } label: {
                HStack(spacing: 3) {
                    Text("左滑看程式與核心")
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(HardwareVectorStyle.cardBackground(cornerRadius: 10))
    }
    
    private func loadAvgTile(label: String, value: Double, cores: Double) -> some View {
        let ratio = value / cores
        let accent: Color = ratio >= 1.2 ? .red : (ratio >= 0.75 ? .orange : Self.eCoreColor)
        return VStack(spacing: 1) {
            Text(label)
                .font(.system(size: 7.5))
                .foregroundStyle(.white.opacity(0.5))
            Text(String(format: "%.2f", value))
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(accent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 3)
        .background(
            HardwareVectorRoundedRect(cornerRadius: 5)
                .fill(HardwareVectorStyle.fill(.white, opacity: 0.06))
        )
    }
    
    // MARK: - Page 2 Left: Top 8 CPU Processes (2x4 Grid, Zero ScrollView)
    
    private var topProcessesGridCard: some View {
        let leftCol = Array(store.topProcesses.prefix(4))
        let rightCol = Array(store.topProcesses.dropFirst(4).prefix(4))
        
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
                
                Text("高耗能程式")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                
                Spacer()
                
                if copiedPIDFeedback {
                    Text("已複製 PID")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.green)
                } else {
                    Text("%CPU · 右鍵操作")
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
                            processRow(proc)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    
                    VStack(spacing: 3) {
                        ForEach(rightCol) { proc in
                            processRow(proc)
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
    
    private func processRow(_ proc: CPUDetailStore.ProcessItem) -> some View {
        let ratio = min(max(proc.usage / 100.0, 0), 1)
        let accentColor: Color = proc.usage >= 80 ? .red : (proc.usage >= 30 ? .orange : .blue)
        let isHovered = hoveredProcessPID == proc.pid
        
        return ZStack(alignment: .leading) {
            GeometryReader { geo in
                HardwareVectorRoundedRect(cornerRadius: 4)
                    .fill(HardwareVectorStyle.fill(accentColor, opacity: isHovered ? 0.30 : 0.22))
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
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(proc.usage >= 80 ? .red : (proc.usage >= 30 ? .orange : .white.opacity(0.9)))
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
        }
        .frame(height: 19.5)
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
    
    // MARK: - Page 2 Right: Per-Core Detail Matrix + P/E Cluster Clock Speeds
    
    private var perCoreDetailMatrixCard: some View {
        let perCore = store.cpuLoad.usagePerCore
        let descriptors = activeCoreDescriptors(for: perCore)
        let freqText: String = {
            if let f = store.cpuFrequency, f.pCore > 0, f.eCore > 0 {
                return String(format: "P %.2f · E %.2f GHz", f.pCore / 1000.0, f.eCore / 1000.0)
            }
            return store.clusterSummary
        }()
        let columnCount: Int = descriptors.count <= 12 ? 2 : 3
        let rowsPerCol = max(1, Int(ceil(Double(descriptors.count) / Double(columnCount))))
        let rowSpacing: CGFloat = rowsPerCol <= 4 ? 3 : 2
        let rowHeight: CGFloat? = rowsPerCol <= 4 ? 19.5 : nil
        
        return VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text("各核心負載")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                
                Spacer(minLength: 2)
                
                Text(freqText)
                    .font(.system(size: 8, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color(red: 0.44, green: 0.82, blue: 1.0))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            HStack(alignment: .top, spacing: 5) {
                ForEach(0..<columnCount, id: \.self) { col in
                    let start = col * rowsPerCol
                    let end = min(descriptors.count, start + rowsPerCol)
                    if start < end {
                        VStack(spacing: rowSpacing) {
                            ForEach(descriptors[start..<end]) { desc in
                                let val = perCore.indices.contains(desc.id) ? min(max(perCore[desc.id], 0), 1) : 0
                                coreDetailRow(descriptor: desc, usage: val, fixedHeight: rowHeight)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(.horizontal, 7)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(HardwareVectorStyle.cardBackground(cornerRadius: 10))
    }
    
    private func coreDetailRow(
        descriptor: CPUDetailStore.CoreDescriptor,
        usage: Double,
        fixedHeight: CGFloat?
    ) -> some View {
        let baseColor: Color = descriptor.type == .efficiency ? Self.eCoreColor : Self.pCoreColor
        let textColor: Color = usage >= 0.90 ? .red : (usage >= 0.75 ? .orange : .white.opacity(0.9))
        
        return HStack(spacing: 3) {
            Text(descriptor.label)
                .font(.system(size: 8, weight: .bold, design: .rounded))
                .foregroundStyle(baseColor)
                .frame(width: 17, alignment: .leading)
            
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    HardwareVectorRoundedRect(cornerRadius: 2)
                        .fill(HardwareVectorStyle.fill(.white, opacity: 0.08))
                    HardwareVectorRoundedRect(cornerRadius: 2)
                        .fill(
                            LinearGradient(
                                colors: [baseColor.opacity(0.75), baseColor],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(usage > 0.005 ? 2.5 : 1.5, geo.size.width * usage))
                }
            }
            .frame(height: 5)
            
            Text(String(format: "%2.0f%%", usage * 100))
                .font(.system(size: 8, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(textColor)
                .frame(width: 22, alignment: .trailing)
        }
        .frame(height: fixedHeight)
        .frame(maxHeight: fixedHeight == nil ? .infinity : nil)
        .padding(.horizontal, 4)
        .background(
            HardwareVectorRoundedRect(cornerRadius: 4)
                .fill(HardwareVectorStyle.fill(.white, opacity: 0.04))
        )
    }
    
    // MARK: - Shared Helpers
    
    private func legendDot(color: Color, text: String) -> some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text)
                .font(.system(size: 8))
                .foregroundStyle(.white.opacity(0.65))
        }
    }
    
    private func compactInfoRow(dot: Color?, title: String, value: String, valueColor: Color) -> some View {
        HStack(spacing: 4) {
            if let dot {
                Circle().fill(dot).frame(width: 5, height: 5)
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
    
    private func activeCoreDescriptors(for perCore: [Double]) -> [CPUDetailStore.CoreDescriptor] {
        guard !perCore.isEmpty else { return store.coreDescriptors }
        let matched = store.coreDescriptors.filter { perCore.indices.contains($0.id) }
        if matched.count == perCore.count { return matched }
        return perCore.indices.map { CPUDetailStore.CoreDescriptor(id: $0, type: .unknown, label: "C\($0 + 1)") }
    }
    
    private func formattedFrequency(_ freq: CPU_Frequency?) -> String {
        guard let freq, freq.value > 0 else { return "-- GHz" }
        return String(format: "%.2f GHz", freq.value / 1000.0)
    }
    
    private func formattedPower(_ watts: Double?) -> String {
        guard let watts, watts.isFinite else { return "-- W" }
        return watts >= 100 ? String(format: "%.0f W", watts) : String(format: "%.1f W", watts)
    }
    
    private func formattedUptime(_ seconds: TimeInterval) -> String {
        let totalMins = Int(max(0, seconds) / 60)
        let days = totalMins / 1440
        let hours = (totalMins % 1440) / 60
        let mins = totalMins % 60
        if days > 0 { return "\(days)天 \(hours)時" }
        if hours > 0 { return "\(hours)時 \(mins)分" }
        return "\(mins)分"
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
}

// MARK: - Pure Vector Per-Core Vertical Bar Chart (No Offscreen Canvas)

private struct CPUPerCoreBarChart: View {
    let descriptors: [CPUDetailStore.CoreDescriptor]
    let usagePerCore: [Double]
    @Binding var hoveredSlot: Int?
    
    private let eCoreColor = Color(red: 0.20, green: 0.82, blue: 0.68)
    private let pCoreColor = Color(red: 0.30, green: 0.64, blue: 1.0)
    
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let count = descriptors.count
            let boundary = clusterBoundaryIndex()
            let spacing: CGFloat = count <= 10 ? 3.5 : (count <= 16 ? 2.5 : 1.5)
            
            ZStack(alignment: .bottomLeading) {
                // 50% dashed reference line
                Path { p in
                    p.move(to: CGPoint(x: 0, y: h * 0.5))
                    p.addLine(to: CGPoint(x: w, y: h * 0.5))
                }
                .stroke(Color.white.opacity(0.10), style: StrokeStyle(lineWidth: 0.6, dash: [2.5, 2.5]))
                
                HStack(alignment: .bottom, spacing: spacing) {
                    ForEach(Array(descriptors.enumerated()), id: \.offset) { slot, desc in
                        if slot == boundary {
                            Rectangle()
                                .fill(Color.white.opacity(0.14))
                                .frame(width: 0.8, height: max(4, h - 4))
                                .padding(.horizontal, 0.5)
                        }
                        let rawUsage = usagePerCore.indices.contains(desc.id) ? usagePerCore[desc.id] : 0
                        let clamped = min(max(rawUsage, 0), 1)
                        let isHovered = (hoveredSlot == slot)
                        let barCol = barColor(for: desc.type, usage: clamped)
                        let barH = max(clamped > 0.005 ? 2.5 : 1.5, h * CGFloat(clamped))
                        
                        ZStack(alignment: .bottom) {
                            HardwareVectorRoundedRect(cornerRadius: 2.5)
                                .fill(HardwareVectorStyle.fill(.white, opacity: isHovered ? 0.18 : 0.07))
                            HardwareVectorRoundedRect(cornerRadius: 2.5)
                                .fill(
                                    LinearGradient(
                                        colors: [barCol, barCol.opacity(0.55)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .frame(height: barH)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    let slot = min(max(0, Int((location.x / w) * CGFloat(count))), count - 1)
                    if hoveredSlot != slot { hoveredSlot = slot }
                case .ended:
                    hoveredSlot = nil
                }
            }
        }
    }
    
    private func clusterBoundaryIndex() -> Int? {
        for i in 1..<descriptors.count {
            if descriptors[i - 1].type == .efficiency && descriptors[i].type == .performance {
                return i
            }
        }
        return nil
    }
    
    private func barColor(for type: coreType, usage: Double) -> Color {
        if usage >= 0.90 { return .red }
        if usage >= 0.75 { return .orange }
        return type == .efficiency ? eCoreColor : pCoreColor
    }
}

// MARK: - Pure Vector CPU History Line Chart (No Offscreen Canvas)

private enum CPUChartSeries: Sendable {
    case total
    case system
    
    func value(in sample: CPUDetailStore.Sample) -> Double {
        switch self {
        case .total: return sample.total
        case .system: return sample.system
        }
    }
}

private struct CPULineChart: View {
    let samples: [CPUDetailStore.Sample]
    let maxPoints: Int
    @Binding var hoveredIndex: Int?
    
    private let totalLineColor = Color(red: 0.28, green: 0.68, blue: 1.0)
    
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
                    CPUSeriesAreaPath(samples: samples, maxPoints: maxPoints, series: .total)
                        .fill(
                            LinearGradient(
                                colors: [totalLineColor.opacity(0.35), totalLineColor.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    CPUSeriesLinePath(samples: samples, maxPoints: maxPoints, series: .total)
                        .stroke(totalLineColor, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                    
                    CPUSeriesAreaPath(samples: samples, maxPoints: maxPoints, series: .system)
                        .fill(
                            LinearGradient(
                                colors: [Color.red.opacity(0.32), Color.red.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    CPUSeriesLinePath(samples: samples, maxPoints: maxPoints, series: .system)
                        .stroke(Color.red.opacity(0.9), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                    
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

private struct CPUSeriesLinePath: Shape {
    let samples: [CPUDetailStore.Sample]
    let maxPoints: Int
    let series: CPUChartSeries
    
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

private struct CPUSeriesAreaPath: Shape {
    let samples: [CPUDetailStore.Sample]
    let maxPoints: Int
    let series: CPUChartSeries
    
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
