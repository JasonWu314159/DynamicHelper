// Three scroll wheels select the countdown duration, with a shared model for
// pause, resume and reset. Only the visible readout updates each second.
import SwiftUI
import AppKit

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
                .disabled(countdown.canEditDuration && countdown.durationSeconds == 0)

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

// Right column: duration wheels; editable whenever no timer is running or paused.
struct ClockCountdownView: View {
    @ObservedObject private var countdown = ClockCountdownStore.shared

    var body: some View {
        HStack(spacing: 8) {
            ClockTimeWheel(label: "時", range: 0...23, selection: componentBinding(unit: 3600, modulus: 24))
            ClockTimeWheel(label: "分", range: 0...59, selection: componentBinding(unit: 60, modulus: 60))
            ClockTimeWheel(label: "秒", range: 0...59, selection: componentBinding(unit: 1, modulus: 60))
        }
        .frame(maxWidth: 220)
        .disabled(!countdown.canEditDuration)
        .opacity(countdown.canEditDuration ? 1 : 0.45)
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

// The selected value is the sole source of truth. AppKit delivers wheel
// deltas directly, avoiding ScrollView's model/scroll-position feedback loop.
private struct ClockTimeWheel: View {
    let label: String
    let range: ClosedRange<Int>
    @Binding var selection: Int
    @Environment(\.isEnabled) private var isEnabled
    private let rowHeight: CGFloat = 23

    var body: some View {
        VStack(spacing: 1) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.65))
            VStack(spacing: 0) {
                ForEach(-1...1, id: \.self) { offset in
                    let value = selection + offset
                    Text(range.contains(value) ? String(format: "%02d", value) : " ")
                        .font(.system(size: 17, weight: offset == 0 ? .semibold : .regular, design: .monospaced))
                        .foregroundStyle(.white.opacity(offset == 0 ? 1 : 0.35))
                        .frame(maxWidth: .infinity)
                        .frame(height: rowHeight)
                }
            }
            .background {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.white.opacity(0.10))
                    .frame(height: rowHeight)
            }
            .overlay {
                ClockWheelInput(rowHeight: rowHeight, isEnabled: isEnabled, onStep: adjust)
            }
            .clipped()
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(selection)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjust(1)
            case .decrement: adjust(-1)
            @unknown default: break
            }
        }
    }

    private func adjust(_ steps: Int) {
        guard isEnabled else { return }
        let value = min(range.upperBound, max(range.lowerBound, selection + steps))
        if selection != value { selection = value }
    }
}

// A local input view (not a global event monitor). Precise trackpad deltas
// accumulate by row height; a conventional mouse wheel advances per notch.
private struct ClockWheelInput: NSViewRepresentable {
    let rowHeight: CGFloat
    let isEnabled: Bool
    let onStep: (Int) -> Void

    func makeNSView(context: Context) -> InputView {
        let view = InputView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: InputView, context: Context) {
        view.rowHeight = rowHeight
        view.isEnabled = isEnabled
        view.onStep = onStep
        if !isEnabled { view.remainder = 0 }
    }

    final class InputView: NSView {
        var rowHeight: CGFloat = 23
        var isEnabled = true
        var onStep: (Int) -> Void = { _ in }
        var remainder: CGFloat = 0

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func scrollWheel(with event: NSEvent) {
            guard isEnabled else { return }
            let dy = event.scrollingDeltaY
            guard abs(dy) >= abs(event.scrollingDeltaX) else { return }
            if event.phase == .began { remainder = 0 }
            guard dy != 0, dy.isFinite else { return }
            if event.hasPreciseScrollingDeltas {
                // Don't carry unused movement across opposite-direction swipes.
                if remainder * dy > 0 { remainder = 0 }
                remainder -= dy
                let steps = Int(remainder / rowHeight)
                if steps != 0 {
                    remainder -= CGFloat(steps) * rowHeight
                    onStep(steps)
                }
            } else {
                remainder = 0
                onStep(dy < 0 ? 1 : -1)
            }
        }

        override func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            let y = convert(event.locationInWindow, from: nil).y
            let row = Int(y / rowHeight)
            if row == 0 { onStep(-1) }
            else if row == 2 { onStep(1) }
        }
    }
}
