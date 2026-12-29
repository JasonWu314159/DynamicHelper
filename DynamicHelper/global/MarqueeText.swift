//
//  MarqueeText.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 4/22/25.
//

import SwiftUI
import AppKit

struct MarqueeText: View {
    enum Mode {
        case continuous
        case once
    }

    var text: String
    let speed: Double // Points per second.
    var delay: Double = 1
    var TextColor: Color = .white
    var Space: CGFloat = 15
    var font: Font = .system(size: 10)
    var fontWeight: Font.Weight = .regular
    var shouldMask: Bool = false
    var MaskColor: Color = .black
    var alignment: Alignment = .center
    var isScrollEnabled = true
    var mode: Mode = .continuous

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textSize: CGSize = .zero
    @State private var playback: (request: PlaybackRequest, phase: PlaybackPhase)?
    @State private var isScreenAsleep = false

    private struct PlaybackRequest: Equatable {
        let text: String
        let delay: Double
        let speed: Double
        let endDistance: CGFloat?
    }

    private enum PlaybackPhase {
        case scrolling(Date)
        case finished(CGFloat)
    }

    var body: some View {
        let content = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        let line = Text(content)
            .font(font)
            .fontWeight(fontWeight)
            .foregroundStyle(TextColor)
            .lineLimit(1)

        GeometryReader { geometry in
            let width = geometry.size.width
            let overflows = width > 0 && textSize.width > width + 0.5
            let request = isScrollEnabled && overflows && !reduceMotion && !isScreenAsleep && speed > 0
                ? PlaybackRequest(text: content, delay: delay, speed: speed,
                                  endDistance: mode == .once ? textSize.width - width : nil) : nil

            Group {
                if let playback, playback.request == request {
                    switch playback.phase {
                    case .scrolling(let start):
                        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                            let distance = CGFloat(max(0, timeline.date.timeIntervalSince(start)) * playback.request.speed)
                            if let end = playback.request.endDistance {
                                line.fixedSize()
                                    .offset(x: -min(distance, end))
                                    .frame(width: width, height: geometry.size.height, alignment: .leading)
                            } else {
                                let stride = textSize.width + Space
                                HStack(spacing: Space) {
                                    line
                                    line
                                }
                                .fixedSize(horizontal: true, vertical: true)
                                .offset(x: stride > 0 ? -distance.truncatingRemainder(dividingBy: stride) : 0)
                                .frame(width: width, height: geometry.size.height, alignment: .leading)
                            }
                        }
                        .overlay {
                            if shouldMask { edgeMask }
                        }
                    case .finished(let end):
                        line.fixedSize()
                            .offset(x: -end)
                            .frame(width: width, height: geometry.size.height, alignment: .leading)
                    }
                } else {
                    line
                        .fixedSize(horizontal: !reduceMotion, vertical: true)
                        .frame(width: width, height: geometry.size.height, alignment: overflows ? .leading : alignment)
                }
            }
            .task(id: request) {
                playback = nil
                guard let request else { return }
                do {
                    try await Task.sleep(for: .seconds(max(0, request.delay)))
                    try Task.checkCancellation()
                    playback = (request, .scrolling(Date()))
                    if let end = request.endDistance {
                        try await Task.sleep(for: .seconds(Double(end) / request.speed))
                        try Task.checkCancellation()
                        playback = (request, .finished(end))
                    }
                } catch {
                    return
                }
            }
        }
        .frame(height: textSize.height + 1)
        .background(alignment: .topLeading) {
            line.fixedSize().hidden()
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
                    textSize = size
                }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(content)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in
            isScreenAsleep = true
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidWakeNotification)) { _ in
            isScreenAsleep = false
        }
    }

    private var edgeMask: some View {
        LinearGradient(stops: [
            .init(color: MaskColor, location: 0),
            .init(color: .clear, location: 0.15),
            .init(color: .clear, location: 0.85),
            .init(color: MaskColor, location: 1)
        ], startPoint: .leading, endPoint: .trailing)
    }
}
