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

// Fractional presentation position is independent of the integer duration.
// This avoids the old ScrollView/model feedback loop and lets numbers move
// continuously while the readout follows the nearest centered value.
private struct ClockTimeWheel: View {
    let label: String
    let range: ClosedRange<Int>
    @Binding var selection: Int
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: Double

    init(label: String, range: ClosedRange<Int>, selection: Binding<Int>) {
        self.label = label
        self.range = range
        self._selection = selection
        self._position = State(initialValue: Double(selection.wrappedValue))
    }

    var body: some View {
        VStack(spacing: 1) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.65))
            wheelSurface
                .overlay {
                    ClockWheelInput(range: range, selection: selection, isEnabled: isEnabled,
                                    reduceMotion: reduceMotion, onPosition: updatePosition)
                }
        }
        .frame(maxWidth: .infinity)
        .onChange(of: selection) { _, value in
            // External changes (e.g. quick start) win, but our own nearest-row
            // updates must not reset a partially rotated wheel.
            if ClockWheelMotion.selected(position, within: range) != value {
                position = Double(value)
            }
        }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled { position = Double(selection) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(selection)")
        .accessibilityAdjustableAction { direction in
            guard isEnabled else { return }
            switch direction {
            case .increment: updatePosition(Double(selection + 1))
            case .decrement: updatePosition(Double(selection - 1))
            @unknown default: break
            }
        }
    }

    private var wheelSurface: some View {
        let center = ClockWheelMotion.selected(position, within: range)
        let lower = max(range.lowerBound, center - ClockWheelMotion.visibleRadius)
        let upper = min(range.upperBound, center + ClockWheelMotion.visibleRadius)
        return ZStack {
            // Keep the existing DynamicHelper selection surface and unit labels.
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.white.opacity(0.10))
                .frame(height: ClockWheelMotion.rowSpacing + 3)

            ForEach(lower...upper, id: \.self) { value in
                if let projection = ClockWheelMotion.projection(distance: Double(value) - position) {
                    Text(String(format: "%02d", value))
                        .font(.system(size: 17, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: ClockWheelMotion.rowSpacing)
                        .scaleEffect(x: projection.horizontalScale, y: projection.verticalScale)
                        .opacity(projection.opacity)
                        .offset(y: projection.offset)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: ClockWheelMotion.viewportHeight)
        .clipped()
        .allowsHitTesting(false)
    }

    private func updatePosition(_ next: Double) {
        guard isEnabled else { return }
        position = ClockWheelMotion.clamped(next, within: range)
        let value = ClockWheelMotion.selected(position, within: range)
        if selection != value { selection = value }
    }
}

// Local AppKit input keeps native trackpad momentum events intact. Only mouse
// dragging and discrete wheel ticks need their own short deceleration/snap.
// There is no global event monitor or permanently running animation timer.
private struct ClockWheelInput: NSViewRepresentable {
    let range: ClosedRange<Int>
    let selection: Int
    let isEnabled: Bool
    let reduceMotion: Bool
    let onPosition: (Double) -> Void

    func makeNSView(context: Context) -> InputView {
        let view = InputView()
        view.configure(range: range, selection: selection, enabled: isEnabled,
                       reduceMotion: reduceMotion, onPosition: onPosition)
        return view
    }

    func updateNSView(_ view: InputView, context: Context) {
        view.configure(range: range, selection: selection, enabled: isEnabled,
                       reduceMotion: reduceMotion, onPosition: onPosition)
    }

    static func dismantleNSView(_ view: InputView, coordinator: ()) {
        view.stopMotion()
    }

    final class InputView: NSView {
        private var range = 0...59
        private var position = 0.0
        private var isEnabled = true
        private var reduceMotion = false
        private var onPosition: (Double) -> Void = { _ in }
        private var initialized = false
        private var animationTimer: Timer?
        private var snapTimer: Timer?
        private var animation: Animation?
        private var mouseStart: NSPoint?
        private var lastMousePoint: NSPoint?
        private var lastMouseTime: TimeInterval = 0
        private var mouseVelocity = 0.0
        private var didDrag = false

        private struct Animation {
            let from: Double
            let to: Double
            let start: TimeInterval
            let duration: TimeInterval
        }

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        func configure(range: ClosedRange<Int>, selection: Int, enabled: Bool,
                       reduceMotion: Bool, onPosition: @escaping (Double) -> Void) {
            let externalChange = !initialized || self.range != range ||
                ClockWheelMotion.selected(position, within: self.range) != selection
            self.range = range
            self.isEnabled = enabled
            self.reduceMotion = reduceMotion
            self.onPosition = onPosition
            if externalChange || !enabled {
                stopMotion()
                mouseStart = nil
                lastMousePoint = nil
                position = ClockWheelMotion.clamped(Double(selection), within: range)
            }
            initialized = true
        }

        func stopMotion() {
            animationTimer?.invalidate()
            animationTimer = nil
            snapTimer?.invalidate()
            snapTimer = nil
            animation = nil
        }

        private func publish(_ value: Double) {
            let next = ClockWheelMotion.clamped(value, within: range)
            guard next != position else { return }
            position = next
            onPosition(next)
        }

        override func scrollWheel(with event: NSEvent) {
            guard isEnabled else { return }
            let dy = Double(event.scrollingDeltaY)
            let dx = Double(event.scrollingDeltaX)
            guard dy.isFinite, dx.isFinite else { return }
            let phase = event.phase
            let momentum = event.momentumPhase

            // A discrete mouse wheel moves one row per notch. Successive
            // notches extend the previous target without a visual jump.
            if !event.hasPreciseScrollingDeltas {
                guard abs(dy) >= abs(dx), dy != 0 else { return }
                let base = animation?.to ?? Double(ClockWheelMotion.selected(position, within: range))
                animate(to: base + (dy < 0 ? 1 : -1), duration: 0.18)
                return
            }

            if phase.contains(.cancelled) || momentum.contains(.cancelled) {
                snap()
                return
            }
            if phase.contains(.began) || momentum.contains(.began) {
                stopMotion()
            }
            if dy != 0, abs(dy) >= abs(dx) {
                stopMotion()
                publish(ClockWheelMotion.scrolled(from: position, delta: dy, within: range))
            }

            if momentum.contains(.ended) {
                snap()
            } else if phase.contains(.ended) {
                // Native momentum begins just after finger-up. Give AppKit
                // time to deliver it; its first event cancels this fallback.
                scheduleSnap(after: 0.10)
            } else if phase.isEmpty && momentum.isEmpty && dy != 0 && abs(dy) >= abs(dx) {
                // Some mice and synthetic precise-scroll devices send no phases.
                scheduleSnap(after: 0.13)
            }
        }

        override func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            stopMotion()
            let point = convert(event.locationInWindow, from: nil)
            mouseStart = point
            lastMousePoint = point
            lastMouseTime = event.timestamp
            mouseVelocity = 0
            didDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard isEnabled, let start = mouseStart, let last = lastMousePoint else { return }
            let point = convert(event.locationInWindow, from: nil)
            if !didDrag && abs(point.y - start.y) < 3 { return }
            didDrag = true
            let delta = Double(point.y - last.y)
            let elapsed = event.timestamp - lastMouseTime
            let next = ClockWheelMotion.scrolled(from: position, delta: delta, within: range)
            if elapsed > 0, elapsed < 0.15 {
                let measured = (next - position) / elapsed
                mouseVelocity = mouseVelocity * 0.35 + measured * 0.65
            } else { mouseVelocity = 0 }
            lastMousePoint = point
            lastMouseTime = event.timestamp
            publish(next)
        }

        override func mouseUp(with event: NSEvent) {
            guard isEnabled, mouseStart != nil else { return }
            mouseStart = nil
            lastMousePoint = nil
            if didDrag {
                let velocity = reduceMotion || event.timestamp - lastMouseTime > 0.12 ? 0 : mouseVelocity
                let target = Double(ClockWheelMotion.releaseTarget(position: position, velocity: velocity, within: range))
                let duration = min(0.6, max(0.20, 0.18 + abs(target - position) * 0.045))
                animate(to: target, duration: duration)
            } else {
                let y = convert(event.locationInWindow, from: nil).y
                let target = ClockWheelMotion.tappedRow(at: Double(y - bounds.midY), position: position, within: range)
                animate(to: Double(target), duration: 0.22)
            }
        }

        private func scheduleSnap(after delay: TimeInterval) {
            snapTimer?.invalidate()
            let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.snap() }
            snapTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }

        private func snap() {
            animate(to: Double(ClockWheelMotion.selected(position, within: range)), duration: 0.20)
        }

        private func animate(to target: Double, duration: TimeInterval) {
            let end = ClockWheelMotion.clamped(target, within: range)
            stopMotion()
            guard isEnabled else { return }
            if reduceMotion || abs(end - position) < 0.001 {
                publish(end)
                return
            }
            animation = Animation(from: position, to: end,
                                  start: ProcessInfo.processInfo.systemUptime, duration: duration)
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
            animationTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }

        private func tick() {
            guard isEnabled, let animation else { stopMotion(); return }
            let progress = (ProcessInfo.processInfo.systemUptime - animation.start) / animation.duration
            if progress >= 1 {
                stopMotion()
                publish(animation.to)
            } else {
                publish(ClockWheelMotion.easedPosition(from: animation.from, to: animation.to, progress: progress))
            }
        }
    }
}
