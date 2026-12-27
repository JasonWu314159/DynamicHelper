import Accelerate
import AppKit
import MetalPerformanceShaders
import SwiftUI

enum MacWarmup {
    enum Mode: String, CaseIterable {
        case standard, strong

        var label: String {
            switch self {
            case .standard: "一般 · CPU"
            case .strong: "強力 · CPU + GPU"
            }
        }

        var runningLabel: String {
            switch self {
            case .standard: "暖機中"
            case .strong: "強力暖機中"
            }
        }
    }

    enum StopReason {
        case finished
        case thermal
        case lowPower
        case gpuUnavailable
        case gpuFailed

        var message: String {
            switch self {
            case .finished: "暖機時間已到"
            case .thermal: "目前熱壓力偏高或無法確認，請等 Mac 冷卻後再試"
            case .lowPower: "低耗電模式已開啟"
            case .gpuUnavailable: "GPU 暖機無法啟動，可改用一般模式"
            case .gpuFailed: "GPU 運算中斷，暖機已停止"
            }
        }
    }

    static func restriction(for process: ProcessInfo = .processInfo) -> StopReason? {
        if process.thermalState != .nominal { return .thermal }
        if process.isLowPowerModeEnabled { return .lowPower }
        return nil
    }

    static var workerCount: Int {
        min(4, max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
    }

    nonisolated static func run(mode: Mode, until deadline: ContinuousClock.Instant) async -> StopReason? {
        guard !Task.isCancelled else { return nil }
        if let reason = stopReason(at: .now, deadline: deadline) { return reason }

        let gpu = mode == .strong ? MacWarmupGPU() : nil
        if mode == .strong && gpu == nil { return .gpuUnavailable }

        return await withTaskGroup(of: StopReason?.self) { group in
            for _ in 0..<workerCount {
                group.addTask { await runWorker(until: deadline) }
            }
            if let gpu {
                group.addTask { await runGPU(gpu, until: deadline) }
            }
            let reason = await group.next() ?? nil
            group.cancelAll()
            return reason
        }
    }

    private static func stopReason(at now: ContinuousClock.Instant, deadline: ContinuousClock.Instant) -> StopReason? {
        now >= deadline ? .finished : restriction()
    }

    // Each worker uses private buffers and checks system conditions between
    // bursts. The group's first stop cancels every worker before it returns.
    nonisolated private static func runWorker(until deadline: ContinuousClock.Instant) async -> StopReason? {
        let clock = ContinuousClock()
        let input = (0..<4096).map { Float($0) / 4096 }
        var output = [Float](repeating: 0, count: input.count)
        var sampleCount = Int32(input.count)

        while !Task.isCancelled {
            let now = clock.now
            if let reason = stopReason(at: now, deadline: deadline) { return reason }

            let burstEnd = min(deadline, now.advanced(by: .milliseconds(80)))
            while clock.now < burstEnd && !Task.isCancelled {
                vvsinf(&output, input, &sampleCount)
            }

            do {
                let pauseEnd = min(deadline, burstEnd.advanced(by: .milliseconds(20)))
                try await clock.sleep(until: pauseEnd)
            } catch {
                return nil
            }
        }
        return nil
    }

    nonisolated private static func runGPU(_ gpu: MacWarmupGPU, until deadline: ContinuousClock.Instant) async -> StopReason? {
        let clock = ContinuousClock()
        while !Task.isCancelled {
            if let reason = stopReason(at: clock.now, deadline: deadline) { return reason }
            let batchTime = await gpu.executeBatch()
            guard !Task.isCancelled else { return nil }
            guard let gpuTime = batchTime else { return .gpuFailed }
            let pause: Duration = max(.milliseconds(2), .seconds(gpuTime / 2))
            do {
                try await clock.sleep(until: min(deadline, clock.now.advanced(by: pause)))
            } catch {
                return nil
            }
        }
        return nil
    }
}

struct MacWarmupGPU {
    private let queue: any MTLCommandQueue
    private let kernel: MPSMatrixMultiplication
    private let left: MPSMatrix
    private let right: MPSMatrix
    private let result: MPSMatrix

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), MPSSupportsMTLDevice(device),
              let queue = device.makeCommandQueue(maxCommandBufferCount: 1) else { return nil }

        let dimension = 1024
        let rowBytes = MPSMatrixDescriptor.rowBytes(fromColumns: dimension, dataType: .float32)
        let size = dimension * rowBytes
        guard let leftBuffer = device.makeBuffer(length: size, options: .storageModeShared),
              let rightBuffer = device.makeBuffer(length: size, options: .storageModeShared),
              let resultBuffer = device.makeBuffer(length: size, options: .storageModePrivate) else { return nil }

        let count = size / MemoryLayout<Float>.stride
        leftBuffer.contents().bindMemory(to: Float.self, capacity: count).initialize(repeating: 0.25, count: count)
        rightBuffer.contents().bindMemory(to: Float.self, capacity: count).initialize(repeating: 0.5, count: count)

        let descriptor = MPSMatrixDescriptor(rows: dimension, columns: dimension, rowBytes: rowBytes, dataType: .float32)
        self.queue = queue
        left = MPSMatrix(buffer: leftBuffer, descriptor: descriptor)
        right = MPSMatrix(buffer: rightBuffer, descriptor: descriptor)
        result = MPSMatrix(buffer: resultBuffer, descriptor: descriptor)
        kernel = MPSMatrixMultiplication(device: device, transposeLeft: false, transposeRight: false,
                                        resultRows: dimension, resultColumns: dimension, interiorColumns: dimension,
                                        alpha: 1, beta: 0)
    }

    // Wait for this batch before reusing the buffers or submitting any more work.
    func executeBatch() async -> TimeInterval? {
        guard let command = queue.makeCommandBuffer() else { return nil }
        command.label = "DynamicHelper Warmup"
        kernel.encode(commandBuffer: command, leftMatrix: left, rightMatrix: right, resultMatrix: result)
        guard !Task.isCancelled else { return nil }
        return await withCheckedContinuation { continuation in
            command.addCompletedHandler { completed in
                continuation.resume(returning: completed.status == .completed
                                    ? max(0, completed.gpuEndTime - completed.gpuStartTime) : nil)
            }
            command.commit()
        }
    }
}

@MainActor
struct MacWarmupCommand: View {
    let query: String

    @State private var minutes = 3
    @State private var mode = MacWarmup.Mode.standard
    @State private var deadline: ContinuousClock.Instant?
    @State private var status: String?

    private var matchesQuery: Bool {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return search.isEmpty || ["mac 暖暖包", "暖機", "加熱", "warmup", "hand warmer"]
            .contains { $0.contains(search) || search.contains($0) }
    }

    var body: some View {
        Group {
            if matchesQuery || deadline != nil {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 11) {
                        Image(systemName: "flame")
                            .font(.title3)
                            .foregroundStyle(.orange)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Mac 暖暖包").fontWeight(.medium)
                            if let deadline {
                                TimelineView(.periodic(from: .now, by: 1)) { _ in
                                    let remaining = ContinuousClock.now.duration(to: deadline)
                                    let seconds = max(0, Int(remaining.components.seconds)
                                                      + (remaining.components.attoseconds > 0 ? 1 : 0))
                                    Text("\(mode.runningLabel) · 剩餘 \(ClockCountdownStore.formatted(seconds))")
                                        .monospacedDigit()
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            } else {
                                Text(status ?? "使用 \(MacWarmup.workerCount) 個 CPU 工作執行緒")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if deadline != nil {
                            Button("停止暖機") { stop("暖機已停止") }
                        } else {
                            Picker("暖機時間", selection: $minutes) {
                                ForEach([1, 3, 5], id: \.self) { value in
                                    Text("\(value) 分鐘").tag(value)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                            Button("開始暖機", action: start)
                        }
                    }
                    if deadline == nil {
                        Picker("暖機模式", selection: $mode) {
                            ForEach(MacWarmup.Mode.allCases, id: \.self) { option in
                                Text(option.label).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.leading, 37)
                    }
                    Text("請將 Mac 放在通風的硬質平面上。關閉此視窗或 Mac 睡眠時會停止。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 37)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .task(id: deadline, priority: .utility) { [deadline, mode] in
            guard let deadline else { return }
            let worker = Task.detached(priority: .medium) {
                await MacWarmup.run(mode: mode, until: deadline)
            }
            let reason = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, self.deadline == deadline, let reason else { return }
            stop(reason.message)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            guard deadline != nil, let window = note.object as? NSWindow,
                  window.windowController is SmartAssistantToolWindow else { return }
            stop("暖機已停止")
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            if deadline != nil { stop("Mac 進入睡眠，暖機已停止") }
        }
        .onDisappear {
            if deadline != nil { stop("暖機已停止") }
        }
    }

    private func start() {
        if let reason = MacWarmup.restriction() {
            status = reason.message
            return
        }
        status = nil
        deadline = ContinuousClock.now.advanced(by: .seconds(minutes * 60))
    }

    private func stop(_ message: String) {
        deadline = nil
        status = message
    }
}
