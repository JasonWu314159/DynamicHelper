import SwiftUI

private struct RunningSpecularRing: View {
    let lineWidth: CGFloat
    @State private var spinning = false

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(Color(red: 0.20, green: 0.56, blue: 1.0).opacity(0.32), lineWidth: lineWidth)

            ZStack {
                Circle()
                    .strokeBorder(
                        AngularGradient(
                            gradient: Gradient(stops: [
                                .init(color: Color(red: 0.16, green: 0.48, blue: 1.0).opacity(0.16), location: 0.00),
                                .init(color: Color(red: 0.22, green: 0.60, blue: 1.0).opacity(0.75), location: 0.48),
                                .init(color: Color(red: 0.50, green: 0.84, blue: 1.0), location: 0.78),
                                .init(color: .white, location: 0.92),
                                .init(color: Color(red: 0.65, green: 0.90, blue: 1.0).opacity(0.85), location: 0.97),
                                .init(color: Color(red: 0.16, green: 0.48, blue: 1.0).opacity(0.16), location: 1.00),
                            ]),
                            center: .center
                        ),
                        lineWidth: lineWidth
                    )
                // Crisp white specular highlight gliding along the leading edge of the blue ring
                Circle()
                    .inset(by: lineWidth / 2)
                    .trim(from: 0.85, to: 0.96)
                    .stroke(
                        Color.white.opacity(0.95),
                        style: StrokeStyle(lineWidth: lineWidth * 0.95, lineCap: .round)
                    )
                    .shadow(color: Color(red: 0.60, green: 0.88, blue: 1.0).opacity(0.9), radius: 1.8)
            }
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .animation(.linear(duration: 1.25).repeatForever(autoreverses: false), value: spinning)
        }
        .onAppear { spinning = true }
    }
}

private struct WaitingPulseRing: View {
    let lineWidth: CGFloat
    @State private var pulsing = false

    private static let amber = Color(red: 1.0, green: 0.82, blue: 0.16)

    var body: some View {
        Circle()
            .strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.95), Self.amber, Color.orange.opacity(0.9)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: lineWidth
            )
            .opacity(pulsing ? 1.0 : 0.58)
            .shadow(color: Self.amber.opacity(pulsing ? 0.65 : 0.15), radius: 2)
            .animation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true), value: pulsing)
            .onAppear { pulsing = true }
    }
}

private struct EndedCompletionBadge: View {
    let icon: NSImage?
    let innerSize: CGFloat
    let ringWidth: CGFloat
    let completionKey: String

    @State private var ringProgress: CGFloat = 0
    @State private var showCheckmark = false

    var body: some View {
        ZStack {
            // Original Agent icon (morphs out to checkmark, then morphs back before retraction)
            Group {
                if let icon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: innerSize, height: innerSize)
                        .clipShape(Circle())
                } else {
                    Image(systemName: AgentActivityBadge.symbol(for: .ended))
                        .font(.system(size: innerSize * 0.72, weight: .semibold))
                        .foregroundStyle(.green)
                }
            }
            .opacity(showCheckmark ? 0 : 1)
            .scaleEffect(showCheckmark ? 0.55 : 1.0)

            // Green checkmark badge
            ZStack {
                Circle()
                    .fill(Color.green.opacity(0.22))
                Image(systemName: "checkmark")
                    .font(.system(size: innerSize * 0.58, weight: .bold))
                    .foregroundStyle(.green)
            }
            .frame(width: innerSize, height: innerSize)
            .opacity(showCheckmark ? 1 : 0)
            .scaleEffect(showCheckmark ? 1.0 : 0.45)

            // Faint green track + clockwise sweeping green ring starting at 12 o'clock
            Circle()
                .strokeBorder(Color.green.opacity(0.22), lineWidth: ringWidth)
            Circle()
                .inset(by: ringWidth / 2)
                .trim(from: 0, to: ringProgress)
                .stroke(
                    Color.green,
                    style: StrokeStyle(lineWidth: ringWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .shadow(color: Color.green.opacity(0.55), radius: 1.5)
        }
        .task(id: completionKey) {
            ringProgress = 0
            showCheckmark = false
            withAnimation(.easeInOut(duration: 0.55)) {
                ringProgress = 1
            }
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.30, dampingFraction: 0.72)) {
                showCheckmark = true
            }
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.32, dampingFraction: 0.80)) {
                showCheckmark = false
            }
        }
    }
}

struct AgentActivityBadge: View {
    let source: String
    let explicitIcon: String?
    let state: AgentActivityState
    let size: CGFloat
    let ringWidth: CGFloat
    var completionKey: String = ""

    private var ringColor: Color { Self.statusColor(for: state) }

    var body: some View {
        let icon = AgentActivityIconResolver.icon(for: source, explicitIcon: explicitIcon)
        let innerSize = max(8, size - ringWidth * 2 - 2)
        ZStack {
            Circle()
                .fill(Color.white.opacity(0.08))
            if state == .ended {
                EndedCompletionBadge(icon: icon, innerSize: innerSize,
                                     ringWidth: ringWidth, completionKey: completionKey)
            } else {
                if let icon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: innerSize, height: innerSize)
                        .clipShape(Circle())
                } else {
                    Image(systemName: Self.symbol(for: state))
                        .font(.system(size: innerSize * 0.72, weight: .semibold))
                        .foregroundStyle(ringColor)
                }
                ringOverlay
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var ringOverlay: some View {
        switch state {
        case .running:
            RunningSpecularRing(lineWidth: ringWidth)
        case .waiting:
            WaitingPulseRing(lineWidth: ringWidth)
        case .ended, .interrupted:
            Circle()
                .strokeBorder(ringColor, lineWidth: ringWidth)
        }
    }

    static func statusColor(for state: AgentActivityState) -> Color {
        switch state {
        case .running: return Color(red: 0.24, green: 0.62, blue: 1.0)
        case .waiting: return Color(red: 1.0, green: 0.82, blue: 0.16)
        case .ended: return .green
        case .interrupted: return Color(red: 1.0, green: 0.45, blue: 0.22)
        }
    }

    static func symbol(for state: AgentActivityState) -> String {
        switch state {
        case .running: return "bolt.horizontal.circle.fill"
        case .waiting: return "exclamationmark.circle.fill"
        case .ended: return "checkmark.circle"
        case .interrupted: return "pause.circle"
        }
    }
}

struct AgentActivityView: View {
    @ObservedObject private var monitor = AgentActivityMonitor.shared
    let detail: CompactActivityDetail
    var standaloneGeometry: AgentActivityGeometry?
    var badgeSize: CGFloat = 24

    var body: some View {
        if let presentation = AgentActivityPresentation(events: monitor.events) {
            let event = presentation.event
            let status = presentation.status
            let summary = presentation.summary
            let accent = AgentActivityBadge.statusColor(for: event.state)
            let completionKey = "\(event.task.source)|\(event.task.session)|\(event.task.turn)|\(event.recordedAt.timeIntervalSinceReferenceDate)"
            Group {
                if let standaloneGeometry, IslandTypeManager.hasObstructedCenter {
                    HStack(spacing: 0) {
                        HStack(spacing: AgentActivityGeometry.iconSpacing) {
                            AgentActivityBadge(source: event.task.source, explicitIcon: event.icon,
                                               state: event.state, size: AgentActivityGeometry.sourceIconWidth,
                                               ringWidth: 1.75, completionKey: completionKey)
                            MarqueeText(text: event.task.source, speed: 28, delay: 1.2,
                                        font: .system(size: AgentActivityGeometry.sourceFontSize),
                                        fontWeight: .semibold, alignment: .leading)
                        }
                        .font(.system(size: AgentActivityGeometry.sourceFontSize, weight: .semibold))
                        .frame(width: standaloneGeometry.leading, alignment: .trailing)
                        PhysicalNotchSpacer(width: PhysicalNotchSpacer.reservedWidth(on: ScreenMonitor.getNowScreen()))
                        statusLines(status, summary: summary, color: accent)
                            .frame(width: standaloneGeometry.trailing, alignment: .leading)
                    }
                } else if detail == .iconOnly {
                    AgentActivityBadge(source: event.task.source, explicitIcon: event.icon,
                                       state: event.state, size: badgeSize, ringWidth: 2,
                                       completionKey: completionKey)
                } else {
                    HStack(spacing: AgentActivityGeometry.iconSpacing) {
                        AgentActivityBadge(source: event.task.source, explicitIcon: event.icon,
                                           state: event.state, size: AgentActivityGeometry.inlineIconWidth,
                                           ringWidth: 1.5, completionKey: completionKey)
                        let title = detail == .full || detail == .balanced
                            ? presentation.inlineTitle : status
                        statusLines(title, summary: summary, color: accent)
                    }
                }
            }
            .font(.system(size: AgentActivityGeometry.statusFontSize, weight: .medium))
            .help(summary.isEmpty ? "\(event.task.source) · \(status)" : summary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(event.task.source) · \(status)")
            .accessibilityValue(summary)
        }
    }

    private func statusLines(_ title: String, summary: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            MarqueeText(text: title, speed: 32, delay: 1.2, TextColor: color,
                        font: .system(size: AgentActivityGeometry.statusFontSize),
                        fontWeight: .medium, alignment: .leading)
            if !summary.isEmpty {
                MarqueeText(text: summary, speed: 35, delay: 1.2, TextColor: .white.opacity(0.85),
                            font: .system(size: AgentActivityGeometry.summaryFontSize), alignment: .leading)
            }
        }
    }
}
