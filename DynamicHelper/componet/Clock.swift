//
//  Clock.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 4/26/25.
//

import SwiftUI
import Combine


struct ClockView: View {
    private static let weekdays = ["日", "一", "二", "三", "四", "五", "六"]
    private static let shichen = ["子", "丑", "寅", "卯", "辰", "巳", "午", "未", "申", "酉", "戌", "亥"]
    
    @AppStorage(InteractionPreferences.clockSeconds) private var showSeconds = true
    @AppStorage(InteractionPreferences.clockSmooth) private var smoothSeconds = true
    @AppStorage(InteractionPreferences.clockShichen) private var showShichen = true
    @AppStorage(InteractionPreferences.clockDate) private var showDate = true
    @State private var date = Date()
    @State private var timerCancellable: Cancellable? = nil
    @State private var size: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let h_size = size / 2
            let radius = h_size * 0.7
            let comps = Calendar.current.dateComponents([.year, .month, .day, .weekday, .hour, .minute, .second], from: date)
            let hour = comps.hour ?? 0
            let minute = comps.minute ?? 0
            let second = comps.second ?? 0
            let milliseconds = Int((date.timeIntervalSince1970 * 1000).truncatingRemainder(dividingBy: 1000))
            let weekdayIdx = max(0, min(6, (comps.weekday ?? 1) - 1))
            let dateString = "\(comps.year ?? 0)/\(comps.month ?? 0)/\(comps.day ?? 0)\n(\(Self.weekdays[weekdayIdx]))"
            let timeString = "\(Self.shichen[((hour + 1) >> 1) % 12])時"
            
            let hourAngle = Angle.degrees(Double(hour % 12) / 12.0 * 360.0 + Double(minute) / 60.0 * 30.0)
            let minuteAngle = Angle.degrees(Double(minute) / 60.0 * 360.0 + Double(second) / 60.0 * 6.0)
            let secondAngle = Angle.degrees((Double(second) + (smoothSeconds ? Double(milliseconds) / 1000.0 : 0)) / 60.0 * 360.0)
            
            ZStack {
                ClockDialFace(size: size, hSize: h_size, radius: radius).equatable()
                
                if showShichen {
                    Text(timeString)
                        .foregroundStyle(.white)
                        .position(x: h_size, y: h_size + radius * 0.3)
                }
                
                if showDate {
                    Text(dateString)
                        .foregroundStyle(.white)
                        .position(x: h_size, y: h_size + radius * 0.65)
                        .font(.system(size: 7))
                        .multilineTextAlignment(.center)
                }
                
                // 畫時針、分針、秒針
                ClockHand(length: (radius - 8) * 0.5, width: 6, color: .white, rotation: hourAngle)
                ClockHand(length: (radius - 8), width: 4, color: .white, rotation: minuteAngle)
                if showSeconds { ClockHand(length: (radius - 8), width: 2, color: .red, rotation: secondAngle) }
                Circle()
                    .fill(Color.gray)
                    .frame(width: 8, height: 8)
            }
            .frame(width: size, height: size)
           .onAppear {
                size = min(geometry.size.width, geometry.size.height)
            }
            .hoverPressEffect(HBG: 0.2, PBG: 0.1, HS: 1, CR: size * 0.2) {
                if NSEvent.modifierFlags.contains(.command) {
                    openClockApp()
                    return
                }
                if IslandTypeManager.shared.checkNowIslandTypeIs(.exten) {
                    IslandTypeManager.shared.OutsideChangeIslandType(to: .Clock, Animate: true)
                }
            }
            
        }
        .padding(.trailing, 10)
        .aspectRatio(1, contentMode: .fit)
        .onAppear { initTimer() }
        .onChange(of: smoothSeconds) { _, _ in if timerCancellable != nil { initTimer() } }
        .onChange(of: showSeconds) { _, _ in if timerCancellable != nil { initTimer() } }
        .onDisappear {
            stopTimer()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in
            stopTimer()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidWakeNotification)) { _ in
            initTimer()
        }
    }
    
    func initTimer() {
        timerCancellable?.cancel()
        date = Date()
        let interval = showSeconds && smoothSeconds ? 0.05 : 1.0
        timerCancellable = Timer.publish(every: interval, tolerance: interval * 0.2, on: .main, in: .common)
            .autoconnect()
            .sink { input in
                self.date = input
            }
    }
    
    private func stopTimer() {
        timerCancellable?.cancel()
        timerCancellable = nil
    }
}

private struct ClockDialFace: View, Equatable {
    let size: CGFloat
    let hSize: CGFloat
    let radius: CGFloat
    
    private static let dialUnitVectors: [(num: Int, cos: CGFloat, sin: CGFloat)] = (1...12).map { i in
        let angle = CGFloat(i) * (2.0 * .pi) / 12.0 - .pi / 2.0
        return (i, cos(angle), sin(angle))
    }
    
    var body: some View {
        ZStack {
            ForEach(Self.dialUnitVectors, id: \.num) { item in
                Text("\(item.num)")
                    .foregroundStyle(.white)
                    .position(x: hSize + item.cos * radius, y: hSize + item.sin * radius)
            }
        }
        .frame(width: size, height: size)
    }
}

struct ClockHand: View {
    let length: CGFloat
    let width: CGFloat
    let color: Color
    let rotation: Angle

    var body: some View {
        RoundedRectangle(cornerRadius: width/2)
            .fill(color)
            .frame(width: width > 0 ? width : 10, height: length > 0 ? length : 10)
            .offset(y: -length/2)
            .rotationEffect(rotation)
    }
}

func openClockApp() {
    let clockURL = URL(fileURLWithPath: "/System/Applications/Clock.app")
    let config = NSWorkspace.OpenConfiguration()
    config.activates = true
    NSWorkspace.shared.openApplication(at: clockURL, configuration: config, completionHandler: nil)
}
