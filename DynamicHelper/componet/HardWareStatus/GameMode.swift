//
//  GameMode.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/9/28.
//

import SwiftUI


struct GameModeHardwareInfoView: View {
    var compactDetail: CompactActivityDetail? = nil
    @ObservedObject private var power = PowerMonitor.shared
    @State private var isVisible = false
    @AppStorage(InteractionPreferences.gameInterval) private var refreshInterval = 1.0
    @State private var timer: Timer?
    @State private var cpuLoad: CPU_Load = CPU_Load()
    @State private var ramLoad: RAM_Usage?
    @State private var gpuLoad: [GPU_Info] = []
    @State private var averageTemp: Double = 0
    @State private var currentFPS: Double = 0
    @State private var hasFPS: Bool = false
    @State private var isUpdating: Bool = false
    
    init(compactDetail: CompactActivityDetail? = nil) {
        self.compactDetail = compactDetail
    }

    private static let gameModeQueue = DispatchQueue(label: "com.jason.DynamicHelper.GameModeQueue", qos: .utility)
    
    var body: some View {
        Group {
            if let compactDetail {
                compactMetrics(compactDetail)
            } else {
                GeometryReader { proxy in
                    let size = proxy.size.height
                    HStack(spacing: 5) {
                        UsageTextView(title: "CPU", value: cpuLoad.totalUsage, size: size)
                        UsageTextView(title: "GPU", value: (gpuLoad.first?.utilization ?? 0), size: size)
                        UsageTextView(title: "RAM", value: (ramLoad?.used ?? 0) / (ramLoad?.total ?? 1), size: size)
                        Spacer()
                        if hasFPS {
                            UsageTextView(title: "FPS", value: currentFPS, size: size, Unit: .fps)
                        }
                        UsageTextView(title: "TEMP", value: averageTemp, size: size, Unit: .Celsius)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading,15)
            }
        }
        .onAppear{
            isVisible = true
            power.refreshNow()
            startMonitoring()
        }
        .onChange(of: refreshInterval) { _, _ in
            if timer != nil { startMonitoring() }
        }
        .onDisappear(){
            isVisible = false
            stopMonitoring()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in
            stopMonitoring()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidWakeNotification)) { _ in
            if isVisible {
                startMonitoring()
            }
        }
    }
    
    private func compactMetrics(_ detail: CompactActivityDetail) -> some View {
        HStack(spacing: 3) {
            cpuMetric
            gpuMetric
            if detail != .minimal { ramMetric; temperatureMetric }
            if detail == .full {
                if hasFPS { fpsMetric }
                batteryMetric
            }
        }
    }

    private var cpuMetric: some View { metric("CPU", percent(cpuLoad.totalUsage)) }
    private var gpuMetric: some View { metric("GPU", percent(gpuLoad.first?.utilization ?? 0)) }
    private var ramMetric: some View { metric("RAM", percent((ramLoad?.used ?? 0) / (ramLoad?.total ?? 1))) }
    private var temperatureMetric: some View { metric("TEMP", String(format: "%.0f°", averageTemp)) }
    private var fpsMetric: some View { metric("FPS", String(format: "%.0f", currentFPS)) }
    private var batteryMetric: some View { metric("BAT", "\(power.batteryInfo.percentage)%") }

    private func percent(_ value: Double) -> String { String(format: "%.0f%%", value * 100) }
    private func metric(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.system(size: 8, weight: .medium)).foregroundStyle(.white.opacity(0.55))
            Text(value).font(.system(size: 11, weight: .semibold, design: .monospaced))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity)
    }

    func startMonitoring() {
        stopMonitoring()
        UpdateHardwareInfo()
        let t = Timer.scheduledTimer(withTimeInterval: InteractionPreferences.refreshInterval, repeats: true) { _ in
            if !isVisible {
                stopMonitoring()
                return
            }
            UpdateHardwareInfo()
        }
        t.tolerance = 0.1
        timer = t
    }
    
    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }
    
    func UpdateHardwareInfo() {
        guard !isUpdating else { return }
        isUpdating = true
        
        Self.gameModeQueue.async {
            let newCpu = CPULoadReader.shared.read() ?? CPU_Load()
            let newGpu = GPUsInfoReader.shared.read() ?? []
            let newRam = RAMStateMonitor.shared.read()
            let gpuTelemetry = GPUTelemetryReader.shared.readTelemetry()
            let sensors = SensorsReader.shared.read()
            
            var sum: Double = 0
            var count: Int = 0
            for sensor in sensors where sensor.group == .CPU && sensor.type == .temperature && !sensor.isComputed && sensor.name.lowercased().contains("core") {
                sum += sensor.value
                count += 1
            }
            let avgTemp = count > 0 ? sum / Double(count) : 0
            
            DispatchQueue.main.async {
                self.isUpdating = false
                self.cpuLoad = newCpu
                self.gpuLoad = newGpu
                self.ramLoad = newRam
                self.averageTemp = avgTemp
                if let fps = gpuTelemetry.swapFPS {
                    self.currentFPS = fps
                    self.hasFPS = true
                }
            }
        }
    }
}

struct UsageTextView: View {
    
    var title: String
    var value: TextFormat
    var size: CGFloat
    var color: Color = .white
    @State var maxWidth: CGFloat = 0
    
    init(title: String, value: Double, size: CGFloat, Unit: TextFormat.unit = .percent){
        self.title = title
        self.value = TextFormat(value,Unit: Unit)
        self.size = size
        if self.value.Unit == .percent{
            if value > 0.7 && value <= 0.9  {
                self.color = .orange
            }
            else if value > 0.9 {
                self.color = .red
            }else{
                self.color = .white
            }
        }else if Unit == .Celsius{
            if value > 60 && value <= 85 {
                self.color = .orange
            }else if value > 85 {
                self.color = .red
            }else{
                self.color = .white
            }
        }else if Unit == .fps{
            if value >= 55 {
                self.color = Color(red: 0.45, green: 0.92, blue: 0.65)
            } else {
                self.color = .white
            }
        }
    }

    var body: some View {
        let formatted = value.toString()
        Text("\(title)\n\(formatted)")
            .foregroundStyle(color)
            .font(.system(size: size / 3.5).monospaced())
            .fontWeight(.bold)
            .frame(width: maxWidth, height: size, alignment: .center)
            .multilineTextAlignment(.center)
            .onAppear {
                getWidthSize(formatted)
            }
            .onChange(of: title){
                getWidthSize(formatted)
            }
            .onChange(of: formatted){ _, newText in
                getWidthSize(newText)
            }
    }
    
    
    func getWidthSize(_ formattedValue: String){
        let len = max(title.count, formattedValue.count)
        let candidate = (size / 3.5) * CGFloat(max(2, len - 1)) + 2
        if candidate > maxWidth {
            maxWidth = candidate
        }
    }
    
}
