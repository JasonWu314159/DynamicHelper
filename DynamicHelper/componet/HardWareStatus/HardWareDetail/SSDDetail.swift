//
//  SSDDetail.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/9/29.
//

import SwiftUI
import AppKit

// MARK: - Persistent SSD Detail Store

final class SSDDetailStore: ObservableObject {
    static let shared = SSDDetailStore()
    
    struct Sample: Equatable, Sendable {
        let readRate: Double
        let writeRate: Double
    }
    
    struct ProcessItem: Identifiable {
        let id: Int
        let pid: Int
        let name: String
        let readRate: Double
        let writeRate: Double
        let cumulativeBytes: UInt64
        let icon: NSImage
        let revealURL: URL?
        let canForceQuit: Bool
        
        var totalRate: Double { readRate + writeRate }
        var isActiveIO: Bool { totalRate >= 1024 }
    }
    
    static let maxHistoryCount = 60
    
    @Published private(set) var volumes: [DiskVolumeInfo] = []
    @Published private(set) var ioSnapshot: DiskIOSnapshot = DiskIOSnapshot()
    @Published private(set) var smartInfo: DiskSMARTInfo = DiskSMARTInfo()
    @Published private(set) var history: [Sample] = []
    @Published private(set) var topProcesses: [ProcessItem] = []
    @Published private(set) var ejectingVolumeID: String? = nil
    
    private let workerQueue = DispatchQueue(label: "com.jason.DynamicHelper.SSDDetailQueue", qos: .utility)
    private var timer: Timer?
    private var isUpdating = false
    private var tickCount: Int = 0
    private var iconCache: [Int: NSImage] = [:]
    private var urlCache: [Int: URL] = [:]
    private let selfPID = Int(ProcessInfo.processInfo.processIdentifier)
    
    private init() {}
    
    var primaryVolume: DiskVolumeInfo? {
        volumes.first
    }
    
    func startMonitoring() {
        stopMonitoring()
        tickCount = 0
        refresh(includeProcesses: true, includeVolumes: true, includeSMART: true)
        let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !IslandTypeManager.shared.checkNowIslandTypeIs(.Hardware) || StatusModel.shared.nowType != .disk {
                self.stopMonitoring()
                return
            }
            self.tickCount += 1
            self.refresh(
                includeProcesses: self.tickCount % 2 == 0,
                includeVolumes: self.tickCount % 5 == 0,
                includeSMART: self.tickCount % 10 == 0
            )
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
            let raw = DiskStateMonitor.shared.readTopProcesses(limit: 8)
            DispatchQueue.main.async {
                self.applyProcesses(raw)
            }
        }
    }
    
    func openVolumeInFinder(_ volume: DiskVolumeInfo) {
        NSWorkspace.shared.open(volume.url)
    }
    
    func ejectVolume(_ volume: DiskVolumeInfo) {
        guard volume.isEjectable && !volume.isBootVolume else { return }
        guard ejectingVolumeID == nil else { return }
        ejectingVolumeID = volume.id
        
        workerQueue.async { [weak self] in
            try? NSWorkspace.shared.unmountAndEjectDevice(at: volume.url)
            let updatedVolumes = DiskStateMonitor.shared.readVolumes()
            DispatchQueue.main.async {
                self?.ejectingVolumeID = nil
                self?.volumes = updatedVolumes
            }
        }
    }
    
    private func refresh(includeProcesses: Bool, includeVolumes: Bool, includeSMART: Bool) {
        guard !isUpdating else { return }
        isUpdating = true
        
        workerQueue.async { [weak self] in
            guard let self else { return }
            let io = DiskStateMonitor.shared.readIO()
            let vols = includeVolumes ? DiskStateMonitor.shared.readVolumes() : nil
            let smart = includeSMART ? DiskStateMonitor.shared.readSMART() : nil
            let procs = includeProcesses ? DiskStateMonitor.shared.readTopProcesses(limit: 8) : nil
            
            DispatchQueue.main.async {
                self.isUpdating = false
                self.ioSnapshot = io
                if let vols {
                    self.volumes = vols
                }
                if let smart {
                    self.smartInfo = smart
                }
                
                let sample = Sample(
                    readRate: max(0, io.readBytesPerSec),
                    writeRate: max(0, io.writeBytesPerSec)
                )
                self.history.append(sample)
                if self.history.count > Self.maxHistoryCount {
                    self.history.removeFirst(self.history.count - Self.maxHistoryCount)
                }
                
                if let procs {
                    self.applyProcesses(procs)
                }
            }
        }
    }
    
    private func applyProcesses(_ raw: [DiskProcessIO]) {
        var activePIDs = Set<Int>()
        self.topProcesses = raw.map { proc in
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
                readRate: proc.readBytesPerSec,
                writeRate: proc.writeBytesPerSec,
                cumulativeBytes: proc.cumulativeBytes,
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

// MARK: - SSD Detail View (2 Full-Width Swipeable Pages, Zero ScrollView)

struct SSDDetail: View {
    @ObservedObject private var store = SSDDetailStore.shared
    @StateObject private var pager = HardwarePageSwipeController(pageCount: 2)
    
    @State private var hoveredChartIndex: Int? = nil
    @State private var hoveredProcessPID: Int? = nil
    @State private var copiedPIDFeedback: Bool = false
    @State private var copyFeedbackWorkItem: DispatchWorkItem? = nil
    
    private static let readColor = Color(red: 0.24, green: 0.80, blue: 0.98)
    private static let writeColor = Color(red: 1.0, green: 0.56, blue: 0.26)
    private static let purgeableColor = Color(red: 0.68, green: 0.48, blue: 1.0)
    private static let healthGreen = Color(red: 0.34, green: 0.88, blue: 0.60)
    
    var body: some View {
        HardwareTwoPageContainer(
            pager: pager,
            accentColor: Self.readColor,
            page1Title: "容量與讀寫",
            page2Title: "程式與磁碟"
        ) {
            pageOneCapacityAndThroughput
        } page2: {
            pageTwoProcessesAndVolumes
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
    
    // MARK: - Page 1: Capacity + Live R/W | 60s Throughput Trend | SMART Health & TBW
    
    private var pageOneCapacityAndThroughput: some View {
        HStack(spacing: 8) {
            ssdCapacityCard
                .frame(width: 158)
            
            ssdHistoryChartCard
                .frame(maxWidth: .infinity)
            
            ssdHealthCard
                .frame(width: 164)
        }
    }
    
    // MARK: - Page 2: Top 8 Disk I/O Processes (2x4 Grid) | Mounted Volumes & Details
    
    private var pageTwoProcessesAndVolumes: some View {
        HStack(spacing: 8) {
            ssdProcessesGridCard
                .frame(maxWidth: .infinity)
            
            ssdVolumesAndDetailsCard
                .frame(width: 196)
        }
    }
    
    // MARK: - Page 1 Left: Capacity Breakdown + Real-Time Read/Write Tiles
    
    private var ssdCapacityCard: some View {
        let vol = store.primaryVolume
        let usedFrac = vol?.usedFraction ?? 0
        let purgeFrac = vol?.purgeableFraction ?? 0
        let usedPctColor: Color = usedFrac >= 0.90 ? .red : (usedFrac >= 0.75 ? .orange : .white)
        let fsText = vol?.fileSystem ?? "APFS"
        let showPurgeable = (vol?.purgeableBytes ?? 0) >= 100_000_000
        
        return VStack(spacing: 3.5) {
            HStack(spacing: 4) {
                Text("SSD")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.65))
                Text(String(format: "%.1f%%", usedFrac * 100))
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(usedPctColor)
                Spacer(minLength: 2)
                Text(fsText)
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundStyle(Self.readColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        HardwareVectorRoundedRect(cornerRadius: 4)
                            .fill(HardwareVectorStyle.fill(Self.readColor, opacity: 0.16))
                    )
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            // 3-segment stacked capacity bar (Used / Purgeable / Free)
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let usedW = w * usedFrac
                let purgeW = w * purgeFrac
                
                ZStack(alignment: .leading) {
                    HardwareVectorRoundedRect(cornerRadius: 3.5)
                        .fill(HardwareVectorStyle.fill(.white, opacity: 0.10))
                    
                    HStack(spacing: 0.5) {
                        if usedW > 0.5 {
                            HardwareVectorRoundedRect(cornerRadius: 2.5)
                                .fill(HardwareVectorStyle.fill(usedFrac >= 0.90 ? .red : (usedFrac >= 0.75 ? .orange : Self.readColor), opacity: 0.95))
                                .frame(width: max(2, usedW))
                        }
                        if purgeW > 0.5 {
                            HardwareVectorRoundedRect(cornerRadius: 2.5)
                                .fill(HardwareVectorStyle.fill(Self.purgeableColor, opacity: 0.9))
                                .frame(width: max(2, purgeW))
                        }
                    }
                }
            }
            .frame(height: 7)
            .padding(.horizontal, 8)
            
            VStack(spacing: 2.5) {
                compactInfoRow(
                    dot: usedFrac >= 0.90 ? .red : (usedFrac >= 0.75 ? .orange : Self.readColor),
                    title: "已用",
                    value: formatBytes(Double(vol?.usedBytes ?? 0)),
                    valueColor: .white.opacity(0.92)
                )
                compactInfoRow(
                    dot: Self.healthGreen,
                    title: "可用",
                    value: formatBytes(Double(vol?.availableBytes ?? 0)),
                    valueColor: .white.opacity(0.92)
                )
                if showPurgeable {
                    compactInfoRow(
                        dot: Self.purgeableColor,
                        title: "可清除",
                        value: formatBytes(Double(vol?.purgeableBytes ?? 0)),
                        valueColor: .white.opacity(0.82)
                    )
                } else {
                    compactInfoRow(
                        dot: .white.opacity(0.45),
                        title: "總容量",
                        value: formatBytes(Double(vol?.totalBytes ?? 0)),
                        valueColor: .white.opacity(0.82)
                    )
                }
            }
            .padding(.horizontal, 8)
            
            Spacer(minLength: 0)
            
            HStack(spacing: 4) {
                telemetryTile(
                    title: "讀取",
                    value: formatRate(store.ioSnapshot.readBytesPerSec),
                    accent: Self.readColor
                )
                telemetryTile(
                    title: "寫入",
                    value: formatRate(store.ioSnapshot.writeBytesPerSec),
                    accent: Self.writeColor
                )
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(HardwareVectorStyle.cardBackground(cornerRadius: 10))
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) {
                PowerMonitor.openActivityMonitor()
            } else if let vol {
                store.openVolumeInFinder(vol)
            }
        }
    }
    
    private func telemetryTile(title: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 7.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
            Text(value)
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            HardwareVectorRoundedRect(cornerRadius: 6)
                .fill(HardwareVectorStyle.fill(.white, opacity: 0.06))
        )
    }
    
    // MARK: - Page 1 Middle: 60s Pure-Vector Read/Write Speed Line Chart
    
    private var ssdHistoryChartCard: some View {
        let samples = store.history
        let inspected: SSDDetailStore.Sample? = {
            guard let idx = hoveredChartIndex, samples.indices.contains(idx) else { return nil }
            return samples[idx]
        }()
        let ceiling = dynamicChartCeiling(for: samples)
        
        return VStack(spacing: 3) {
            HStack(spacing: 6) {
                Text("讀寫趨勢")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                if let s = inspected {
                    Text("讀 \(formatRate(s.readRate)) · 寫 \(formatRate(s.writeRate))")
                        .font(.system(size: 8, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                } else {
                    HStack(spacing: 6) {
                        legendDot(color: Self.readColor, text: "讀取")
                        legendDot(color: Self.writeColor, text: "寫入")
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            SSDLineChart(
                samples: samples,
                maxPoints: SSDDetailStore.maxHistoryCount,
                ceiling: ceiling,
                scaleLabel: formatRate(ceiling),
                hoveredIndex: $hoveredChartIndex
            )
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            
            HStack {
                Text("\(SSDDetailStore.maxHistoryCount)s 前")
                Spacer()
                Text(String(format: "R %.0f · W %.0f IOPS", store.ioSnapshot.readIOPS, store.ioSnapshot.writeIOPS))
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
    
    // MARK: - Page 1 Right: SMART Health, Temperature, TBW & Power-On Hours
    
    private var ssdHealthCard: some View {
        let smart = store.smartInfo
        let healthPct = smart.healthPercent
        let healthRatio = Double(healthPct ?? (smart.criticalWarning == 0 ? 100 : 20)) / 100.0
        let healthAccent: Color = {
            if smart.criticalWarning != 0 { return .red }
            guard let pct = healthPct else { return Self.healthGreen }
            if pct < 50 { return .red }
            if pct < 80 { return .orange }
            return Self.healthGreen
        }()
        let healthLabel: String = {
            if smart.criticalWarning != 0 { return "警告" }
            if let pct = healthPct { return "\(pct)%" }
            return "正常"
        }()
        let tempText: String = {
            if let t = smart.temperatureC {
                return String(format: "%.0fºC", t)
            }
            return "--"
        }()
        let tempAccent: Color = {
            guard let t = smart.temperatureC else { return .white.opacity(0.6) }
            if t >= 70 { return .red }
            if t >= 55 { return .orange }
            return .white.opacity(0.92)
        }()
        
        return VStack(spacing: 3.5) {
            HStack {
                Text("SMART 健康")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer()
                Text(healthLabel)
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(healthAccent)
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            // Pure-vector health bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    HardwareVectorRoundedRect(cornerRadius: 3)
                        .fill(HardwareVectorStyle.fill(.white, opacity: 0.10))
                    HardwareVectorRoundedRect(cornerRadius: 3)
                        .fill(
                            LinearGradient(
                                colors: [healthAccent.opacity(0.75), healthAccent],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(3, geo.size.width * min(max(healthRatio, 0), 1)))
                }
            }
            .frame(height: 5.5)
            .padding(.horizontal, 8)
            
            VStack(spacing: 2.5) {
                compactInfoRow(dot: tempAccent, title: "溫度", value: tempText, valueColor: tempAccent)
                if let tbw = smart.lifetimeWrittenBytes {
                    compactInfoRow(dot: Self.writeColor, title: "總寫入", value: formatBytes(tbw), valueColor: .white.opacity(0.92))
                } else {
                    compactInfoRow(dot: Self.writeColor, title: "本次寫入", value: formatBytes(Double(store.ioSnapshot.totalBootWriteBytes)), valueColor: .white.opacity(0.88))
                }
                if let tbr = smart.lifetimeReadBytes {
                    compactInfoRow(dot: Self.readColor, title: "總讀取", value: formatBytes(tbr), valueColor: .white.opacity(0.88))
                } else {
                    compactInfoRow(dot: Self.readColor, title: "本次讀取", value: formatBytes(Double(store.ioSnapshot.totalBootReadBytes)), valueColor: .white.opacity(0.88))
                }
                if let hours = smart.powerOnHours {
                    compactInfoRow(dot: .white.opacity(0.45), title: "通電時間", value: formatHours(hours), valueColor: .white.opacity(0.8))
                } else {
                    compactInfoRow(dot: .white.opacity(0.45), title: "磁碟數", value: "\(store.volumes.count) 個", valueColor: .white.opacity(0.8))
                }
            }
            .padding(.horizontal, 8)
            
            Spacer(minLength: 0)
            
            Button {
                pager.selectPage(1)
            } label: {
                HStack(spacing: 3) {
                    Text("左滑看程式與磁碟")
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
    
    // MARK: - Page 2 Left: Top 8 Disk I/O Processes (2x4 Grid, Zero ScrollView)
    
    private var ssdProcessesGridCard: some View {
        let leftCol = Array(store.topProcesses.prefix(4))
        let rightCol = Array(store.topProcesses.dropFirst(4).prefix(4))
        let maxActiveRate = max(65_536.0, store.topProcesses.filter(\.isActiveIO).map(\.totalRate).max() ?? 0)
        let maxCumulative = max(1_048_576.0, Double(store.topProcesses.map(\.cumulativeBytes).max() ?? 1))
        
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
                
                Text("高讀寫程式")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                
                Spacer()
                
                if copiedPIDFeedback {
                    Text("已複製 PID")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(Self.healthGreen)
                } else {
                    Text("讀寫 · 右鍵操作")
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
                            ssdProcessRow(proc, maxActiveRate: maxActiveRate, maxCumulative: maxCumulative)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    
                    VStack(spacing: 3) {
                        ForEach(rightCol) { proc in
                            ssdProcessRow(proc, maxActiveRate: maxActiveRate, maxCumulative: maxCumulative)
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
    
    private func ssdProcessRow(
        _ proc: SSDDetailStore.ProcessItem,
        maxActiveRate: Double,
        maxCumulative: Double
    ) -> some View {
        let isHovered = hoveredProcessPID == proc.pid
        let writeDominant = proc.writeRate > proc.readRate
        let accent: Color = proc.isActiveIO ? (writeDominant ? Self.writeColor : Self.readColor) : Self.readColor
        let ratio: Double = {
            if proc.isActiveIO {
                return min(max(proc.totalRate / maxActiveRate, 0.08), 1)
            }
            return min(max(Double(proc.cumulativeBytes) / maxCumulative, 0.04), 1) * 0.55
        }()
        let valueText = proc.isActiveIO
            ? formatCompactRate(proc.totalRate)
            : formatCompactBytes(Double(proc.cumulativeBytes))
        let valueColor: Color = proc.isActiveIO
            ? (writeDominant ? Self.writeColor : Self.readColor)
            : .white.opacity(0.75)
        
        return ZStack(alignment: .leading) {
            GeometryReader { geo in
                HardwareVectorRoundedRect(cornerRadius: 4)
                    .fill(HardwareVectorStyle.fill(accent, opacity: proc.isActiveIO ? (isHovered ? 0.30 : 0.22) : (isHovered ? 0.20 : 0.12)))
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
                
                Text(valueText)
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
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
        .help("\(proc.name) (PID: \(proc.pid))\n即時：讀 \(formatRate(proc.readRate)) / 寫 \(formatRate(proc.writeRate))\n累計讀寫：\(formatBytes(Double(proc.cumulativeBytes))) · 右鍵操作")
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
    
    // MARK: - Page 2 Right: Mounted Volumes & SSD Hardware Details
    
    private var ssdVolumesAndDetailsCard: some View {
        let smart = store.smartInfo
        let displayedVolumes = Array(store.volumes.prefix(3))
        let headerRight: String = {
            if displayedVolumes.count > 1 {
                return "\(store.volumes.count) 磁碟"
            }
            if !smart.model.isEmpty {
                let parts = smart.model.split(separator: " ")
                return String(parts.last ?? Substring(smart.model))
            }
            return store.primaryVolume?.fileSystem ?? "SSD"
        }()
        let bootIOText = "讀 \(formatCompactBytes(Double(store.ioSnapshot.totalBootReadBytes))) · 寫 \(formatCompactBytes(Double(store.ioSnapshot.totalBootWriteBytes)))"
        
        return VStack(spacing: 4) {
            HStack {
                Text("磁碟與資訊")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer()
                Text(headerRight)
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Self.readColor)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            if displayedVolumes.count > 1 {
                VStack(spacing: 3.5) {
                    ForEach(displayedVolumes) { vol in
                        volumeRow(vol)
                    }
                }
                .padding(.horizontal, 6)
                
                Spacer(minLength: 0)
                
                compactInfoRow(dot: nil, title: "本次開機", value: bootIOText, valueColor: .white.opacity(0.75))
                    .padding(.horizontal, 8)
                    .padding(.bottom, 4)
            } else {
                if let vol = displayedVolumes.first {
                    volumeRow(vol)
                        .padding(.horizontal, 6)
                }
                
                VStack(spacing: 3) {
                    compactInfoRow(
                        dot: Self.readColor,
                        title: "型號",
                        value: smart.model.isEmpty ? (store.primaryVolume?.name ?? "Internal SSD") : smart.model,
                        valueColor: .white.opacity(0.9)
                    )
                    compactInfoRow(
                        dot: .white.opacity(0.45),
                        title: "韌體",
                        value: smart.firmware.isEmpty ? (store.primaryVolume?.fileSystem ?? "--") : smart.firmware,
                        valueColor: .white.opacity(0.82)
                    )
                    compactInfoRow(
                        dot: Self.writeColor,
                        title: "本次開機",
                        value: bootIOText,
                        valueColor: .white.opacity(0.85)
                    )
                    if let spare = smart.availableSpare {
                        let errs = smart.mediaErrors ?? 0
                        compactInfoRow(
                            dot: errs == 0 ? Self.healthGreen : .red,
                            title: "備用/錯誤",
                            value: "\(spare)% · \(errs) 錯誤",
                            valueColor: errs == 0 ? Self.healthGreen : .red
                        )
                    } else if let cycles = smart.powerCycles {
                        compactInfoRow(
                            dot: .white.opacity(0.45),
                            title: "通電次數",
                            value: "\(cycles) 次",
                            valueColor: .white.opacity(0.8)
                        )
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(HardwareVectorStyle.cardBackground(cornerRadius: 10))
    }
    
    private func volumeRow(_ vol: DiskVolumeInfo) -> some View {
        let barColor: Color = vol.usedFraction >= 0.90 ? .red : (vol.usedFraction >= 0.75 ? .orange : Self.readColor)
        let iconName = vol.isInternal ? "internaldrive.fill" : "externaldrive.fill"
        
        return VStack(spacing: 2.5) {
            HStack(spacing: 4) {
                Image(systemName: iconName)
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(vol.isInternal ? Self.readColor : Self.writeColor)
                
                Text(vol.name)
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)
                
                Spacer(minLength: 2)
                
                Text("餘 \(formatCompactBytes(Double(vol.availableBytes)))")
                    .font(.system(size: 8, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.75))
                
                if vol.isEjectable && !vol.isBootVolume {
                    Button {
                        store.ejectVolume(vol)
                    } label: {
                        Image(systemName: "eject.fill")
                            .font(.system(size: 7.5))
                            .foregroundStyle(.white.opacity(store.ejectingVolumeID == vol.id ? 0.35 : 0.75))
                    }
                    .buttonStyle(.plain)
                    .help("退出「\(vol.name)」")
                }
            }
            
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    HardwareVectorRoundedRect(cornerRadius: 2)
                        .fill(HardwareVectorStyle.fill(.white, opacity: 0.10))
                    HardwareVectorRoundedRect(cornerRadius: 2)
                        .fill(HardwareVectorStyle.fill(barColor, opacity: 0.92))
                        .frame(width: max(2, geo.size.width * vol.usedFraction))
                }
            }
            .frame(height: 3.5)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            HardwareVectorRoundedRect(cornerRadius: 6)
                .fill(HardwareVectorStyle.fill(.white, opacity: 0.05))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            store.openVolumeInFinder(vol)
        }
        .help("\(vol.name) (\(vol.fileSystem))\n已用 \(formatBytes(Double(vol.usedBytes))) / 總計 \(formatBytes(Double(vol.totalBytes))) · 點擊在 Finder 開啟")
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
                .font(.system(size: 8.5, weight: .semibold, design: .rounded))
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
    
    private func dynamicChartCeiling(for samples: [SSDDetailStore.Sample]) -> Double {
        let peak = samples.reduce(0.0) { max($0, max($1.readRate, $1.writeRate)) }
        let target = max(1_048_576.0, peak * 1.18) // minimum 1 MB/s scale
        let tiers: [Double] = [
            1_048_576,        // 1 MB/s
            5_242_880,        // 5 MB/s
            10_485_760,       // 10 MB/s
            26_214_400,       // 25 MB/s
            52_428_800,       // 50 MB/s
            104_857_600,      // 100 MB/s
            262_144_000,      // 250 MB/s
            524_288_000,      // 500 MB/s
            1_073_741_824,    // 1 GB/s
            2_147_483_648,    // 2 GB/s
            4_294_967_296,    // 4 GB/s
            8_589_934_592     // 8 GB/s
        ]
        for tier in tiers where target <= tier {
            return tier
        }
        return target
    }
    
    private func formatBytes(_ bytes: Double) -> String {
        guard bytes.isFinite && bytes >= 0 else { return "0 B" }
        let tb = 1_000_000_000_000.0
        let gb = 1_000_000_000.0
        let mb = 1_000_000.0
        let kb = 1_000.0
        if bytes >= tb {
            return String(format: "%.1f TB", bytes / tb)
        } else if bytes >= gb {
            let val = bytes / gb
            return val >= 100 ? String(format: "%.0f GB", val) : String(format: "%.1f GB", val)
        } else if bytes >= mb {
            return String(format: "%.0f MB", bytes / mb)
        } else if bytes >= kb {
            return String(format: "%.0f KB", bytes / kb)
        }
        return "0 B"
    }
    
    private func formatCompactBytes(_ bytes: Double) -> String {
        guard bytes.isFinite && bytes >= 0 else { return "0B" }
        let tb = 1_000_000_000_000.0
        let gb = 1_000_000_000.0
        let mb = 1_000_000.0
        let kb = 1_000.0
        if bytes >= tb {
            return String(format: "%.1fT", bytes / tb)
        } else if bytes >= gb {
            let v = bytes / gb
            return v >= 100 ? String(format: "%.0fG", v) : String(format: "%.1fG", v)
        } else if bytes >= mb {
            return String(format: "%.0fM", bytes / mb)
        } else if bytes >= kb {
            return String(format: "%.0fK", bytes / kb)
        }
        return "0B"
    }
    
    private func formatRate(_ bps: Double) -> String {
        guard bps.isFinite && bps >= 0 else { return "0 KB/s" }
        let gb = 1_073_741_824.0
        let mb = 1_048_576.0
        let kb = 1_024.0
        if bps >= gb {
            return String(format: "%.2f GB/s", bps / gb)
        } else if bps >= mb {
            let v = bps / mb
            return v >= 100 ? String(format: "%.0f MB/s", v) : String(format: "%.1f MB/s", v)
        } else if bps >= kb {
            return String(format: "%.0f KB/s", bps / kb)
        }
        return "0 KB/s"
    }
    
    private func formatCompactRate(_ bps: Double) -> String {
        guard bps.isFinite && bps >= 0 else { return "0K/s" }
        let gb = 1_073_741_824.0
        let mb = 1_048_576.0
        let kb = 1_024.0
        if bps >= gb {
            return String(format: "%.1fG/s", bps / gb)
        } else if bps >= mb {
            let v = bps / mb
            return v >= 100 ? String(format: "%.0fM/s", v) : String(format: "%.1fM/s", v)
        } else if bps >= kb {
            return String(format: "%.0fK/s", bps / kb)
        }
        return "0K/s"
    }
    
    private static let hoursFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()
    
    private func formatHours(_ hours: UInt64) -> String {
        if hours >= 1000 {
            let s = Self.hoursFormatter.string(from: NSNumber(value: hours)) ?? "\(hours)"
            return "\(s) 時"
        }
        return "\(hours) 小時"
    }
}

// MARK: - Pure Vector SSD Throughput Line Chart (No Offscreen Canvas)

private enum SSDChartSeries: Sendable {
    case read
    case write
}

private struct SSDLineChart: View {
    let samples: [SSDDetailStore.Sample]
    let maxPoints: Int
    let ceiling: Double
    let scaleLabel: String
    @Binding var hoveredIndex: Int?
    
    private let readColor = Color(red: 0.24, green: 0.80, blue: 0.98)
    private let writeColor = Color(red: 1.0, green: 0.56, blue: 0.26)
    
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let safeCeiling = max(1.0, ceiling)
            
            ZStack(alignment: .topLeading) {
                Path { path in
                    for frac in [0.25, 0.5, 0.75] {
                        let y = h * (1 - frac)
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: w, y: y))
                    }
                }
                .stroke(
                    Color.white.opacity(0.08),
                    style: StrokeStyle(lineWidth: 0.75, dash: [2.5, 3])
                )
                
                Text(scaleLabel)
                    .font(.system(size: 7.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.42))
                    .padding(.leading, 3)
                    .padding(.top, 1)
                
                if samples.count >= 2 {
                    SSDSeriesAreaPath(samples: samples, maxPoints: maxPoints, ceiling: safeCeiling, series: .read)
                        .fill(
                            LinearGradient(
                                colors: [readColor.opacity(0.28), readColor.opacity(0.01)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    
                    SSDSeriesAreaPath(samples: samples, maxPoints: maxPoints, ceiling: safeCeiling, series: .write)
                        .fill(
                            LinearGradient(
                                colors: [writeColor.opacity(0.24), writeColor.opacity(0.01)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    
                    SSDSeriesLinePath(samples: samples, maxPoints: maxPoints, ceiling: safeCeiling, series: .read)
                        .stroke(readColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    
                    SSDSeriesLinePath(samples: samples, maxPoints: maxPoints, ceiling: safeCeiling, series: .write)
                        .stroke(writeColor, style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                }
                
                if let idx = hoveredIndex, samples.indices.contains(idx), samples.count >= 2 {
                    let x = xForSampleIndex(idx, width: w)
                    let readNorm = min(max(samples[idx].readRate / safeCeiling, 0), 1)
                    let writeNorm = min(max(samples[idx].writeRate / safeCeiling, 0), 1)
                    let yRead = h - readNorm * (h - 4) - 2
                    let yWrite = h - writeNorm * (h - 4) - 2
                    
                    Path { p in
                        p.move(to: CGPoint(x: x, y: 0))
                        p.addLine(to: CGPoint(x: x, y: h))
                    }
                    .stroke(Color.white.opacity(0.35), lineWidth: 1)
                    
                    Circle()
                        .fill(readColor)
                        .frame(width: 5.5, height: 5.5)
                        .position(x: x, y: yRead)
                    
                    Circle()
                        .fill(writeColor)
                        .frame(width: 5, height: 5)
                        .position(x: x, y: yWrite)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hoveredIndex = sampleIndexForX(location.x, width: w)
                case .ended:
                    hoveredIndex = nil
                }
            }
        }
    }
    
    private func xForSampleIndex(_ index: Int, width: CGFloat) -> CGFloat {
        let count = samples.count
        let slotCount = max(maxPoints - 1, 1)
        let startSlot = max(0, maxPoints - count)
        let stepX = width / CGFloat(slotCount)
        return CGFloat(startSlot + index) * stepX
    }
    
    private func sampleIndexForX(_ x: CGFloat, width: CGFloat) -> Int? {
        guard !samples.isEmpty, width > 0 else { return nil }
        let slotCount = max(maxPoints - 1, 1)
        let startSlot = max(0, maxPoints - samples.count)
        let stepX = width / CGFloat(slotCount)
        let slot = Int(round(x / stepX))
        let idx = slot - startSlot
        guard samples.indices.contains(idx) else { return nil }
        return idx
    }
}

private struct SSDSeriesLinePath: Shape {
    let samples: [SSDDetailStore.Sample]
    let maxPoints: Int
    let ceiling: Double
    let series: SSDChartSeries
    
    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard samples.count >= 2, rect.width > 0, rect.height > 0 else { return path }
        let slotCount = max(maxPoints - 1, 1)
        let startSlot = max(0, maxPoints - samples.count)
        let stepX = rect.width / CGFloat(slotCount)
        let safeCeiling = max(1.0, ceiling)
        
        for (i, sample) in samples.enumerated() {
            let x = CGFloat(startSlot + i) * stepX
            let raw = (series == .read) ? sample.readRate : sample.writeRate
            let v = min(max(raw / safeCeiling, 0), 1)
            let y = rect.height - CGFloat(v) * (rect.height - 4) - 2
            if i == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        return path
    }
}

private struct SSDSeriesAreaPath: Shape {
    let samples: [SSDDetailStore.Sample]
    let maxPoints: Int
    let ceiling: Double
    let series: SSDChartSeries
    
    func path(in rect: CGRect) -> Path {
        var path = SSDSeriesLinePath(samples: samples, maxPoints: maxPoints, ceiling: ceiling, series: series).path(in: rect)
        guard samples.count >= 2, rect.width > 0, rect.height > 0 else { return path }
        let slotCount = max(maxPoints - 1, 1)
        let startSlot = max(0, maxPoints - samples.count)
        let stepX = rect.width / CGFloat(slotCount)
        let firstX = CGFloat(startSlot) * stepX
        let lastX = CGFloat(startSlot + samples.count - 1) * stepX
        path.addLine(to: CGPoint(x: lastX, y: rect.height))
        path.addLine(to: CGPoint(x: firstX, y: rect.height))
        path.closeSubpath()
        return path
    }
}
