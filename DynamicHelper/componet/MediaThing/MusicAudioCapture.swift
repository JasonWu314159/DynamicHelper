//
//  MusicAudioCapture.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/9/25.
//

import AppKit
import SwiftUI
import CoreAudio
import AudioToolbox
import Accelerate

// MARK: - Real-Time System Audio FFT Spectrum Engine (CoreAudio Process Tap + Accelerate vDSP)

final class SystemAudioSpectrumEngine {
    static let shared = SystemAudioSpectrumEngine()
    
    static let bandCount = 4
    
    private let controlQueue = DispatchQueue(label: "com.jason.DynamicHelper.AudioTapControl", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "com.jason.DynamicHelper.AudioTapIO", qos: .userInteractive)
    
    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var defaultOutputListener: AudioObjectPropertyListenerBlock?
    
    private var retainerCount: Int = 0
    private var stopWorkItem: DispatchWorkItem?
    private var isCapturing: Bool = false
    private var isSuspendedForSleep: Bool = false
    private var captureBlockedForSession: Bool = false
    private var sleepObservers: [NSObjectProtocol] = []
    
    // Audio format & FFT state (accessed strictly on ioQueue)
    private var sampleRate: Double = 48000.0
    private let fftSize: Int = 1024
    private let log2n: vDSP_Length = 10
    private let halfN: Int = 512
    private var fftSetup: FFTSetup?
    private var ringBuffer: [Float]
    private var ringWriteIndex: Int = 0
    private var window: [Float]
    private var windowed: [Float]
    private var fftInput: [Float]
    private var realPart: [Float]
    private var imagPart: [Float]
    private var magSquared: [Float]
    private var lastFFTTime: CFTimeInterval = 0
    private var runningPeakDB: Float = -24.0
    private var lastSampleReceivedTime: CFTimeInterval = 0
    
    // Thread-safe output levels shared with UI
    private let levelsLock = NSLock()
    private var _levels: [CGFloat] = Array(repeating: 0, count: bandCount)
    private var _hasEverReceivedLiveAudio: Bool = false
    private var _captureStartTime: CFTimeInterval = 0
    private var _tapFailed: Bool = false
    private var _isSilentPermissionShutdownScheduled: Bool = false
    
    private init() {
        ringBuffer = [Float](repeating: 0, count: fftSize)
        window = [Float](repeating: 0, count: fftSize)
        windowed = [Float](repeating: 0, count: fftSize)
        fftInput = [Float](repeating: 0, count: fftSize)
        realPart = [Float](repeating: 0, count: halfN)
        imagPart = [Float](repeating: 0, count: halfN)
        magSquared = [Float](repeating: 0, count: halfN)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        installSleepObservers()
    }
    
    deinit {
        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in sleepObservers {
            wsCenter.removeObserver(obs)
        }
        sleepObservers.removeAll()
        shutdownImmediately()
        if let setup = fftSetup {
            vDSP_destroy_fftsetup(setup)
            fftSetup = nil
        }
    }
    
    private func installSleepObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        let sleepNames: [Notification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification
        ]
        let wakeNames: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification
        ]
        for name in sleepNames {
            let obs = wsCenter.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.controlQueue.async {
                    guard let self, !self.isSuspendedForSleep else { return }
                    self.isSuspendedForSleep = true
                    self.stopCaptureOnControlQueue(removeOutputListener: true)
                }
            }
            sleepObservers.append(obs)
        }
        for name in wakeNames {
            let obs = wsCenter.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.controlQueue.async {
                    guard let self, self.isSuspendedForSleep else { return }
                    self.isSuspendedForSleep = false
                    if self.retainerCount > 0 && !self.isCapturing && !self.captureBlockedForSession {
                        self.startCaptureOnControlQueue()
                    }
                }
            }
            sleepObservers.append(obs)
        }
    }
    
    // MARK: - Lifecycle
    
    func retainCapture() {
        controlQueue.async { [weak self] in
            guard let self else { return }
            self.retainerCount += 1
            self.stopWorkItem?.cancel()
            self.stopWorkItem = nil
            if !self.isCapturing && !self.isSuspendedForSleep && !self.captureBlockedForSession {
                self.startCaptureOnControlQueue()
            }
        }
    }
    
    func releaseCapture() {
        controlQueue.async { [weak self] in
            guard let self else { return }
            self.retainerCount = max(0, self.retainerCount - 1)
            guard self.retainerCount == 0 else { return }
            
            // 短暫延遲釋放，避免滑鼠展開/收合劉海時頻繁重建 CoreAudio Tap
            self.stopWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.retainerCount == 0 else { return }
                self.stopCaptureOnControlQueue(removeOutputListener: true)
            }
            self.stopWorkItem = work
            self.controlQueue.asyncAfter(deadline: .now() + 1.5, execute: work)
        }
    }
    
    func shutdownImmediately() {
        controlQueue.sync {
            stopWorkItem?.cancel()
            stopWorkItem = nil
            retainerCount = 0
            stopCaptureOnControlQueue(removeOutputListener: true)
        }
    }
    
    /// Returns live FFT band levels (0...1) and whether real system audio capture is active.
    func readState() -> (levels: [CGFloat], useLiveAudio: Bool) {
        levelsLock.lock()
        let levels = _levels
        let everLive = _hasEverReceivedLiveAudio
        let failed = _tapFailed
        let startTime = _captureStartTime
        let shouldStopDeadTap: Bool
        if !everLive && !failed && startTime > 0 && (CACurrentMediaTime() - startTime) > 5.0 && !_isSilentPermissionShutdownScheduled {
            _isSilentPermissionShutdownScheduled = true
            _tapFailed = true
            shouldStopDeadTap = true
        } else {
            shouldStopDeadTap = false
        }
        levelsLock.unlock()
        
        if shouldStopDeadTap {
            // 權限遭拒時 Tap 持續只送出 0 樣本；主動關閉並鎖定本回合不再重試，避免反覆跳出權限視窗
            controlQueue.async { [weak self] in
                guard let self else { return }
                self.captureBlockedForSession = true
                self.stopCaptureOnControlQueue(removeOutputListener: true)
            }
            return (levels, false)
        }
        
        if everLive {
            return (levels, true)
        }
        if failed {
            return (levels, false)
        }
        // 等待剛建立 Tap 的前 1.5 秒，若完全沒有任何音訊樣本（例如系統音訊權限遭拒）則退回流暢模擬動畫
        let elapsed = CACurrentMediaTime() - startTime
        if startTime > 0 && elapsed > 1.5 {
            return (levels, false)
        }
        return (levels, true)
    }
    
    // MARK: - CoreAudio Process Tap Setup
    
    private func startCaptureOnControlQueue() {
        guard !captureBlockedForSession else { return }
        stopCaptureOnControlQueue(removeOutputListener: false)
        installDefaultOutputChangeListener()
        
        let tapDesc = CATapDescription(monoGlobalTapButExcludeProcesses: [])
        tapDesc.name = "DynamicHelper Audio Spectrum Tap"
        tapDesc.isPrivate = true
        tapDesc.muteBehavior = .unmuted
        let tapUUIDString = tapDesc.uuid.uuidString
        
        var newTapID: AudioObjectID = kAudioObjectUnknown
        let tapStatus = AudioHardwareCreateProcessTap(tapDesc, &newTapID)
        guard tapStatus == noErr, newTapID != kAudioObjectUnknown else {
            captureBlockedForSession = true
            removeDefaultOutputChangeListener()
            markTapFailed()
            return
        }
        
        // 讀取 Tap 的真實取樣率
        var tapFormat = AudioStreamBasicDescription()
        var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var formatAddr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let tapSampleRate: Double
        if AudioObjectGetPropertyData(newTapID, &formatAddr, 0, nil, &formatSize, &tapFormat) == noErr,
           tapFormat.mSampleRate > 0 {
            tapSampleRate = tapFormat.mSampleRate
        } else {
            tapSampleRate = 48000.0
        }
        
        let outputUID = fetchDefaultOutputDeviceUID()
        let aggregateUID = "com.jason.DynamicHelper.SpectrumAggregate.\(UUID().uuidString)"
        
        func createAggregate(includeOutputSubDevice: Bool) -> AudioObjectID {
            var desc: [String: Any] = [
                kAudioAggregateDeviceNameKey: "DynamicHelper Spectrum Aggregate",
                kAudioAggregateDeviceUIDKey: aggregateUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [
                    [
                        kAudioSubTapDriftCompensationKey: true,
                        kAudioSubTapUIDKey: tapUUIDString
                    ]
                ]
            ]
            if includeOutputSubDevice, let outputUID {
                desc[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
                desc[kAudioAggregateDeviceClockDeviceKey] = outputUID
                desc[kAudioAggregateDeviceSubDeviceListKey] = [
                    [kAudioSubDeviceUIDKey: outputUID]
                ]
            }
            var aggID: AudioObjectID = kAudioObjectUnknown
            let st = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &aggID)
            return st == noErr ? aggID : kAudioObjectUnknown
        }
        
        var newAggregateID = createAggregate(includeOutputSubDevice: outputUID != nil)
        if newAggregateID == kAudioObjectUnknown && outputUID != nil {
            newAggregateID = createAggregate(includeOutputSubDevice: false)
        }
        
        guard newAggregateID != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(newTapID)
            markTapFailed()
            return
        }
        
        // 同步初始化 IO 佇列上的 FFT 狀態
        ioQueue.sync {
            self.sampleRate = tapSampleRate
            self.ringBuffer.withUnsafeMutableBufferPointer { buf in
                buf.initialize(repeating: 0)
            }
            self.ringWriteIndex = 0
            self.lastFFTTime = 0
            self.runningPeakDB = -24.0
            self.lastSampleReceivedTime = 0
        }
        
        var newIOProcID: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&newIOProcID, newAggregateID, ioQueue) { [weak self] _, inInputData, _, _, _ in
            self?.processAudioInput(inInputData)
        }
        
        guard ioStatus == noErr, let validIOProcID = newIOProcID else {
            AudioHardwareDestroyAggregateDevice(newAggregateID)
            AudioHardwareDestroyProcessTap(newTapID)
            markTapFailed()
            return
        }
        
        let startStatus = AudioDeviceStart(newAggregateID, validIOProcID)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(newAggregateID, validIOProcID)
            AudioHardwareDestroyAggregateDevice(newAggregateID)
            AudioHardwareDestroyProcessTap(newTapID)
            markTapFailed()
            return
        }
        
        self.tapID = newTapID
        self.aggregateDeviceID = newAggregateID
        self.ioProcID = validIOProcID
        self.isCapturing = true
        
        levelsLock.lock()
        _tapFailed = false
        _hasEverReceivedLiveAudio = false
        _isSilentPermissionShutdownScheduled = false
        _captureStartTime = CACurrentMediaTime()
        levelsLock.unlock()
    }
    
    private func stopCaptureOnControlQueue(removeOutputListener: Bool = true) {
        if removeOutputListener {
            removeDefaultOutputChangeListener()
        }
        
        if aggregateDeviceID != kAudioObjectUnknown {
            if let procID = ioProcID {
                _ = AudioDeviceStop(aggregateDeviceID, procID)
                _ = AudioDeviceDestroyIOProcID(aggregateDeviceID, procID)
                ioProcID = nil
            }
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = kAudioObjectUnknown
        }
        
        if tapID != kAudioObjectUnknown {
            _ = AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
        
        isCapturing = false
        levelsLock.lock()
        _levels = Array(repeating: 0, count: Self.bandCount)
        _hasEverReceivedLiveAudio = false
        _captureStartTime = 0
        levelsLock.unlock()
    }
    
    private func markTapFailed() {
        levelsLock.lock()
        _tapFailed = true
        _hasEverReceivedLiveAudio = false
        _levels = Array(repeating: 0, count: Self.bandCount)
        levelsLock.unlock()
    }
    
    private func installDefaultOutputChangeListener() {
        guard defaultOutputListener == nil else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.controlQueue.async {
                guard self.retainerCount > 0, !self.captureBlockedForSession else { return }
                self.startCaptureOnControlQueue()
            }
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, controlQueue, block) == noErr {
            defaultOutputListener = block
        }
    }
    
    private func removeDefaultOutputChangeListener() {
        guard let block = defaultOutputListener else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, controlQueue, block)
        defaultOutputListener = nil
    }
    
    private func fetchDefaultOutputDeviceUID() -> String? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var devAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &devAddr, 0, nil, &size, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown else {
            return nil
        }
        
        var uid: Unmanaged<CFString>?
        var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var uidAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &uidAddr, 0, nil, &uidSize, &uid) == noErr else {
            return nil
        }
        return uid?.takeRetainedValue() as String?
    }
    
    // MARK: - Real-Time Audio Buffer Processing & FFT (ioQueue)
    
    private func processAudioInput(_ inputData: UnsafePointer<AudioBufferList>) {
        let bufferList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        guard !bufferList.isEmpty else { return }
        
        // Tap 的輸入串流永遠附加於最後一個非空 AudioBuffer（同時相容純輸出裝置與全雙工介面）
        var targetBuffer: AudioBuffer?
        for buf in bufferList.reversed() {
            if buf.mData != nil && buf.mDataByteSize >= MemoryLayout<Float>.size {
                targetBuffer = buf
                break
            }
        }
        guard let audioBuffer = targetBuffer, let rawPtr = audioBuffer.mData else { return }
        
        let channels = max(1, Int(audioBuffer.mNumberChannels))
        let totalFloats = Int(audioBuffer.mDataByteSize) / MemoryLayout<Float>.size
        let frameCount = totalFloats / channels
        guard frameCount > 0 else { return }
        
        let floatPtr = rawPtr.assumingMemoryBound(to: Float.self)
        var peakAbs: Float = 0
        
        if channels == 1 {
            for i in 0..<frameCount {
                let s = floatPtr[i]
                let a = abs(s)
                if a > peakAbs { peakAbs = a }
                ringBuffer[ringWriteIndex] = s
                ringWriteIndex = (ringWriteIndex + 1) & (fftSize - 1)
            }
        } else {
            let invChannels = 1.0 / Float(channels)
            for f in 0..<frameCount {
                var sum: Float = 0
                let base = f * channels
                for c in 0..<channels {
                    sum += floatPtr[base + c]
                }
                let mono = sum * invChannels
                let a = abs(mono)
                if a > peakAbs { peakAbs = a }
                ringBuffer[ringWriteIndex] = mono
                ringWriteIndex = (ringWriteIndex + 1) & (fftSize - 1)
            }
        }
        
        let now = CACurrentMediaTime()
        if peakAbs > 1e-6 {
            lastSampleReceivedTime = now
        }
        
        // 限制 FFT 計算頻率在 ~33Hz（每 ~30ms 一次），兼顧低 CPU 與流暢度
        guard now - lastFFTTime >= 0.028 else { return }
        let dt = lastFFTTime > 0 ? Float(now - lastFFTTime) : 0.03
        lastFFTTime = now
        
        computeFFTBands(dt: dt, hasNonZeroSignal: peakAbs > 1e-6 || (now - lastSampleReceivedTime) < 0.25)
    }
    
    private func computeFFTBands(dt: Float, hasNonZeroSignal: Bool) {
        guard let setup = fftSetup else { return }
        
        // 若目前為完全靜音，直接輸出 0（讓柱狀條平滑落回最低高度）
        if !hasNonZeroSignal {
            levelsLock.lock()
            _levels = [0, 0, 0, 0]
            levelsLock.unlock()
            return
        }
        
        // 依時間順序自環形緩衝區拷貝 1024 個樣本
        let tailCount = fftSize - ringWriteIndex
        for i in 0..<tailCount {
            windowed[i] = ringBuffer[ringWriteIndex + i]
        }
        for i in 0..<ringWriteIndex {
            windowed[tailCount + i] = ringBuffer[i]
        }
        
        // 套用 Hann 窗函數降低頻譜洩漏（獨立輸出緩衝區，避免即時音訊執行緒 CoW 堆複製與 exclusivity 風險）
        vDSP_vmul(windowed, 1, window, 1, &fftInput, 1, vDSP_Length(fftSize))
        
        // 執行 Accelerate 硬體加速實數 FFT
        realPart.withUnsafeMutableBufferPointer { realBuf in
            imagPart.withUnsafeMutableBufferPointer { imagBuf in
                guard let realBase = realBuf.baseAddress, let imagBase = imagBuf.baseAddress else { return }
                var splitComplex = DSPSplitComplex(realp: realBase, imagp: imagBase)
                fftInput.withUnsafeBufferPointer { winBuf in
                    guard let winBase = winBuf.baseAddress else { return }
                    winBase.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { complexPtr in
                        vDSP_ctoz(complexPtr, 2, &splitComplex, 1, vDSP_Length(halfN))
                    }
                }
                vDSP_fft_zrip(setup, &splitComplex, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&splitComplex, 1, &magSquared, 1, vDSP_Length(halfN))
            }
        }
        
        // 4 個對數聽覺頻段：低頻(50-220Hz)、中低頻(220-850Hz)、中高頻(850-3000Hz)、高頻(3000-12000Hz)
        let binHz = Float(sampleRate) / Float(fftSize)
        let bandRangesHz: [(Float, Float)] = [
            (50, 220),
            (220, 850),
            (850, 3000),
            (3000, 12000)
        ]
        // 補償音樂自然的粉紅雜訊高頻衰減，讓 4 個頻段都具良好視覺動態
        let bandGains: [Float] = [0.85, 1.15, 1.65, 2.55]
        let normScale: Float = 1.0 / Float(fftSize * fftSize)
        
        var bandDBs: [Float] = [Float](repeating: -80.0, count: Self.bandCount)
        var frameMaxDB: Float = -80.0
        
        for b in 0..<Self.bandCount {
            let startBin = max(1, min(halfN - 1, Int(floor(bandRangesHz[b].0 / binHz))))
            let endBin = max(startBin, min(halfN - 1, Int(ceil(bandRangesHz[b].1 / binHz))))
            
            var sumSq: Float = 0
            var peakSq: Float = 0
            let count = endBin - startBin + 1
            for k in startBin...endBin {
                let m2 = magSquared[k] * normScale
                sumSq += m2
                if m2 > peakSq { peakSq = m2 }
            }
            let rmsMag = sqrt(sumSq / Float(max(1, count)))
            let peakMag = sqrt(peakSq)
            let combined = (rmsMag * 0.65 + peakMag * 0.35) * bandGains[b]
            let db = 20.0 * log10(max(combined, 1e-6))
            bandDBs[b] = db
            if db > frameMaxDB { frameMaxDB = db }
        }
        
        // 柔和的自動增益控制（AGC），無論系統音量大小都能清楚呈現真實頻率起伏
        runningPeakDB = max(runningPeakDB - 3.5 * dt, -38.0)
        if frameMaxDB > runningPeakDB {
            runningPeakDB = runningPeakDB * 0.6 + frameMaxDB * 0.4
        }
        let ceilingDB = max(runningPeakDB + 2.0, -30.0)
        let dynamicRangeDB: Float = 34.0
        let floorDB = ceilingDB - dynamicRangeDB
        
        var normalizedLevels: [CGFloat] = [0, 0, 0, 0]
        for b in 0..<Self.bandCount {
            let raw = (bandDBs[b] - floorDB) / dynamicRangeDB
            let clamped = max(0, min(1, raw))
            normalizedLevels[b] = CGFloat(pow(clamped, 0.85))
        }
        
        levelsLock.lock()
        _levels = normalizedLevels
        _hasEverReceivedLiveAudio = true
        levelsLock.unlock()
    }
}

// MARK: - AudioSpectrum NSView

final class AudioSpectrum: NSView {
    private var barLayers: [CAShapeLayer] = []
    private var displayTimer: Timer?
    private let barWidth: CGFloat = 2
    private let barCount: Int = SystemAudioSpectrumEngine.bandCount
    private let spacing: CGFloat = 2
    private let totalHeight: CGFloat = 14
    private let minScale: CGFloat = 0.35

    private var smoothedScales: [CGFloat] = Array(repeating: 0.35, count: SystemAudioSpectrumEngine.bandCount)
    private var fallbackTickCounter: Int = 0
    private var fallbackTargets: [CGFloat] = Array(repeating: 0.35, count: SystemAudioSpectrumEngine.bandCount)
    private var hasRetainedCapture: Bool = false

    private(set) var isAnimating = false

    // MARK: - Init
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupBars()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        setupBars()
    }

    deinit {
        stopAnimating()
        barLayers.removeAll()
    }

    // MARK: - Lifecycle hooks
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            stopAnimating()
        }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil {
            stopAnimating()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, isAnimating {
            startAnimating()
        }
    }

    // MARK: - Public API
    func setPlaying(_ playing: Bool) {
        if playing {
            if !isAnimating {
                isAnimating = true
                if window != nil { startAnimating() }
            }
        } else {
            isAnimating = false
            stopAnimating()
        }
    }

    // MARK: - Setup
    private func setupBars() {
        guard let container = layer else { return }

        let totalWidth = CGFloat(barCount) * barWidth + CGFloat(max(0, barCount - 1)) * spacing
        setFrameSize(.init(width: totalWidth, height: totalHeight))

        barLayers.forEach { $0.removeFromSuperlayer() }
        barLayers.removeAll()

        for i in 0..<barCount {
            let x = CGFloat(i) * (barWidth + spacing)
            let bar = CAShapeLayer()
            bar.frame = CGRect(x: x, y: 0, width: barWidth, height: totalHeight)
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.0)   // 由底部向上縮放
            bar.position = CGPoint(x: x + barWidth / 2, y: 0)
            bar.fillColor = NSColor.white.cgColor
            bar.transform = CATransform3DMakeScale(1, minScale, 1)

            let path = CGPath(roundedRect: CGRect(x: 0, y: 0, width: barWidth, height: totalHeight),
                              cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil)
            bar.path = path

            container.addSublayer(bar)
            barLayers.append(bar)
        }
    }

    // MARK: - Animation control
    private func startAnimating() {
        guard displayTimer == nil, window != nil else { return }
        if !hasRetainedCapture {
            hasRetainedCapture = true
            SystemAudioSpectrumEngine.shared.retainCapture()
        }
        
        // 30fps GPU 動畫更新，從真實系統音訊 FFT 讀取即時頻率
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.updateBars()
        }
        timer.tolerance = 0.005
        RunLoop.main.add(timer, forMode: .common)
        displayTimer = timer
        updateBars()
    }

    private func stopAnimating() {
        displayTimer?.invalidate()
        displayTimer = nil
        if hasRetainedCapture {
            hasRetainedCapture = false
            SystemAudioSpectrumEngine.shared.releaseCapture()
        }
        removeAllBarAnimations()
        resetBars()
    }

    private func removeAllBarAnimations() {
        barLayers.forEach { $0.removeAllAnimations() }
    }

    private func resetBars() {
        smoothedScales = Array(repeating: minScale, count: barCount)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        barLayers.forEach { $0.transform = CATransform3DMakeScale(1, minScale, 1) }
        CATransaction.commit()
    }

    // MARK: - Tick
    private func updateBars() {
        guard window != nil, layer != nil else { return }

        let (liveLevels, useLiveAudio) = SystemAudioSpectrumEngine.shared.readState()
        let span = 1.0 - minScale
        
        if !useLiveAudio {
            // 若使用者未授予系統音訊擷取權限，平滑退回原本動態效果避免完全靜止
            fallbackTickCounter += 1
            if fallbackTickCounter >= 9 {
                fallbackTickCounter = 0
                for i in 0..<barCount {
                    fallbackTargets[i] = CGFloat.random(in: minScale...1.0)
                }
            }
        }
        
        var anyChanged = false
        var nextScales = smoothedScales
        for idx in 0..<barLayers.count {
            let targetScale: CGFloat
            if useLiveAudio {
                let norm = idx < liveLevels.count ? liveLevels[idx] : 0
                targetScale = minScale + norm * span
            } else {
                targetScale = fallbackTargets[idx]
            }
            
            // 快速上升、平順回落，呈現自然真實的音頻跳動感
            let current = smoothedScales[idx]
            let smoothing: CGFloat = targetScale > current ? 0.62 : 0.24
            let nextScale = max(minScale, min(1.0, current + (targetScale - current) * smoothing))
            if abs(nextScale - current) >= 0.002 {
                anyChanged = true
            }
            nextScales[idx] = nextScale
        }
        
        guard anyChanged else { return }
        smoothedScales = nextScales
        
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.055)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        for idx in 0..<barLayers.count {
            barLayers[idx].transform = CATransform3DMakeScale(1, smoothedScales[idx], 1)
        }
        CATransaction.commit()
    }
}

// SwiftUI 包裝
struct AudioSpectrumView: NSViewRepresentable {
    @Binding var isPlaying: Bool

    func makeNSView(context: Context) -> AudioSpectrum {
        let v = AudioSpectrum()
        v.setPlaying(isPlaying)
        return v
    }

    func updateNSView(_ nsView: AudioSpectrum, context: Context) {
        nsView.setPlaying(isPlaying)
    }
}
#Preview {
    AudioSpectrumView(isPlaying: .constant(true))
        .frame(width: 16, height: 20)
        .padding()
}
