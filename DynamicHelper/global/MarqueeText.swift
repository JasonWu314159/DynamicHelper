//
//  MarqueeText.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 4/22/25.
//

import SwiftUI
import AppKit

struct MarqueeText: View {
    var text: String
    let speed: Double // 每秒像素速度
    var delay: Double = 1.0 // 開始前延遲
    var TextColor: Color = .white
    var Space: CGFloat = 15
    var font: Font = .system(size: 10)
    var fontWeight: Font.Weight = .regular
    var shouldMask: Bool = false
    var MaskColor: Color = .black
    
    @State private var isMarquee: Bool = false
    @State private var realTextWidth: CGFloat = 0
    @State private var textHeight: CGFloat = 0
    @State private var startTime: Date?
    @State private var isScreenAsleep: Bool = false
    
    var body: some View {
        GeometryReader { geometry in
            let containerW = geometry.size.width
            let shouldScroll = !isScreenAsleep && realTextWidth > containerW && realTextWidth > 0 && containerW > 0
            let strideWidth = realTextWidth + Space
            
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !shouldScroll)) { timeline in
                let now = timeline.date
                let start = startTime ?? now
                let elapsed = max(0, now.timeIntervalSince(start) - delay)
                let dx = -CGFloat(elapsed) * speed
                
                HStack(spacing: Space) {
                    Text(text)
                        .font(font)
                        .fontWeight(fontWeight)
                        .lineLimit(1)
                        .fixedSize()
                        .background(WidthReader(width: $realTextWidth, height: $textHeight, text: text))
                        .foregroundColor(TextColor)
                    if shouldScroll {
                        Text(text)
                            .font(font)
                            .fontWeight(fontWeight)
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundColor(TextColor)
                        Text(text)
                            .font(font)
                            .fontWeight(fontWeight)
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundColor(TextColor)
                    }
                }
                .frame(width: containerW, height: geometry.size.height)
                .offset(x: shouldScroll && strideWidth > 0 ? dx.truncatingRemainder(dividingBy: strideWidth) : 0)
                .onAppear {
                    startTime = Date()
                    isMarquee = (realTextWidth > containerW)
                }
                .onChange(of: realTextWidth) { _, newWidth in
                    let scrolling = newWidth > containerW
                    if isMarquee != scrolling {
                        isMarquee = scrolling
                        if scrolling { startTime = Date() }
                    }
                }
                .onChange(of: text) { _, _ in
                    startTime = Date()
                }
                .overlay {
                    if isMarquee && shouldMask {
                        Rectangle()
                            .fill(
                                LinearGradient(
                                    gradient: Gradient(stops: [
                                        .init(color: MaskColor, location: 0.0),
                                        .init(color: .clear, location: 0.15),
                                        .init(color: .clear, location: 0.85),
                                        .init(color: MaskColor, location: 1.0)
                                    ]),
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                    }
                }
            }
        }
        .clipped()
        .frame(height: textHeight)
        .allowsHitTesting(false)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in
            isScreenAsleep = true
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidWakeNotification)) { _ in
            isScreenAsleep = false
            startTime = Date()
        }
    }
}

// 幫忙讀取 Text 實際寬度（不含間距，避免短文字誤觸無限動畫）
struct WidthReader: View {
    @Binding var width: CGFloat
    @Binding var height: CGFloat
    var text: String

    var body: some View {
        GeometryReader { geometry in
            Color.clear
                .onAppear {
                    updateMetrics(geometry.size)
                }
                .onChange(of: text) { _, _ in
                    updateMetrics(geometry.size)
                }
                .onChange(of: geometry.size) { _, newSize in
                    updateMetrics(newSize)
                }
        }
    }
    
    private func updateMetrics(_ size: CGSize) {
        let newW = size.width
        let newH = size.height + 1
        if abs(width - newW) > 0.5 { width = newW }
        if abs(height - newH) > 0.5 { height = newH }
    }
}
