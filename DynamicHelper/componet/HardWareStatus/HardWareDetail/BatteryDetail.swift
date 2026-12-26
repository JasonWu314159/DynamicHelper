//
//  BatteryDetail.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/9/29.
//

import SwiftUI
import AppKit

// MARK: - Persistent Battery Detail Store

final class BatteryDetailStore: ObservableObject {
    static let shared = BatteryDetailStore()
    
    struct PowerSample: Equatable, Sendable {
        let watts: Double       // absolute battery watts (W)
        let signedWatts: Double // + charging, - discharging
        let isCharging: Bool
    }
    
    struct ProcessItem: Identifiable {
        let id: Int
        let pid: Int
        let name: String
        let impact: Double
        let icon: NSImage
        let revealURL: URL?
        let canForceQuit: Bool
    }
    
    static let maxHistoryCount = 60
    
    @Published private(set) var battery: Battery_Usage? = nil
    @Published private(set) var signedBatteryWatts: Double = 0
    @Published private(set) var systemTotalWatts: Double? = nil
    @Published private(set) var isLowPowerMode: Bool = false
    @Published private(set) var history: [PowerSample] = []
    @Published private(set) var topProcesses: [ProcessItem] = []
    
    private let workerQueue = DispatchQueue(label: "com.jason.DynamicHelper.BatteryDetailQueue", qos: .utility)
    private let processQueue = DispatchQueue(label: "com.jason.DynamicHelper.BatteryProcessQueue", qos: .utility)
    private var timer: Timer?
    private var isUpdating = false
    private var isUpdatingProcesses = false
    private var tickCount: Int = 0
    private var iconCache: [Int: NSImage] = [:]
    private var urlCache: [Int: URL] = [:]
    private let selfPID = Int(ProcessInfo.processInfo.processIdentifier)
    
    private init() {}
    
    func startMonitoring() {
        stopMonitoring()
        tickCount = 0
        refreshTelemetry()
        refreshProcessesNow()
        let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !IslandTypeManager.shared.checkNowIslandTypeIs(.Hardware) || StatusModel.shared.nowType != .bettery {
                self.stopMonitoring()
                return
            }
            self.tickCount += 1
            self.refreshTelemetry()
            // 每 4 秒更新高耗電程式（`top -o power -l 2` 需 1s 採樣，避免耗電）
            if self.tickCount % 4 == 0 {
                self.refreshProcessesNow()
            }
        }
        t.tolerance = 0.1
        timer = t
    }
    
    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }
    
    func refreshProcessesNow() {
        guard !isUpdatingProcesses else { return }
        isUpdatingProcesses = true
        processQueue.async { [weak self] in
            guard let self else { return }
            let raw = BatteryProcessReader.shared.read()
            DispatchQueue.main.async {
                self.isUpdatingProcesses = false
                self.applyProcesses(raw)
            }
        }
    }
    
    private func refreshTelemetry() {
        guard !isUpdating else { return }
        isUpdating = true
        
        workerQueue.async { [weak self] in
            guard let self else { return }
            let usage = BatteryMonitor.shared.read()
            let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            let pstr = SMC.shared.getValue("PSTR")
            let validPstr: Double? = (pstr != nil && pstr!.isFinite && pstr! > 0 && pstr! < 300) ? pstr : nil
            
            var signedW: Double = 0
            if let usage {
                let rawW = usage.voltage * Double(usage.amperage) / 1000.0
                if rawW.isFinite && abs(rawW) < 250 {
                    signedW = rawW
                } else if let ppbr = SMC.shared.getValue("PPBR"), ppbr.isFinite && ppbr >= 0 && ppbr < 250 {
                    signedW = usage.isCharging ? ppbr : -ppbr
                }
            }
            
            DispatchQueue.main.async {
                self.isUpdating = false
                self.battery = usage
                self.signedBatteryWatts = signedW
                self.systemTotalWatts = validPstr
                self.isLowPowerMode = lowPower
                
                if let usage {
                    let sample = PowerSample(
                        watts: abs(signedW),
                        signedWatts: signedW,
                        isCharging: usage.isCharging || signedW > 0.2
                    )
                    self.history.append(sample)
                    if self.history.count > Self.maxHistoryCount {
                        self.history.removeFirst(self.history.count - Self.maxHistoryCount)
                    }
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
                impact: max(0, proc.usage),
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

// MARK: - Battery Detail View (2 Full-Width Swipeable Pages, Zero ScrollView)

struct BatteryDetail: View {
    @ObservedObject private var store = BatteryDetailStore.shared
    @StateObject private var pager = HardwarePageSwipeController(pageCount: 2)
    
    @State private var hoveredChartIndex: Int? = nil
    @State private var hoveredProcessPID: Int? = nil
    @State private var copiedPIDFeedback: Bool = false
    @State private var copyFeedbackWorkItem: DispatchWorkItem? = nil
    
    private static let chargeGreen = Color(red: 0.34, green: 0.90, blue: 0.56)
    private static let dischargeCyan = Color(red: 0.28, green: 0.78, blue: 1.0)
    private static let lowPowerYellow = Color(red: 1.0, green: 0.80, blue: 0.26)
    
    var body: some View {
        HardwareTwoPageContainer(
            pager: pager,
            accentColor: primaryAccentColor(),
            page1Title: "電量與功率",
            page2Title: "耗電與電氣"
        ) {
            pageOneOverview
        } page2: {
            pageTwoProcessesAndElectrical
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
    
    // MARK: - Page 1: Level & Power | 60s Power Chart | Health & Adapter
    
    private var pageOneOverview: some View {
        HStack(spacing: 8) {
            batteryStatusCard
                .frame(width: 154)
            
            batteryPowerChartCard
                .frame(maxWidth: .infinity)
            
            healthAndAdapterCard
                .frame(width: 164)
        }
    }
    
    // MARK: - Page 2: Top 8 Power-Consuming Apps (2x4 Grid) | Electrical Details
    
    private var pageTwoProcessesAndElectrical: some View {
        HStack(spacing: 8) {
            powerProcessesGridCard
                .frame(maxWidth: .infinity)
            
            electricalDetailsCard
                .frame(width: 190)
        }
    }
    
    // MARK: - Page 1 Left: Battery Level, Time Estimate, Power & Temp
    
    private var batteryStatusCard: some View {
        let b = store.battery
        let level = min(max(b?.level ?? 0, 0), 1)
        let pctInt = Int((level * 100).rounded())
        let levelColor = batteryLevelColor(level: level, isCharging: b?.isCharging ?? false)
        let (statusText, statusColor) = batteryStatusBadge(b)
        
        return VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text(b != nil ? "\(pctInt)%" : "AC")
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                Spacer(minLength: 2)
                Text(statusText)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        HardwareVectorRoundedRect(cornerRadius: 4)
                            .fill(HardwareVectorStyle.fill(statusColor, opacity: 0.20))
                    )
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            // Horizontal battery fill bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    HardwareVectorRoundedRect(cornerRadius: 3.5)
                        .fill(HardwareVectorStyle.fill(.white, opacity: 0.09))
                    HardwareVectorRoundedRect(cornerRadius: 3.5)
                        .fill(
                            LinearGradient(
                                colors: [levelColor.opacity(0.75), levelColor],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(level > 0.01 ? 4 : 0, geo.size.width * level))
                }
            }
            .frame(height: 7.5)
            .padding(.horizontal, 8)
            
            // Remaining / charging time estimate
            HStack(spacing: 3) {
                Image(systemName: (b?.isCharging ?? false) ? "bolt.fill" : "clock")
                    .font(.system(size: 8))
                    .foregroundStyle(statusColor)
                Text(formattedTimeEstimate(b))
                    .font(.system(size: 8.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            
            Spacer(minLength: 0)
            
            // Live Battery Power + Battery Temperature mini tiles
            HStack(spacing: 4) {
                let w = store.signedBatteryWatts
                let wColor: Color = w > 0.3 ? Self.chargeGreen : (w < -18 ? .orange : Self.dischargeCyan)
                telemetryTile(
                    title: "電池功率",
                    value: formattedSignedWatts(w),
                    accent: wColor
                )
                
                let temp = b?.temperature ?? 0
                telemetryTile(
                    title: "電池溫度",
                    value: temp > 0 ? String(format: "%.1fºC", temp) : "--",
                    accent: temp > 40 ? .red : (temp > 35 ? .orange : .white)
                )
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HardwareVectorStyle.cardBackground(cornerRadius: 10))
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) {
                PowerMonitor.openActivityMonitor()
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
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 5.5)
        .padding(.vertical, 3)
        .background(
            HardwareVectorRoundedRect(cornerRadius: 6)
                .fill(HardwareVectorStyle.fill(.white, opacity: 0.06))
        )
    }
    
    // MARK: - Page 1 Middle: 60s Battery Wattage Trend Chart
    
    private var batteryPowerChartCard: some View {
        let samples = store.history
        let peakW = samples.map(\.watts).max() ?? 0
        let ceilingW = computePowerCeiling(peakW)
        let inspected: BatteryDetailStore.PowerSample? = {
            guard let idx = hoveredChartIndex, samples.indices.contains(idx) else { return nil }
            return samples[idx]
        }()
        let lineColor = (store.battery?.isCharging ?? false) || store.signedBatteryWatts > 0.3
            ? Self.chargeGreen
            : Self.dischargeCyan
        let voltText = (store.battery?.voltage ?? 0) > 0 ? String(format: "%.2fV", store.battery?.voltage ?? 0) : "--V"
        let ampText = store.battery != nil ? "\(store.battery!.amperage)mA" : "--mA"
        
        return VStack(spacing: 3) {
            HStack(spacing: 6) {
                Text("充放電功率")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                if let s = inspected {
                    Text(formattedSignedWatts(s.signedWatts))
                        .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(s.isCharging ? Self.chargeGreen : Self.dischargeCyan)
                } else {
                    Text(String(format: "峰值 %.1f W", peakW))
                        .font(.system(size: 8, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            BatteryPowerLineChart(
                samples: samples,
                maxPoints: BatteryDetailStore.maxHistoryCount,
                ceilingWatts: ceilingW,
                lineColor: lineColor,
                hoveredIndex: $hoveredChartIndex
            )
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            
            HStack {
                Text("\(BatteryDetailStore.maxHistoryCount)s 前")
                Spacer()
                Text("\(voltText) · \(ampText)")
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
    
    // MARK: - Page 1 Right: Health, Cycles & Adapter Card
    
    private var healthAndAdapterCard: some View {
        let b = store.battery
        let health = b?.health ?? 0
        let healthFrac = min(max(Double(health) / 100.0, 0), 1)
        let healthColor: Color = health >= 85 ? Self.chargeGreen : (health >= 75 ? .orange : .red)
        let adapterText: String = {
            if let w = b?.ACwatts, w > 0 { return "\(w) W 電源" }
            if b?.isBatteryPowered == false { return "外接電源" }
            return "電池供電"
        }()
        let sysPowerText: String = {
            if let w = store.systemTotalWatts { return String(format: "%.1f W", w) }
            return "--"
        }()
        
        return VStack(spacing: 4) {
            HStack {
                Text("健康與供電")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer()
                if health > 0 {
                    Text("\(health)%")
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(healthColor)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    HardwareVectorRoundedRect(cornerRadius: 3)
                        .fill(HardwareVectorStyle.fill(.white, opacity: 0.09))
                    HardwareVectorRoundedRect(cornerRadius: 3)
                        .fill(HardwareVectorStyle.fill(healthColor, opacity: 0.92))
                        .frame(width: max(health > 0 ? 4 : 0, geo.size.width * healthFrac))
                }
            }
            .frame(height: 6)
            .padding(.horizontal, 8)
            
            VStack(spacing: 3.5) {
                compactInfoRow(dot: healthColor, title: "循環次數", value: b != nil ? "\(b!.cycles) 次" : "--", valueColor: .white.opacity(0.92))
                compactInfoRow(dot: Self.dischargeCyan, title: "電源來源", value: adapterText, valueColor: .white.opacity(0.88))
                compactInfoRow(dot: .orange, title: "整機功耗", value: sysPowerText, valueColor: .white.opacity(0.88))
            }
            .padding(.horizontal, 8)
            
            Spacer(minLength: 0)
            
            Button {
                pager.selectPage(1)
            } label: {
                HStack(spacing: 3) {
                    Text("左滑看耗電與電氣")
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
    
    // MARK: - Page 2 Left: Top 8 Power-Consuming Apps (2x4 Grid, Zero ScrollView)
    
    private var powerProcessesGridCard: some View {
        let leftCol = Array(store.topProcesses.prefix(4))
        let rightCol = Array(store.topProcesses.dropFirst(4).prefix(4))
        let maxImpact = max(10.0, store.topProcesses.map(\.impact).max() ?? 10.0)
        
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
                
                Text("高耗電程式")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                
                Spacer()
                
                if copiedPIDFeedback {
                    Text("已複製 PID")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(Self.chargeGreen)
                } else {
                    Text("能耗衝擊 · 右鍵操作")
                        .font(.system(size: 8))
                        .foregroundStyle(.white.opacity(0.48))
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            if store.topProcesses.isEmpty {
                Spacer()
                Text("採樣耗電排行中…")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
            } else {
                HStack(alignment: .top, spacing: 6) {
                    VStack(spacing: 3) {
                        ForEach(leftCol) { proc in
                            powerProcessRow(proc, maxImpact: maxImpact)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    
                    VStack(spacing: 3) {
                        ForEach(rightCol) { proc in
                            powerProcessRow(proc, maxImpact: maxImpact)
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
    
    private func powerProcessRow(_ proc: BatteryDetailStore.ProcessItem, maxImpact: Double) -> some View {
        let ratio = min(max(proc.impact / maxImpact, 0), 1)
        let accent: Color = proc.impact >= 40 ? .red : (proc.impact >= 15 ? .orange : Self.lowPowerYellow)
        let isHovered = hoveredProcessPID == proc.pid
        
        return ZStack(alignment: .leading) {
            GeometryReader { geo in
                HardwareVectorRoundedRect(cornerRadius: 4)
                    .fill(HardwareVectorStyle.fill(accent, opacity: isHovered ? 0.30 : 0.22))
                    .frame(width: proc.impact > 0 ? max(3, geo.size.width * ratio) : 0)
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
                
                Text(String(format: "%.1f", proc.impact))
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(proc.impact >= 40 ? .red : (proc.impact >= 15 ? .orange : .white.opacity(0.88)))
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
        .help("\(proc.name) (PID: \(proc.pid)) · 能耗衝擊 \(String(format: "%.1f", proc.impact)) · 右鍵操作")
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
    
    // MARK: - Page 2 Right: Electrical & Capacity Details
    
    private var electricalDetailsCard: some View {
        let b = store.battery
        let chargeInput: String = {
            guard let b, b.chargingVoltage > 0 && b.chargingCurrent > 0 else { return "未充電" }
            let v = Double(b.chargingVoltage) / 1000.0
            let a = Double(b.chargingCurrent) / 1000.0
            return String(format: "%.1fV · %.2fA", v, a)
        }()
        
        return VStack(spacing: 4.5) {
            HStack {
                Text("電氣與容量")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer()
                if b?.optimizedChargingEngaged == true {
                    Text("最佳化")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            VStack(spacing: 4) {
                compactInfoRow(dot: Self.chargeGreen, title: "目前容量", value: b != nil ? "\(b!.currentCapacity) mAh" : "--", valueColor: .white.opacity(0.92))
                compactInfoRow(dot: Self.dischargeCyan, title: "最大容量", value: b != nil ? "\(b!.maxCapacity) mAh" : "--", valueColor: .white.opacity(0.88))
                compactInfoRow(dot: .gray.opacity(0.6), title: "設計容量", value: b != nil ? "\(b!.designedCapacity) mAh" : "--", valueColor: .white.opacity(0.75))
                compactInfoRow(dot: .orange, title: "充電輸入", value: chargeInput, valueColor: .white.opacity(0.88))
                compactInfoRow(
                    dot: store.isLowPowerMode ? Self.lowPowerYellow : .gray.opacity(0.6),
                    title: "低耗電模式",
                    value: store.isLowPowerMode ? "已開啟" : "未開啟",
                    valueColor: store.isLowPowerMode ? Self.lowPowerYellow : .white.opacity(0.65)
                )
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(HardwareVectorStyle.cardBackground(cornerRadius: 10))
    }
    
    // MARK: - Helpers
    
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
    
    private func primaryAccentColor() -> Color {
        if store.isLowPowerMode { return Self.lowPowerYellow }
        if store.battery?.isCharging == true { return Self.chargeGreen }
        return Self.dischargeCyan
    }
    
    private func batteryLevelColor(level: Double, isCharging: Bool) -> Color {
        if store.isLowPowerMode { return Self.lowPowerYellow }
        if isCharging { return Self.chargeGreen }
        if level <= 0.15 { return .red }
        if level <= 0.30 { return .orange }
        return Self.chargeGreen
    }
    
    private func batteryStatusBadge(_ b: Battery_Usage?) -> (String, Color) {
        guard let b else { return ("外接電源", Self.dischargeCyan) }
        if store.isLowPowerMode { return ("低耗電", Self.lowPowerYellow) }
        if b.isCharging { return ("充電中", Self.chargeGreen) }
        if b.optimizedChargingEngaged { return ("最佳化", .orange) }
        if b.isCharged || !b.isBatteryPowered { return ("已充飽", Self.chargeGreen) }
        return ("電池供電", Self.dischargeCyan)
    }
    
    private func formattedTimeEstimate(_ b: Battery_Usage?) -> String {
        guard let b else { return "此 Mac 無內建電池" }
        if b.isCharging {
            if b.timeToCharge > 0 && b.timeToCharge < 1440 {
                return "充滿還需 \(formatMinutes(b.timeToCharge))"
            }
            return "計算充電時間…"
        }
        if !b.isBatteryPowered {
            return b.isCharged ? "已充飽 · 外接供電" : "外接電源供電中"
        }
        if b.timeToEmpty > 0 && b.timeToEmpty < 2880 {
            return "剩餘 \(formatMinutes(b.timeToEmpty))"
        }
        return "計算剩餘時間…"
    }
    
    private func formatMinutes(_ mins: Int) -> String {
        let h = mins / 60
        let m = mins % 60
        if h > 0 { return "\(h)時 \(m)分" }
        return "\(m)分"
    }
    
    private func formattedSignedWatts(_ w: Double) -> String {
        guard w.isFinite else { return "-- W" }
        if abs(w) < 0.05 { return "0.0 W" }
        let sign = w > 0 ? "+" : "-"
        return String(format: "%@%.1f W", sign, abs(w))
    }
    
    private func computePowerCeiling(_ peakW: Double) -> Double {
        let steps: [Double] = [10, 20, 35, 50, 75, 100, 150]
        let target = peakW * 1.15
        for step in steps where target <= step { return step }
        return max(150, target)
    }
}

// MARK: - Pure Vector Battery Wattage Line Chart

private struct BatteryPowerLineChart: View {
    let samples: [BatteryDetailStore.PowerSample]
    let maxPoints: Int
    let ceilingWatts: Double
    let lineColor: Color
    @Binding var hoveredIndex: Int?
    
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let stepX = w / CGFloat(max(1, maxPoints - 1))
            let startOffset = maxPoints - samples.count
            let ceiling = max(1, ceilingWatts)
            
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
                    BatterySeriesAreaPath(samples: samples, maxPoints: maxPoints, ceiling: ceiling)
                        .fill(
                            LinearGradient(
                                colors: [lineColor.opacity(0.35), lineColor.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    BatterySeriesLinePath(samples: samples, maxPoints: maxPoints, ceiling: ceiling)
                        .stroke(lineColor, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                    
                    if let latest = samples.last {
                        let lastX = CGFloat(startOffset + samples.count - 1) * stepX
                        let lastY = h * (1.0 - CGFloat(min(max(latest.watts / ceiling, 0), 1)))
                        Circle().fill(lineColor.opacity(0.35)).frame(width: 8, height: 8).position(x: lastX, y: lastY)
                        Circle().fill(Color.white).frame(width: 4, height: 4).position(x: lastX, y: lastY)
                    }
                    
                    if let idx = hoveredIndex, samples.indices.contains(idx) {
                        let x = CGFloat(startOffset + idx) * stepX
                        let y = h * (1.0 - CGFloat(min(max(samples[idx].watts / ceiling, 0), 1)))
                        Rectangle().fill(Color.white.opacity(0.35)).frame(width: 0.8, height: h).position(x: x, y: h * 0.5)
                        Circle().fill(Color.white).frame(width: 5, height: 5).position(x: x, y: y)
                    }
                }
                
                Text(String(format: "%.0fW", ceiling))
                    .font(.system(size: 7, design: .rounded))
                    .foregroundStyle(.white.opacity(0.4))
                    .offset(x: 2, y: 0)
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

private struct BatterySeriesLinePath: Shape {
    let samples: [BatteryDetailStore.PowerSample]
    let maxPoints: Int
    let ceiling: Double
    
    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard !samples.isEmpty, rect.width > 1, rect.height > 1 else { return path }
        let stepX = rect.width / CGFloat(max(1, maxPoints - 1))
        let startOffset = maxPoints - samples.count
        for (i, s) in samples.enumerated() {
            let x = CGFloat(startOffset + i) * stepX
            let v = min(max(s.watts / ceiling, 0), 1)
            let y = rect.height * (1.0 - CGFloat(v))
            if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
            else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        return path
    }
}

private struct BatterySeriesAreaPath: Shape {
    let samples: [BatteryDetailStore.PowerSample]
    let maxPoints: Int
    let ceiling: Double
    
    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard !samples.isEmpty, rect.width > 1, rect.height > 1 else { return path }
        let stepX = rect.width / CGFloat(max(1, maxPoints - 1))
        let startOffset = maxPoints - samples.count
        for (i, s) in samples.enumerated() {
            let x = CGFloat(startOffset + i) * stepX
            let v = min(max(s.watts / ceiling, 0), 1)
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
