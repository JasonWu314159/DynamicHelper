//
//  MarqueeText.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 4/22/25.
//

import SwiftUI


struct MarqueeText: View {
    var text: String
    let speed: Double // 秒數越大越快
    var delay: Double = 1.0 // 開始前延遲
    var TextColor: Color = .white
    var Space: CGFloat = 15
    var font: Font = .system(size: 10)
    var fontWeight: Font.Weight = .regular
    var shouldMask: Bool = false
    var MaskColor: Color = .black
    
    @State private var isMarquee: Bool = false
    @State private var textWidth: CGFloat = 0
    @State private var textHeight: CGFloat = 0
    
    @State private var startTime: Date?
    
    var body: some View {
        GeometryReader { geometry in
            let containerW = geometry.size.width
            let shouldScroll = textWidth > containerW && textWidth > 0
            
            TimelineView(.animation(paused: !shouldScroll)) { timeline in
                let now = timeline.date
                let start = startTime ?? now
                let elapsed = now.timeIntervalSince(start)
                let dx = -CGFloat(elapsed) * speed
                
                HStack(spacing: Space) {
                    Text(text)
                        .font(font)
                        .fontWeight(fontWeight)
                        .lineLimit(1)
                        .fixedSize()
                        .background(WidthReader(width: $textWidth, height: $textHeight, text: text, Space: Space))
                        .foregroundColor(TextColor)
                    if shouldScroll {
                        Text(text)
                            .font(font).lineLimit(1).fixedSize().foregroundColor(TextColor)
                        Text(text)
                            .font(font).lineLimit(1).fixedSize().foregroundColor(TextColor)
                    }
                }
                .frame(width: containerW, height: geometry.size.height)
                .offset(x: shouldScroll ? dx.truncatingRemainder(dividingBy: textWidth) : 0)
                .onAppear {
                    startTime = Date()
                    isMarquee = (textWidth > containerW)
                }
                .onChange(of: textWidth) { _, newWidth in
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
                                        .init(color: MaskColor, location: 0.0),   // 左側黑
                                        .init(color: .clear, location: 0.15),  // 漸淡開始
                                        .init(color: .clear, location: 0.85),  // 漸淡結束
                                        .init(color: MaskColor, location: 1.0)    // 右側黑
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
    }
    
}

// 幫忙讀取 Text 寬度
struct WidthReader: View {
    @Binding var width: CGFloat
    @Binding var height: CGFloat
    var text: String
    let Space: CGFloat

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
        let newW = size.width + Space
        let newH = size.height + 1
        if width != newW { width = newW }
        if height != newH { height = newH }
    }
}
