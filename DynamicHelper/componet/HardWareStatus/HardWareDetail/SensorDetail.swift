//
//  SensorDetail.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/9/29.
//

import SwiftUI

struct SensorDetail: View {
    @State private var AirportTemp: TextFormat = TextFormat(0,Unit: .Celsius)
    @State private var NandTemp: TextFormat = TextFormat(0,Unit: .Celsius)
    @State private var HottestCPUTemp: TextFormat = TextFormat(0,Unit: .Celsius)
    @State private var AvgCPUTemp: TextFormat = TextFormat(0,Unit: .Celsius)
    @State private var CPUeCoreTemp: [Double] = []
    
    @State private var CPUPower: TextFormat = TextFormat(0,Unit: .Power)
    @State private var GPUPower: TextFormat = TextFormat(0,Unit: .Power)
    @State private var RAMPower: TextFormat = TextFormat(0,Unit: .Power)
    @State private var NPUPower: TextFormat = TextFormat(0,Unit: .Power)
    @State private var PCIPower: TextFormat = TextFormat(0,Unit: .Power)
    @State private var AvgSysPower: TextFormat = TextFormat(0,Unit: .Power)
    @State private var MmtSysPower: TextFormat = TextFormat(0,Unit: .Power)
    
    @State private var BatteryTemp: [Double] = []
    @State private var BatteryPower: TextFormat = TextFormat(0,Unit: .Power)
    @State private var DCInVolt: TextFormat = TextFormat(0,Unit: .Volt)
    @State private var _12Vrail: TextFormat = TextFormat(0,Unit: .Volt)
    @State private var DCInAmpere: TextFormat = TextFormat(0,Unit: .ampere)
    @State private var DCInPower: TextFormat = TextFormat(0,Unit: .Power)
    @State private var TtlSysCspt: TextFormat = TextFormat(0,Unit: .Energy)
    
    @State private var timer: Timer? = nil
    @State private var isUpdating: Bool = false
    
    private static let sensorQueue = DispatchQueue(label: "com.jason.DynamicHelper.SensorDetailQueue", qos: .utility)
    
    var body: some View {
        HStack(spacing: 10){
            Group{
                BoardTemperture
                BoardPower
            }
            .padding(.horizontal,5)
            .background(
                Color.gray.opacity(0.2)
                .clipShape(RoundedRectangle(cornerRadius: 10,style: .continuous))
            )
            battery
            
        }
        .padding(.horizontal,20)
        .padding(.vertical,5)
        .onAppear{
            startMonitoring()
        }
        .onDisappear{
            stopMonitoring()
        }
    }
    
    private var BoardTemperture: some View{
        VStack(spacing:0){
            Text("溫度")
                .foregroundStyle(.white.opacity(0.9))
            Spacer()
            MetricTile(
                title: "Wifi模組",
                value: AirportTemp.toString(),
                color: .white
                
            )
            MetricTile(
                title: "SSD顆粒",
                value: NandTemp.toString(),
                color: .white
            )
            ForEach(CPUeCoreTemp.indices,id:\.self){ i in
                let temp:TextFormat = TextFormat(CPUeCoreTemp[i],Unit: .Celsius)
                MetricTile(
                    title: "效能核心 \(i+1)",
                    value: temp.toString(),
                    color: .white
                ) 
            }
            MetricTile(
                title: "核心最高溫",
                value: HottestCPUTemp.toString(),
                color: .white
            )
            MetricTile(
                title: "核心平均溫",
                value: AvgCPUTemp.toString(),
                color: .white
            )
        }
    }
    
    private var BoardPower: some View{
        VStack(spacing:0){
            Text("功率")
                .foregroundStyle(.white.opacity(0.9))
            Spacer()
            MetricTile(
                title: "CPU功率",
                value: CPUPower.toString(),
                color: .white
            )
            MetricTile(
                title: "GPU功率",
                value: GPUPower.toString(),
                color: .white
            )
            MetricTile(
                title: "RAM功率",
                value: RAMPower.toString(),
                color: .white
            )
            MetricTile(
                title: "NPU功率",
                value: NPUPower.toString(),
                color: .white
            )
            MetricTile(
                title: "PCI功率",
                value: PCIPower.toString(),
                color: .white
            )
            MetricTile(
                title: "系統瞬時功率",
                value: MmtSysPower.toString(),
                color: .white
            )
            MetricTile(
                title: "系統平均功率",
                value: AvgSysPower.toString(),
                color: .white
            )
        }
    }
    
    private var battery: some View{
        VStack(spacing:0){
            Text("電池相關")
                .foregroundStyle(.white.opacity(0.9))
            Spacer()
            ForEach(BatteryTemp.indices,id:\.self){ i in
                let temp:TextFormat = TextFormat(BatteryTemp[i],Unit: .Celsius)
                MetricTile(
                    title: "電池 \(i+1)",
                    value: temp.toString(),
                    color: .white
                ) 
            }
            MetricTile(
                title: "電池功率",
                value: BatteryPower.toString(),
                color: .white
            ) 
            MetricTile(
                title: "12V rail",
                value: _12Vrail.toString(),
                color: .white
            ) 
            MetricTile(
                title: "DC In 電壓",
                value: DCInVolt.toString(),
                color: .white
            ) 
            MetricTile(
                title: "DC In 電流",
                value: DCInAmpere.toString(),
                color: .white
            ) 
            MetricTile(
                title: "DC In 功率",
                value: DCInPower.toString(),
                color: .white
            ) 
            MetricTile(
                title: "系統總耗能",
                value: TtlSysCspt.toString(),
                color: .white
            ) 
        }
        .padding(.horizontal,5)
        .background(
            Color.gray.opacity(0.2)
            .clipShape(RoundedRectangle(cornerRadius: 10,style: .continuous))
        )
        .hoverPressEffect(HBG: 0, PBG: 0,HS: 1.025, CR: 0) {
            StatusModel.shared.setNowType(.bettery)
        }
    }
    
    func startMonitoring() {
        stopMonitoring()
        self.RefreshSensor()
        let t = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            self.RefreshSensor()
        }
        t.tolerance = 0.1
        timer = t
    }
    
    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }
    
    private struct SensorSnapshot {
        var airportTemp: Double = 0
        var nandTemp: Double = 0
        var hottestCPUTemp: Double = 0
        var avgCPUTemp: Double = 0
        var batteryTemps: [Double] = []
        var cpuECoreTemps: [Double] = []
        
        var cpuPower: Double = 0
        var gpuPower: Double = 0
        var ramPower: Double = 0
        var npuPower: Double = 0
        var pciPower: Double = 0
        var avgSysPower: Double = 0
        var mmtSysPower: Double = 0
        
        var rail12V: Double = 0
        var dcInVolt: Double = 0
        var dcInAmpere: Double = 0
        var dcInPower: Double = 0
        var ttlSysCspt: Double = 0
        var batteryPower: Double = 0
    }
    
    private func RefreshSensor() {
        if !IslandTypeManager.shared.checkNowIslandTypeIs(.Hardware) || StatusModel.shared.nowType != .sensor {
            stopMonitoring()
            return
        }
        guard !isUpdating else { return }
        isUpdating = true
        
        Self.sensorQueue.async {
            let sensors = SensorsReader.shared.read()
            var snap = SensorSnapshot()
            
            for s in sensors {
                let name = s.name
                let key = s.key
                let v = s.value
                
                if name.contains("Airport") { snap.airportTemp = v }
                if name.contains("NAND") { snap.nandTemp = v }
                if name.contains("Hottest CPU") { snap.hottestCPUTemp = v }
                if name.contains("Average CPU") { snap.avgCPUTemp = v }
                if name.contains("Battery ") { snap.batteryTemps.append(v) }
                if name.contains("CPU efficiency core ") { snap.cpuECoreTemps.append(v) }
                
                if name.contains("CPU Power") { snap.cpuPower = v }
                if name.contains("GPU Power") { snap.gpuPower = v }
                if name.contains("RAM Power") { snap.ramPower = v }
                if name.contains("ANE Power") { snap.npuPower = v }
                if name.contains("PCI Power") { snap.pciPower = v }
                if name.contains("Average System Total") { snap.avgSysPower = v }
                if key.contains("PSTR") { snap.mmtSysPower = v }
                
                if name.contains("12V rail") { snap.rail12V = v }
                if key.contains("VD0R") { snap.dcInVolt = v }
                if key.contains("ID0R") { snap.dcInAmpere = v }
                if key.contains("PDTR") { snap.dcInPower = v }
                if name.contains("Total System Consumption") { snap.ttlSysCspt = v }
                if key.contains("PPBR") { snap.batteryPower = v }
            }
            
            DispatchQueue.main.async {
                self.isUpdating = false
                self.AirportTemp.Value = snap.airportTemp
                self.NandTemp.Value = snap.nandTemp
                self.HottestCPUTemp.Value = snap.hottestCPUTemp
                self.AvgCPUTemp.Value = snap.avgCPUTemp
                self.BatteryTemp = snap.batteryTemps
                self.CPUeCoreTemp = snap.cpuECoreTemps
                
                self.CPUPower.Value = snap.cpuPower
                self.GPUPower.Value = snap.gpuPower
                self.RAMPower.Value = snap.ramPower
                self.NPUPower.Value = snap.npuPower
                self.PCIPower.Value = snap.pciPower
                self.AvgSysPower.Value = snap.avgSysPower
                self.MmtSysPower.Value = snap.mmtSysPower
                
                self._12Vrail.Value = snap.rail12V
                self.DCInVolt.Value = snap.dcInVolt
                self.DCInAmpere.Value = snap.dcInAmpere
                self.DCInPower.Value = snap.dcInPower
                self.TtlSysCspt.Value = snap.ttlSysCspt
                self.BatteryPower.Value = snap.batteryPower
            }
        }
    }
}
