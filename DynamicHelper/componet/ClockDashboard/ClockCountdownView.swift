// Three scroll wheels select the countdown duration, with a shared model for
// pause, resume and reset. Only the visible readout updates each second.
import SwiftUI

// Left column: keep the current time and controls visible in every phase.
struct ClockCountdownReadout: View {
    @ObservedObject private var countdown = ClockCountdownStore.shared
    private let accent = Color(red: 0.72, green: 0.62, blue: 1.0)

    var body: some View {
        VStack(spacing: 8) {
            Label(countdown.phase == .finished ? "計時完成" : "倒數計時", systemImage: "timer")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(accent)

            if countdown.phase == .running {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    timeText(countdown.remainingSeconds(at: context.date))
                }
            } else {
                timeText(countdown.remainingSeconds())
            }

            HStack(spacing: 10) {
                Button {
                    if countdown.phase == .running { countdown.pause() }
                    else { countdown.startOrResume() }
                } label: {
                    Label(countdown.phase == .running ? "暫停" : countdown.phase == .paused ? "繼續" : "開始",
                          systemImage: countdown.phase == .running ? "pause.fill" : "play.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .disabled(countdown.phase == .ready && countdown.durationSeconds == 0)

                MenuItemButton(systemName: "arrow.counterclockwise", onTap: { countdown.reset() }, size: 24)
                    .help("重設")
                    .accessibilityLabel("重設計時器")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func timeText(_ seconds: Int) -> some View {
        Text(ClockCountdownStore.formatted(seconds, alwaysShowHours: true))
            .font(.system(size: 32, weight: .medium, design: .monospaced))
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.55)
            .frame(maxWidth: .infinity)
            .accessibilityLabel("剩餘 \(seconds / 3600) 時 \((seconds / 60) % 60) 分 \(seconds % 60) 秒")
    }
}

// Right column: persistent duration wheels; only editable before starting.
struct ClockCountdownView: View {
    @ObservedObject private var countdown = ClockCountdownStore.shared

    var body: some View {
        HStack(spacing: 8) {
            ClockTimeWheel(label: "時", range: 0...23, selection: componentBinding(unit: 3600, modulus: 24))
            ClockTimeWheel(label: "分", range: 0...59, selection: componentBinding(unit: 60, modulus: 60))
            ClockTimeWheel(label: "秒", range: 0...59, selection: componentBinding(unit: 1, modulus: 60))
        }
        .frame(maxWidth: 220)
        .scrollDisabled(countdown.phase != .ready)
        .allowsHitTesting(countdown.phase == .ready)
        .disabled(countdown.phase != .ready)
        .opacity(countdown.phase == .ready ? 1 : 0.45)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func componentBinding(unit: Int, modulus: Int) -> Binding<Int> {
        Binding(
            get: { (countdown.durationSeconds / unit) % modulus },
            set: { value in
                let previous = (countdown.durationSeconds / unit) % modulus
                let duration = countdown.durationSeconds + (value - previous) * unit
                countdown.setDuration(hours: duration / 3600, minutes: (duration / 60) % 60, seconds: duration % 60)
            }
        )
    }
}

private struct ClockTimeWheel: View {
    let label: String
    let range: ClosedRange<Int>
    @Binding var selection: Int
    @State private var centeredID: Int?
    private let rowHeight: CGFloat = 23

    init(label: String, range: ClosedRange<Int>, selection: Binding<Int>) {
        self.label = label
        self.range = range
        self._selection = selection
        self._centeredID = State(initialValue: selection.wrappedValue)
    }

    var body: some View {
        VStack(spacing: 1) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.65))
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(range, id: \.self) { value in
                        Text(String(format: "%02d", value))
                            .font(.system(size: 17, weight: value == selection ? .semibold : .regular, design: .monospaced))
                            .foregroundStyle(.white.opacity(value == selection ? 1 : 0.35))
                            .frame(maxWidth: .infinity)
                            .frame(height: rowHeight)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(.easeOut(duration: 0.15)) { centeredID = value }
                                selection = value
                            }
                            .id(value)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.vertical, rowHeight, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $centeredID, anchor: .center)
            .scrollIndicators(.hidden)
            .frame(height: rowHeight * 3)
            .background {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.white.opacity(0.10))
                    .frame(height: rowHeight)
            }
            .clipped()
            .onChange(of: centeredID) { _, value in
                if let value, selection != value { selection = value }
            }
            .onChange(of: selection) { _, value in
                if centeredID != value { centeredID = value }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(selection)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: selection = min(range.upperBound, selection + 1)
            case .decrement: selection = max(range.lowerBound, selection - 1)
            @unknown default: break
            }
        }
    }
}
