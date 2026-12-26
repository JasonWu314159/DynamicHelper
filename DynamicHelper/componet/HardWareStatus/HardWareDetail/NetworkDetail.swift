//
//  NetworkDetail.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/9/29.
//

import SwiftUI
import AppKit
import Darwin

// MARK: - Fast.com-Style Live Streaming Speed Tester

final class NetworkSpeedTester: NSObject, ObservableObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = NetworkSpeedTester()
    
    enum Phase: Equatable {
        case idle
        case ping
        case download
        case upload
        case completed
        case failed(String)
        
        var isRunning: Bool {
            switch self {
            case .ping, .download, .upload: return true
            default: return false
            }
        }
        
        var badgeText: String {
            switch self {
            case .idle: return "就緒"
            case .ping: return "測延遲…"
            case .download: return "下載中 ↓"
            case .upload: return "上傳中 ↑"
            case .completed: return "完成"
            case .failed: return "失敗"
            }
        }
    }
    
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var liveDisplayMbps: Double = 0
    @Published private(set) var downloadMbps: Double? = nil
    @Published private(set) var uploadMbps: Double? = nil
    @Published private(set) var pingMs: Double? = nil
    @Published private(set) var jitterMs: Double? = nil
    @Published private(set) var progress: Double = 0
    @Published private(set) var lastTestedAt: Date? = nil
    
    private let stateLock = NSLock()
    private let delegateQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.jason.DynamicHelper.SpeedTestDelegateQueue"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()
    
    private var activeRunID: UUID? = nil
    private var currentSession: URLSession? = nil
    private var activeTasks: [URLSessionTask] = []
    private var fallbackProcess: Process? = nil
    private var tickTimer: DispatchSourceTimer? = nil
    
    private var internalPhase: Phase = .idle
    private var phaseStartTime: TimeInterval = 0
    private var byteEvents: [(time: TimeInterval, bytes: Int64)] = []
    private var smoothedMbps: Double = 0
    private var finalDownloadMbps: Double = 0
    private var uploadPayload: Data? = nil // 4 MB buffer allocated lazily only during active upload tests
    
    private let downloadDuration: TimeInterval = 5.0
    private let uploadDuration: TimeInterval = 4.5
    private let downloadConcurrency = 4
    private let uploadConcurrency = 3
    
    private override init() {
        super.init()
    }
    
    func toggleTest() {
        if phase.isRunning {
            stopTest()
        } else {
            startTest()
        }
    }
    
    func startTest() {
        stopTest(resetToIdle: false)
        
        let runID = UUID()
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        config.httpMaximumConnectionsPerHost = 6
        let session = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
        
        stateLock.lock()
        self.activeRunID = runID
        self.currentSession = session
        self.activeTasks.removeAll()
        self.byteEvents.removeAll()
        self.smoothedMbps = 0
        self.finalDownloadMbps = 0
        self.internalPhase = .ping
        self.phaseStartTime = ProcessInfo.processInfo.systemUptime
        stateLock.unlock()
        
        DispatchQueue.main.async {
            self.phase = .ping
            self.liveDisplayMbps = 0
            self.downloadMbps = nil
            self.uploadMbps = nil
            self.pingMs = nil
            self.jitterMs = nil
            self.progress = 0.04
        }
        
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.runPingPhase(runID: runID, session: session)
        }
    }
    
    func stopTest(resetToIdle: Bool = true) {
        stateLock.lock()
        self.activeRunID = nil
        self.internalPhase = .idle
        let timer = self.tickTimer
        self.tickTimer = nil
        let tasks = self.activeTasks
        self.activeTasks.removeAll()
        let session = self.currentSession
        self.currentSession = nil
        let proc = self.fallbackProcess
        self.fallbackProcess = nil
        self.byteEvents.removeAll()
        self.uploadPayload = nil
        stateLock.unlock()
        
        timer?.cancel()
        tasks.forEach { $0.cancel() }
        session?.invalidateAndCancel()
        if let proc, proc.isRunning {
            proc.terminate()
        }
        
        if resetToIdle {
            DispatchQueue.main.async {
                if self.downloadMbps != nil || self.uploadMbps != nil {
                    self.phase = .completed
                    self.liveDisplayMbps = self.downloadMbps ?? self.uploadMbps ?? 0
                    self.progress = 1.0
                } else {
                    self.phase = .idle
                    self.liveDisplayMbps = 0
                    self.progress = 0
                }
            }
        }
    }
    
    private func isRunActive(_ runID: UUID) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return self.activeRunID == runID
    }
    
    // MARK: - Phase 1: Unloaded Ping & Jitter
    
    private func runPingPhase(runID: UUID, session: URLSession) {
        guard let pingURL = URL(string: "https://speed.cloudflare.com/__down?bytes=0") else {
            runAppleNetworkQualityFallback(runID: runID)
            return
        }
        
        final class PingProbeBox {
            let lock = NSLock()
            var rtts: [Double] = []
            var succeeded: Bool = false
        }
        let probeBox = PingProbeBox()
        let totalProbes = 4
        
        for i in 0..<totalProbes {
            guard isRunActive(runID) else { return }
            let sem = DispatchSemaphore(value: 0)
            var request = URLRequest(url: pingURL)
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            request.timeoutInterval = 3.5
            
            let t0 = ProcessInfo.processInfo.systemUptime
            probeBox.lock.lock()
            probeBox.succeeded = false
            probeBox.lock.unlock()
            
            let task = session.dataTask(with: request) { _, response, error in
                let elapsedMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000.0
                if error == nil, let http = response as? HTTPURLResponse, (200..<400).contains(http.statusCode) {
                    probeBox.lock.lock()
                    probeBox.succeeded = true
                    if i > 0 { // Skip 1st probe (TCP+TLS handshake warmup)
                        probeBox.rtts.append(elapsedMs)
                    }
                    probeBox.lock.unlock()
                }
                sem.signal()
            }
            task.resume()
            let waitRes = sem.wait(timeout: .now() + 4.0)
            if waitRes == .timedOut {
                task.cancel()
            }
            
            probeBox.lock.lock()
            let succeeded = probeBox.succeeded
            let currentMinPing = probeBox.rtts.min()
            probeBox.lock.unlock()
            
            if !succeeded && i == 0 {
                // Cloudflare unreachable — fall back to Apple native networkQuality
                runAppleNetworkQualityFallback(runID: runID)
                return
            }
            
            let pct = 0.04 + 0.06 * Double(i + 1) / Double(totalProbes)
            DispatchQueue.main.async {
                guard self.isRunActive(runID) else { return }
                self.progress = pct
                if let p = currentMinPing {
                    self.pingMs = p
                }
            }
        }
        
        guard isRunActive(runID) else { return }
        probeBox.lock.lock()
        let rtts = probeBox.rtts
        probeBox.lock.unlock()
        
        if !rtts.isEmpty {
            let bestPing = rtts.min() ?? rtts[0]
            var jitter: Double = 0
            if rtts.count >= 2 {
                var diffs: Double = 0
                for idx in 1..<rtts.count {
                    diffs += abs(rtts[idx] - rtts[idx - 1])
                }
                jitter = diffs / Double(rtts.count - 1)
            }
            DispatchQueue.main.async {
                guard self.isRunActive(runID) else { return }
                self.pingMs = bestPing
                self.jitterMs = jitter
            }
        }
        
        startDownloadPhase(runID: runID, session: session)
    }
    
    // MARK: - Phase 2: Live Multi-Stream Download
    
    private func startDownloadPhase(runID: UUID, session: URLSession) {
        guard isRunActive(runID) else { return }
        
        stateLock.lock()
        self.internalPhase = .download
        self.phaseStartTime = ProcessInfo.processInfo.systemUptime
        self.byteEvents.removeAll(keepingCapacity: true)
        self.smoothedMbps = 0
        self.activeTasks.removeAll()
        stateLock.unlock()
        
        DispatchQueue.main.async {
            guard self.isRunActive(runID) else { return }
            self.phase = .download
            self.progress = 0.10
        }
        
        for _ in 0..<downloadConcurrency {
            spawnDownloadStream(runID: runID, session: session)
        }
        
        startPhaseTicker(runID: runID, phase: .download, duration: downloadDuration) { [weak self] in
            self?.finishDownloadPhase(runID: runID, session: session)
        }
    }
    
    private func spawnDownloadStream(runID: UUID, session: URLSession) {
        guard isRunActive(runID) else { return }
        let nonce = UInt32.random(in: 0...UInt32.max)
        guard let url = URL(string: "https://speed.cloudflare.com/__down?bytes=25000000&r=\(nonce)") else { return }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let task = session.dataTask(with: req)
        stateLock.lock()
        guard self.activeRunID == runID, self.internalPhase == .download else {
            stateLock.unlock()
            return
        }
        self.activeTasks.append(task)
        stateLock.unlock()
        task.resume()
    }
    
    private func finishDownloadPhase(runID: UUID, session: URLSession) {
        guard isRunActive(runID) else { return }
        
        stateLock.lock()
        let tasks = self.activeTasks
        self.activeTasks.removeAll()
        let steadyMbps = computeSteadyStateMbpsLocked(warmupSeconds: 0.8)
        let fallbackMbps = self.smoothedMbps
        let resultMbps = steadyMbps > 0 ? steadyMbps : fallbackMbps
        self.finalDownloadMbps = resultMbps
        stateLock.unlock()
        
        tasks.forEach { $0.cancel() }
        
        if resultMbps <= 0.01 {
            runAppleNetworkQualityFallback(runID: runID)
            return
        }
        
        DispatchQueue.main.async {
            guard self.isRunActive(runID) else { return }
            self.downloadMbps = resultMbps
            self.liveDisplayMbps = resultMbps
            self.progress = 0.55
        }
        
        startUploadPhase(runID: runID, session: session)
    }
    
    // MARK: - Phase 3: Live Multi-Stream Upload
    
    private func startUploadPhase(runID: UUID, session: URLSession) {
        guard isRunActive(runID) else { return }
        
        stateLock.lock()
        self.internalPhase = .upload
        self.phaseStartTime = ProcessInfo.processInfo.systemUptime
        self.byteEvents.removeAll(keepingCapacity: true)
        self.smoothedMbps = 0
        self.activeTasks.removeAll()
        stateLock.unlock()
        
        DispatchQueue.main.async {
            guard self.isRunActive(runID) else { return }
            self.phase = .upload
            self.liveDisplayMbps = 0
            self.progress = 0.56
        }
        
        for _ in 0..<uploadConcurrency {
            spawnUploadStream(runID: runID, session: session)
        }
        
        startPhaseTicker(runID: runID, phase: .upload, duration: uploadDuration) { [weak self] in
            self?.finishUploadPhase(runID: runID)
        }
    }
    
    private func spawnUploadStream(runID: UUID, session: URLSession) {
        guard isRunActive(runID),
              let url = URL(string: "https://speed.cloudflare.com/__up") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        
        stateLock.lock()
        guard self.activeRunID == runID, self.internalPhase == .upload else {
            stateLock.unlock()
            return
        }
        let payload: Data
        if let existing = self.uploadPayload {
            payload = existing
        } else {
            let created = Data(count: 4 * 1024 * 1024)
            self.uploadPayload = created
            payload = created
        }
        let task = session.uploadTask(with: req, from: payload)
        self.activeTasks.append(task)
        stateLock.unlock()
        task.resume()
    }
    
    private func finishUploadPhase(runID: UUID) {
        guard isRunActive(runID) else { return }
        
        stateLock.lock()
        let tasks = self.activeTasks
        self.activeTasks.removeAll()
        let session = self.currentSession
        self.currentSession = nil
        let steadyMbps = computeSteadyStateMbpsLocked(warmupSeconds: 0.7)
        let fallbackMbps = self.smoothedMbps
        let upResult = steadyMbps > 0 ? steadyMbps : fallbackMbps
        let dlResult = self.finalDownloadMbps
        self.internalPhase = .completed
        self.activeRunID = nil
        self.uploadPayload = nil
        self.byteEvents.removeAll()
        stateLock.unlock()
        
        tasks.forEach { $0.cancel() }
        session?.invalidateAndCancel()
        
        DispatchQueue.main.async {
            self.uploadMbps = upResult > 0 ? upResult : nil
            self.downloadMbps = dlResult > 0 ? dlResult : self.downloadMbps
            self.liveDisplayMbps = dlResult > 0 ? dlResult : upResult
            self.progress = 1.0
            self.lastTestedAt = Date()
            self.phase = .completed
        }
    }
    
    // MARK: - Rolling Live Ticker (10 Hz)
    
    private func startPhaseTicker(
        runID: UUID,
        phase: Phase,
        duration: TimeInterval,
        onComplete: @escaping () -> Void
    ) {
        stateLock.lock()
        self.tickTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1, leeway: .milliseconds(15))
        self.tickTimer = timer
        stateLock.unlock()
        
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            guard self.activeRunID == runID, self.internalPhase == phase else {
                self.stateLock.unlock()
                timer.cancel()
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = now - self.phaseStartTime
            
            // Keep events from rolling 1.6s window for live speedometer (and preserve all events for steady-state)
            let windowStart = max(self.phaseStartTime, now - 1.5)
            var windowBytes: Int64 = 0
            for ev in self.byteEvents where ev.time >= windowStart {
                windowBytes &+= ev.bytes
            }
            let windowSpan = max(0.25, now - windowStart)
            let instantMbps = (Double(windowBytes) * 8.0) / (windowSpan * 1_000_000.0)
            if instantMbps > 0 {
                self.smoothedMbps = self.smoothedMbps == 0
                    ? instantMbps
                    : (self.smoothedMbps * 0.45 + instantMbps * 0.55)
            }
            let currentMbps = self.smoothedMbps
            let done = elapsed >= duration
            if done {
                self.tickTimer = nil
            }
            self.stateLock.unlock()
            
            if done {
                timer.cancel()
                onComplete()
                return
            }
            
            let frac = min(max(elapsed / duration, 0), 1)
            let mappedProgress: Double = (phase == .download)
                ? (0.10 + frac * 0.45)
                : (0.56 + frac * 0.42)
            
            DispatchQueue.main.async {
                guard self.isRunActive(runID) else { return }
                self.liveDisplayMbps = currentMbps
                if phase == .download {
                    self.downloadMbps = currentMbps
                } else if phase == .upload {
                    self.uploadMbps = currentMbps
                }
                self.progress = mappedProgress
            }
        }
        timer.resume()
    }
    
    private func computeSteadyStateMbpsLocked(warmupSeconds: TimeInterval) -> Double {
        guard !self.byteEvents.isEmpty else { return 0 }
        let now = ProcessInfo.processInfo.systemUptime
        let cutoff = self.phaseStartTime + warmupSeconds
        var bytes: Int64 = 0
        for ev in self.byteEvents where ev.time >= cutoff {
            bytes &+= ev.bytes
        }
        let span = now - cutoff
        if bytes > 0 && span > 0.4 {
            return (Double(bytes) * 8.0) / (span * 1_000_000.0)
        }
        let totalBytes = self.byteEvents.reduce(Int64(0)) { $0 &+ $1.bytes }
        let totalSpan = max(0.2, now - self.phaseStartTime)
        return (Double(totalBytes) * 8.0) / (totalSpan * 1_000_000.0)
    }
    
    // MARK: - URLSessionDataDelegate
    
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let now = ProcessInfo.processInfo.systemUptime
        let count = Int64(data.count)
        guard count > 0 else { return }
        stateLock.lock()
        if self.currentSession === session && self.internalPhase == .download {
            self.byteEvents.append((time: now, bytes: count))
        }
        stateLock.unlock()
    }
    
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        guard bytesSent > 0 else { return }
        stateLock.lock()
        if self.currentSession === session && self.internalPhase == .upload {
            self.byteEvents.append((time: now, bytes: bytesSent))
        }
        stateLock.unlock()
    }
    
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard error == nil else { return }
        stateLock.lock()
        guard self.currentSession === session, let runID = self.activeRunID else {
            stateLock.unlock()
            return
        }
        let currentPhase = self.internalPhase
        stateLock.unlock()
        
        if currentPhase == .download {
            spawnDownloadStream(runID: runID, session: session)
        } else if currentPhase == .upload {
            spawnUploadStream(runID: runID, session: session)
        }
    }
    
    // MARK: - Apple Native Fallback (/usr/bin/networkQuality -c)
    
    private func runAppleNetworkQualityFallback(runID: UUID) {
        guard isRunActive(runID) else { return }
        
        DispatchQueue.main.async {
            guard self.isRunActive(runID) else { return }
            self.phase = .download
            self.progress = 0.25
        }
        
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/networkQuality")
        proc.arguments = ["-c"]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        
        stateLock.lock()
        guard self.activeRunID == runID else {
            stateLock.unlock()
            return
        }
        self.fallbackProcess = proc
        stateLock.unlock()
        
        do {
            try proc.run()
        } catch {
            failTest(runID: runID, reason: "無法連線測速")
            return
        }
        
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        outPipe.fileHandleForReading.closeFile()
        
        guard isRunActive(runID) else { return }
        
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let dlBps = json["dl_throughput"] as? Double {
            let dlMbps = dlBps / 1_000_000.0
            let ulMbps = (json["ul_throughput"] as? Double).map { $0 / 1_000_000.0 }
            let rttMs = json["base_rtt"] as? Double
            
            stateLock.lock()
            let session = self.currentSession
            self.currentSession = nil
            self.fallbackProcess = nil
            self.internalPhase = .completed
            self.activeRunID = nil
            stateLock.unlock()
            session?.invalidateAndCancel()
            
            DispatchQueue.main.async {
                self.downloadMbps = dlMbps
                self.uploadMbps = ulMbps
                self.pingMs = rttMs
                self.liveDisplayMbps = dlMbps
                self.progress = 1.0
                self.lastTestedAt = Date()
                self.phase = .completed
            }
        } else {
            failTest(runID: runID, reason: "測速失敗")
        }
    }
    
    private func failTest(runID: UUID, reason: String) {
        stateLock.lock()
        guard self.activeRunID == runID else {
            stateLock.unlock()
            return
        }
        let session = self.currentSession
        self.currentSession = nil
        self.fallbackProcess = nil
        self.activeRunID = nil
        self.internalPhase = .failed(reason)
        stateLock.unlock()
        session?.invalidateAndCancel()
        
        DispatchQueue.main.async {
            self.phase = .failed(reason)
            self.progress = 0
        }
    }
}

// MARK: - Persistent Network Detail Store

final class NetworkDetailStore: ObservableObject {
    static let shared = NetworkDetailStore()
    
    struct Sample: Equatable, Sendable {
        let downloadBps: Double
        let uploadBps: Double
    }
    
    struct ProcessItem: Identifiable {
        let id: Int
        let pid: Int
        let name: String
        let downloadBps: Double
        let uploadBps: Double
        let icon: NSImage
        let revealURL: URL?
        let canForceQuit: Bool
        
        var totalBps: Double { downloadBps + uploadBps }
    }
    
    static let maxHistoryCount = 60
    
    @Published private(set) var downloadBps: Double = 0
    @Published private(set) var uploadBps: Double = 0
    @Published private(set) var totalDownloadBytes: Int64 = 0
    @Published private(set) var totalUploadBytes: Int64 = 0
    @Published private(set) var usage: Network_Usage = Network_Usage()
    @Published private(set) var isVPN: Bool = false
    @Published private(set) var history: [Sample] = []
    @Published private(set) var topProcesses: [ProcessItem] = []
    
    private let workerQueue = DispatchQueue(label: "com.jason.DynamicHelper.NetworkDetailQueue", qos: .utility)
    private var timer: Timer?
    private var isUpdating = false
    private var tickCount: Int = 0
    private var lastBandwidth: (upload: Int64, download: Int64, time: TimeInterval)? = nil
    private var iconCache: [Int: NSImage] = [:]
    private var urlCache: [Int: URL] = [:]
    private let selfPID = Int(ProcessInfo.processInfo.processIdentifier)
    
    private init() {}
    
    func startMonitoring() {
        stopMonitoring()
        tickCount = 0
        workerQueue.async {
            NetStateMonitor.shared.ensureSetup()
        }
        refresh(includeProcesses: true, refreshWiFi: true)
        let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !IslandTypeManager.shared.checkNowIslandTypeIs(.Hardware) || StatusModel.shared.nowType != .network {
                self.stopMonitoring()
                return
            }
            self.tickCount += 1
            self.refresh(
                includeProcesses: self.tickCount % 2 == 0,
                refreshWiFi: self.tickCount % 3 == 0
            )
        }
        t.tolerance = 0.1
        timer = t
    }
    
    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        workerQueue.async {
            NetStateMonitor.shared.terminate()
        }
    }
    
    func refreshPublicIP() {
        NetStateMonitor.shared.refreshPublicIP()
    }
    
    func refreshProcessesNow() {
        workerQueue.async { [weak self] in
            guard let self else { return }
            let raw = NetWorkProcessReader.shared.read()
            DispatchQueue.main.async {
                self.applyProcesses(raw)
            }
        }
    }
    
    private func refresh(includeProcesses: Bool, refreshWiFi: Bool) {
        guard !isUpdating else { return }
        isUpdating = true
        
        workerQueue.async { [weak self] in
            guard let self else { return }
            NetStateMonitor.shared.read()
            if refreshWiFi {
                NetStateMonitor.shared.refreshLiveWiFiStats()
            }
            let snap = NetStateMonitor.shared.usage
            let vpn = NetStateMonitor.shared.isVPNConnected
            let now = ProcessInfo.processInfo.systemUptime
            
            var dlBps: Double = 0
            var ulBps: Double = 0
            if let prev = self.lastBandwidth {
                let elapsed = now - prev.time
                if elapsed > 0.1 && elapsed < 10.0 {
                    let dlDelta = max(0, snap.bandwidth.download - prev.download)
                    let ulDelta = max(0, snap.bandwidth.upload - prev.upload)
                    dlBps = Double(dlDelta) / elapsed
                    ulBps = Double(ulDelta) / elapsed
                }
            }
            self.lastBandwidth = (upload: snap.bandwidth.upload, download: snap.bandwidth.download, time: now)
            
            let rawProcs: [Network_Process]? = includeProcesses ? NetWorkProcessReader.shared.read() : nil
            
            DispatchQueue.main.async {
                self.isUpdating = false
                self.downloadBps = dlBps
                self.uploadBps = ulBps
                self.totalDownloadBytes = snap.bandwidth.download
                self.totalUploadBytes = snap.bandwidth.upload
                self.usage = snap
                self.isVPN = vpn
                
                self.history.append(Sample(downloadBps: dlBps, uploadBps: ulBps))
                if self.history.count > Self.maxHistoryCount {
                    self.history.removeFirst(self.history.count - Self.maxHistoryCount)
                }
                
                if let rawProcs {
                    self.applyProcesses(rawProcs)
                }
            }
        }
    }
    
    private func applyProcesses(_ rawProcs: [Network_Process]) {
        var activePIDs = Set<Int>()
        self.topProcesses = rawProcs.prefix(8).map { proc in
            activePIDs.insert(proc.pid)
            let runningApp = NSRunningApplication(processIdentifier: pid_t(proc.pid))
            
            let icon: NSImage
            if let cached = self.iconCache[proc.pid] {
                icon = cached
            } else {
                let resolved = runningApp?.icon ?? Constants.defaultProcessIcon
                self.iconCache[proc.pid] = resolved
                icon = resolved
            }
            
            let revealURL: URL?
            if let cachedURL = self.urlCache[proc.pid] {
                revealURL = cachedURL
            } else {
                let resolvedURL = Self.resolveProcessURL(pid: proc.pid, runningApp: runningApp)
                if let resolvedURL {
                    self.urlCache[proc.pid] = resolvedURL
                }
                revealURL = resolvedURL
            }
            
            return ProcessItem(
                id: proc.pid,
                pid: proc.pid,
                name: proc.name,
                downloadBps: Double(max(0, proc.download)),
                uploadBps: Double(max(0, proc.upload)),
                icon: icon,
                revealURL: revealURL,
                canForceQuit: proc.pid > 0 && proc.pid != self.selfPID
            )
        }
        
        if self.iconCache.count > 64 {
            self.iconCache = self.iconCache.filter { activePIDs.contains($0.key) }
        }
        if self.urlCache.count > 64 {
            self.urlCache = self.urlCache.filter { activePIDs.contains($0.key) }
        }
    }
    
    private static func resolveProcessURL(pid: Int, runningApp: NSRunningApplication?) -> URL? {
        if let bundleURL = runningApp?.bundleURL,
           FileManager.default.fileExists(atPath: bundleURL.path) {
            return bundleURL
        }
        if let execURL = runningApp?.executableURL,
           FileManager.default.fileExists(atPath: execURL.path) {
            return execURL
        }
        guard pid > 0 else { return nil }
        var pathBuffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid_t(pid), &pathBuffer, UInt32(pathBuffer.count))
        guard length > 0 else { return nil }
        let path = String(cString: pathBuffer)
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }
}

// MARK: - Horizontal Trackpad Swipe Pager Controller

final class NetworkPageSwipeController: ObservableObject {
    @Published var currentPage: Int = 0
    @Published var dragOffset: CGFloat = 0
    
    let pageCount: Int = 2
    var isHovering: Bool = false
    var maxSwipeWidth: CGFloat = 540
    
    private enum LockedAxis { case horizontal, vertical }
    
    private var monitorToken: Any?
    private var lockedAxis: LockedAxis?
    private var rawOffset: CGFloat = 0
    private var lastDiscreteSwipeTime: TimeInterval = 0
    
    deinit {
        uninstall()
    }
    
    func install() {
        guard monitorToken == nil else { return }
        monitorToken = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handleScrollEvent(event)
        }
    }
    
    func uninstall() {
        if let token = monitorToken {
            NSEvent.removeMonitor(token)
            monitorToken = nil
        }
        lockedAxis = nil
        rawOffset = 0
        dragOffset = 0
    }
    
    func selectPage(_ target: Int) {
        let clamped = min(max(0, target), pageCount - 1)
        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
            currentPage = clamped
            dragOffset = 0
        }
        rawOffset = 0
        lockedAxis = nil
    }
    
    private func handleScrollEvent(_ event: NSEvent) -> NSEvent? {
        guard isHovering else { return event }
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        
        if !event.momentumPhase.isEmpty {
            return abs(dx) > abs(dy) ? nil : event
        }
        
        if event.phase.isEmpty {
            guard abs(dx) > 0.5 && abs(dx) > abs(dy) else { return event }
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastDiscreteSwipeTime > 0.32 else { return nil }
            lastDiscreteSwipeTime = now
            if dx < 0 && currentPage < pageCount - 1 {
                selectPage(currentPage + 1)
            } else if dx > 0 && currentPage > 0 {
                selectPage(currentPage - 1)
            }
            return nil
        }
        
        switch event.phase {
        case .began, .mayBegin:
            lockedAxis = nil
            rawOffset = 0
            return event
        case .changed:
            if lockedAxis == nil {
                guard abs(dx) + abs(dy) > 1.5 else { return event }
                lockedAxis = (abs(dx) >= abs(dy) * 1.15) ? .horizontal : .vertical
            }
            guard lockedAxis == .horizontal else { return event }
            rawOffset += dx
            let maxPull = max(120, maxSwipeWidth)
            rawOffset = min(max(rawOffset, -maxPull), maxPull)
            let pastEdge = (currentPage == 0 && rawOffset > 0) || (currentPage == pageCount - 1 && rawOffset < 0)
            dragOffset = pastEdge ? rawOffset * 0.25 : rawOffset
            return nil
        case .ended, .cancelled:
            guard lockedAxis == .horizontal else {
                lockedAxis = nil
                return event
            }
            let threshold: CGFloat = 42
            var target = currentPage
            if rawOffset < -threshold && currentPage < pageCount - 1 {
                target = currentPage + 1
            } else if rawOffset > threshold && currentPage > 0 {
                target = currentPage - 1
            }
            selectPage(target)
            return nil
        default:
            return event
        }
    }
}

// MARK: - Network Detail View (2 Full-Width Swipeable Pages)

struct NetworkDetail: View {
    @ObservedObject private var store = NetworkDetailStore.shared
    @ObservedObject private var speedTester = NetworkSpeedTester.shared
    @StateObject private var pager = NetworkPageSwipeController()
    
    @State private var hoveredChartIndex: Int? = nil
    @State private var hoveredProcessPID: Int? = nil
    @State private var mouseDragOffset: CGFloat = 0
    @State private var showPublicIP: Bool = false
    @State private var feedbackBanner: String? = nil
    @State private var feedbackWorkItem: DispatchWorkItem? = nil
    
    private static let downloadColor = Color(red: 0.24, green: 0.78, blue: 1.0)
    private static let uploadColor = Color(red: 1.0, green: 0.44, blue: 0.48)
    private static let goodColor = Color(red: 0.42, green: 0.90, blue: 0.64)
    private static let pageGap: CGFloat = 12
    
    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let pageWidth = max(1, geo.size.width)
                let pageStride = pageWidth + Self.pageGap
                let combinedDrag = min(max(pager.dragOffset + mouseDragOffset, -pageStride), pageStride)
                
                HStack(spacing: Self.pageGap) {
                    pageOneLiveAndSpeedTest
                        .frame(width: pageWidth, height: geo.size.height)
                    
                    pageTwoProcessesAndInfo
                        .frame(width: pageWidth, height: geo.size.height)
                }
                .offset(x: -CGFloat(pager.currentPage) * pageStride + combinedDrag)
                .hardwarePagerViewport(width: pageWidth, height: geo.size.height)
                .contentShape(Rectangle())
                .onAppear {
                    pager.maxSwipeWidth = pageStride
                }
                .onChange(of: pageWidth) { _, newWidth in
                    pager.maxSwipeWidth = newWidth + Self.pageGap
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 22)
                        .onChanged { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            guard abs(dx) > abs(dy) * 1.35 else { return }
                            let pastEdge = (pager.currentPage == 0 && dx > 0) || (pager.currentPage == pager.pageCount - 1 && dx < 0)
                            mouseDragOffset = pastEdge ? dx * 0.25 : min(max(dx, -pageStride), pageStride)
                        }
                        .onEnded { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            if abs(dx) > abs(dy) * 1.35 {
                                if dx < -50 && pager.currentPage < pager.pageCount - 1 {
                                    pager.selectPage(pager.currentPage + 1)
                                } else if dx > 50 && pager.currentPage > 0 {
                                    pager.selectPage(pager.currentPage - 1)
                                }
                            }
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                mouseDragOffset = 0
                            }
                        }
                )
            }
            .padding(.horizontal, 18)
            
            HStack(spacing: 6) {
                pageIndicatorPill(index: 0, label: "即時與測速")
                pageIndicatorPill(index: 1, label: "流量與連線")
            }
            .frame(height: 11)
        }
        .padding(.top, 4)
        .padding(.bottom, 3)
        .onHover { hovering in
            pager.isHovering = hovering
        }
        .onAppear {
            store.startMonitoring()
            pager.install()
        }
        .onDisappear {
            feedbackWorkItem?.cancel()
            feedbackWorkItem = nil
            pager.uninstall()
            store.stopMonitoring()
        }
    }
    
    private func pageIndicatorPill(index: Int, label: String) -> some View {
        let isSelected = pager.currentPage == index
        return Button {
            pager.selectPage(index)
        } label: {
            HStack(spacing: 4) {
                Capsule()
                    .fill(isSelected ? Self.downloadColor : Color.white.opacity(0.28))
                    .frame(width: isSelected ? 14 : 5, height: 4)
                Text(label)
                    .font(.system(size: 7.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .white.opacity(0.88) : .white.opacity(0.4))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    
    // MARK: - Page 1: Live Throughput + 60s Chart + Fast.com-Style Speed Test
    
    private var pageOneLiveAndSpeedTest: some View {
        HStack(spacing: 8) {
            liveBandwidthCard
                .frame(width: 148)
            
            bandwidthChartCard
                .frame(maxWidth: .infinity)
            
            speedTestCard
                .frame(width: 168)
        }
    }
    
    // MARK: - Page 2: Active Network Processes (2x4 Grid) + Connection & IP Info
    
    private var pageTwoProcessesAndInfo: some View {
        HStack(spacing: 8) {
            networkProcessesGridCard
                .frame(maxWidth: .infinity)
            
            connectionDetailsCard
                .frame(width: 192)
        }
    }
    
    // MARK: - Page 1 Left: Live Download / Upload Throughput Card
    
    private var liveBandwidthCard: some View {
        let connTitle = connectionShortLabel()
        let iconName = connectionIconName()
        let rssi = store.usage.wifiDetails.RSSI
        
        return VStack(spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: iconName)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(store.usage.status ? Self.downloadColor : .gray)
                Text(connTitle)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 2)
                if store.isVPN {
                    Text("VPN")
                        .font(.system(size: 7.5, weight: .bold, design: .rounded))
                        .foregroundStyle(Self.goodColor)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(
                            NetVectorRoundedRect(cornerRadius: 4)
                                .fill(Self.netVectorFill(Self.goodColor, opacity: 0.2))
                        )
                } else if let rssi, rssi < 0 {
                    Text("\(rssi) dBm")
                        .font(.system(size: 8, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(rssiColor(rssi))
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            VStack(spacing: 4) {
                throughputTile(
                    arrow: "arrow.down",
                    label: "下載",
                    value: formattedRate(store.downloadBps),
                    color: Self.downloadColor
                )
                throughputTile(
                    arrow: "arrow.up",
                    label: "上傳",
                    value: formattedRate(store.uploadBps),
                    color: Self.uploadColor
                )
            }
            .padding(.horizontal, 6)
            .frame(maxHeight: .infinity, alignment: .center)
            
            HStack(spacing: 4) {
                Text("↓\(formattedCompactBytes(store.totalDownloadBytes))")
                    .foregroundStyle(Self.downloadColor.opacity(0.85))
                Text("·")
                    .foregroundStyle(.white.opacity(0.35))
                Text("↑\(formattedCompactBytes(store.totalUploadBytes))")
                    .foregroundStyle(Self.uploadColor.opacity(0.85))
                Spacer(minLength: 0)
            }
            .font(.system(size: 8, weight: .medium, design: .rounded))
            .monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(vectorCardBackground(cornerRadius: 10))
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) {
                PowerMonitor.openActivityMonitor()
            }
        }
    }
    
    private func throughputTile(arrow: String, label: String, value: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: arrow)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(color)
                .frame(width: 11)
            Text(label)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
            Spacer(minLength: 2)
            Text(value)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .background(
            NetVectorRoundedRect(cornerRadius: 6)
                .fill(Self.netVectorFill(.white, opacity: 0.06))
        )
    }
    
    // MARK: - Page 1 Middle: 60s Auto-Scaling Throughput Line Chart
    
    private var bandwidthChartCard: some View {
        let samples = store.history
        let peakDl = samples.map(\.downloadBps).max() ?? 0
        let peakUl = samples.map(\.uploadBps).max() ?? 0
        let scaleCeiling = computeAutoScaleCeiling(max(peakDl, peakUl))
        let inspected: NetworkDetailStore.Sample? = {
            guard let idx = hoveredChartIndex, samples.indices.contains(idx) else { return nil }
            return samples[idx]
        }()
        
        return VStack(spacing: 3) {
            HStack(spacing: 6) {
                Text("流量趨勢")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                if let s = inspected {
                    Text("↓\(formattedCompactRate(s.downloadBps)) · ↑\(formattedCompactRate(s.uploadBps))")
                        .font(.system(size: 8, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                } else {
                    HStack(spacing: 6) {
                        legendDot(color: Self.downloadColor, text: "下載")
                        legendDot(color: Self.uploadColor, text: "上傳")
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            NetLineChart(
                samples: samples,
                maxPoints: NetworkDetailStore.maxHistoryCount,
                ceilingBps: scaleCeiling,
                ceilingLabel: formattedCompactRate(scaleCeiling),
                hoveredIndex: $hoveredChartIndex
            )
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            
            HStack {
                Text("\(NetworkDetailStore.maxHistoryCount)s 前")
                Spacer()
                Text("峰 ↓\(formattedCompactRate(peakDl)) · ↑\(formattedCompactRate(peakUl))")
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer()
                Text("現在")
            }
            .font(.system(size: 7.5))
            .foregroundStyle(.white.opacity(0.45))
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(vectorCardBackground(cornerRadius: 10))
    }
    
    private func legendDot(color: Color, text: String) -> some View {
        HStack(spacing: 3) {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
            Text(text)
                .font(.system(size: 8))
                .foregroundStyle(.white.opacity(0.65))
        }
    }
    
    // MARK: - Page 1 Right: Fast.com-Style Live Speed Test Card
    
    private var speedTestCard: some View {
        let isRunning = speedTester.phase.isRunning
        let isUploading = (speedTester.phase == .upload)
        let heroAccent: Color = {
            switch speedTester.phase {
            case .upload: return Self.uploadColor
            case .download: return Self.downloadColor
            case .completed: return Self.goodColor
            case .failed: return .orange
            default: return .white.opacity(0.85)
            }
        }()
        
        return VStack(spacing: 4) {
            HStack {
                Text("網速測試")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer()
                Text(speedTester.phase.badgeText)
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(isRunning ? heroAccent : .white.opacity(0.55))
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            // Big Fast.com-style live ticking Mbps display
            VStack(spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    if case .failed(let msg) = speedTester.phase {
                        Text(msg)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.orange)
                    } else {
                        Text(formattedHeroMbps(speedTester.liveDisplayMbps, phase: speedTester.phase))
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(heroAccent)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Text("Mbps")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    Spacer(minLength: 2)
                    if isRunning {
                        Image(systemName: isUploading ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(heroAccent)
                    }
                }
                
                // Live test progress bar
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        NetVectorRoundedRect(cornerRadius: 2)
                            .fill(Self.netVectorFill(.white, opacity: 0.09))
                        NetVectorRoundedRect(cornerRadius: 2)
                            .fill(
                                LinearGradient(
                                    colors: [Self.downloadColor, isUploading ? Self.uploadColor : Self.goodColor],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(speedTester.progress > 0.01 ? 4 : 0, geo.size.width * min(max(speedTester.progress, 0), 1)))
                            .animation(.linear(duration: 0.12), value: speedTester.progress)
                    }
                }
                .frame(height: 3.5)
            }
            .padding(.horizontal, 8)
            
            // Compact summary: Download / Upload / Ping
            HStack(spacing: 4) {
                miniSpeedStat(prefix: "↓", value: formattedMiniMbps(speedTester.downloadMbps), color: Self.downloadColor)
                miniSpeedStat(prefix: "↑", value: formattedMiniMbps(speedTester.uploadMbps), color: Self.uploadColor)
                miniSpeedStat(prefix: "", value: formattedPing(speedTester.pingMs), color: .white.opacity(0.85))
            }
            .padding(.horizontal, 7)
            
            Spacer(minLength: 0)
            
            // Start / Stop Speed Test button
            Button {
                speedTester.toggleTest()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isRunning ? "stop.fill" : "speedometer")
                        .font(.system(size: 9, weight: .bold))
                    Text(isRunning ? "停止測速" : (speedTester.downloadMbps != nil ? "重新測速" : "開始測速"))
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 22)
                .background(
                    NetVectorRoundedRect(cornerRadius: 6)
                        .fill(
                            isRunning
                                ? Self.netVectorFill(.red, opacity: 0.42)
                                : LinearGradient(
                                    colors: [Self.downloadColor.opacity(0.55), Color(red: 0.30, green: 0.55, blue: 1.0).opacity(0.55)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                        )
                )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 7)
            .padding(.bottom, 5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(vectorCardBackground(cornerRadius: 10))
    }
    
    private func miniSpeedStat(prefix: String, value: String, color: Color) -> some View {
        HStack(spacing: 1.5) {
            if !prefix.isEmpty {
                Text(prefix)
                    .foregroundStyle(color)
                    .fontWeight(.bold)
            }
            Text(value)
                .foregroundStyle(.white.opacity(0.88))
        }
        .font(.system(size: 8.5, weight: .semibold, design: .rounded))
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2.5)
        .background(
            NetVectorRoundedRect(cornerRadius: 4)
                .fill(Self.netVectorFill(.white, opacity: 0.05))
        )
    }
    
    // MARK: - Page 2 Left: Active Network Processes (2x4 Grid, Zero Scrolling)
    
    private var networkProcessesGridCard: some View {
        let leftCol = Array(store.topProcesses.prefix(4))
        let rightCol = Array(store.topProcesses.dropFirst(4).prefix(4))
        let maxBps = max(1024.0, store.topProcesses.map(\.totalBps).max() ?? 1024.0)
        
        return VStack(spacing: 4) {
            HStack {
                Button {
                    pager.selectPage(0)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.65))
                        .frame(width: 16, height: 15)
                        .background(
                            NetVectorRoundedRect(cornerRadius: 4)
                                .fill(Self.netVectorFill(.white, opacity: 0.08))
                        )
                }
                .buttonStyle(.plain)
                
                Text("高流量程式")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                
                Spacer()
                
                if let banner = feedbackBanner {
                    Text(banner)
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(Self.goodColor)
                } else {
                    Text("即時速率 · 右鍵操作")
                        .font(.system(size: 8))
                        .foregroundStyle(.white.opacity(0.48))
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            if store.topProcesses.isEmpty {
                Spacer()
                Text("讀取網路程序中…")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
            } else {
                HStack(alignment: .top, spacing: 6) {
                    VStack(spacing: 3) {
                        ForEach(leftCol) { proc in
                            networkProcessRow(proc, maxBps: maxBps)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    
                    VStack(spacing: 3) {
                        ForEach(rightCol) { proc in
                            networkProcessRow(proc, maxBps: maxBps)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 7)
                .padding(.bottom, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(vectorCardBackground(cornerRadius: 10))
    }
    
    private func networkProcessRow(_ proc: NetworkDetailStore.ProcessItem, maxBps: Double) -> some View {
        let ratio = min(max(proc.totalBps / maxBps, 0), 1)
        let isUploadDominant = proc.uploadBps > proc.downloadBps
        let accent = isUploadDominant ? Self.uploadColor : Self.downloadColor
        let isHovered = hoveredProcessPID == proc.pid
        let rateLabel: String = {
            if proc.totalBps < 1 { return "0 B/s" }
            return (isUploadDominant ? "↑" : "↓") + formattedCompactRate(max(proc.downloadBps, proc.uploadBps))
        }()
        
        return ZStack(alignment: .leading) {
            GeometryReader { geo in
                NetVectorRoundedRect(cornerRadius: 4)
                    .fill(Self.netVectorFill(accent, opacity: isHovered ? 0.30 : 0.20))
                    .frame(width: proc.totalBps > 0 ? max(3, geo.size.width * ratio) : 0)
            }
            
            HStack(spacing: 5) {
                Image(nsImage: proc.icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 13, height: 13)
                
                Text(proc.name)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)
                
                Spacer(minLength: 4)
                
                Text(rateLabel)
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(proc.totalBps > 0 ? accent : .white.opacity(0.45))
                    .lineLimit(1)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
        }
        .frame(height: 20.5)
        .background(
            NetVectorRoundedRect(cornerRadius: 4)
                .fill(Self.netVectorFill(.white, opacity: isHovered ? 0.12 : 0.05))
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredProcessPID = proc.pid
            } else if hoveredProcessPID == proc.pid {
                hoveredProcessPID = nil
            }
        }
        .help("\(proc.name) (PID: \(proc.pid)) · ↓\(formattedRate(proc.downloadBps)) ↑\(formattedRate(proc.uploadBps)) · 右鍵操作")
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) {
                PowerMonitor.openActivityMonitor()
            }
        }
        .contextMenu {
            Button {
                revealProcessInFinder(proc)
            } label: {
                Label("在 Finder 中顯示", systemImage: "folder")
            }
            .disabled(proc.revealURL == nil)
            
            Button {
                copyText("\(proc.pid)", banner: "已複製 PID")
            } label: {
                Label("複製 PID (\(proc.pid))", systemImage: "doc.on.doc")
            }
            
            Button {
                PowerMonitor.openActivityMonitor()
            } label: {
                Label("開啟活動監視器", systemImage: "waveform.path.ecg")
            }
            
            Divider()
            
            Button(role: .destructive) {
                confirmAndForceQuit(proc)
            } label: {
                Label("強制結束「\(proc.name)」…", systemImage: "xmark.octagon")
            }
            .disabled(!proc.canForceQuit)
        }
    }
    
    // MARK: - Page 2 Right: Connection & IP Details Card
    
    private var connectionDetailsCard: some View {
        let iface = store.usage.interface
        let wifi = store.usage.wifiDetails
        let localIP = store.usage.laddr.v4 ?? store.usage.laddr.v6 ?? "--"
        let publicIP = store.usage.raddr.v4 ?? store.usage.raddr.v6
        let country = store.usage.raddr.countryCode
        
        let networkName: String = {
            if let ssid = wifi.ssid, !ssid.isEmpty { return ssid }
            if let disp = iface?.displayName, !disp.isEmpty { return disp }
            return connectionShortLabel()
        }()
        
        let signalOrLink: String = {
            if let rate = wifi.transmitRate, rate > 0 {
                let rateStr = String(format: "%.0f Mbps", rate)
                if let rssi = wifi.RSSI, rssi < 0 {
                    return "\(rssi) dBm · \(rateStr)"
                }
                return rateStr
            }
            if let band = wifi.channelBand, let width = wifi.channelWidth {
                return "\(band) · \(width)"
            }
            return iface?.address.isEmpty == false ? (iface?.address ?? "--") : "--"
        }()
        
        let channelSummary: String = {
            var parts: [String] = []
            if let std = wifi.standard, !std.isEmpty, std != "none", std != "unknown" {
                parts.append(shortWiFiStandard(std))
            }
            if let band = wifi.channelBand, !band.isEmpty, band != "unknown" {
                parts.append(band)
            }
            if let width = wifi.channelWidth, !width.isEmpty, width != "unknown" {
                parts.append(width)
            }
            if !parts.isEmpty { return parts.joined(separator: " · ") }
            return iface?.BSDName ?? "--"
        }()
        
        return VStack(spacing: 4.5) {
            HStack {
                Text("連線詳情")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer()
                Text(iface?.BSDName.isEmpty == false ? (iface?.BSDName ?? "") : "--")
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Self.downloadColor)
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            
            VStack(spacing: 4) {
                compactInfoRow(dot: Self.downloadColor, title: "網路", value: networkName, valueColor: .white)
                compactInfoRow(dot: Self.goodColor, title: "規格", value: channelSummary, valueColor: .white.opacity(0.88))
                compactInfoRow(dot: .white.opacity(0.45), title: "連線", value: signalOrLink, valueColor: .white.opacity(0.85))
                
                // Local IP (click to copy)
                Button {
                    if localIP != "--" { copyText(localIP, banner: "已複製內網 IP") }
                } label: {
                    compactInfoRow(dot: .blue.opacity(0.85), title: "內網 IP", value: localIP, valueColor: .white.opacity(0.92))
                }
                .buttonStyle(.plain)
                .help("點擊複製內網 IP")
                
                // Public IP (masked by default; click to reveal, click again to copy)
                HStack(spacing: 4) {
                    Circle().fill(.orange.opacity(0.85)).frame(width: 5, height: 5)
                    Text("公網 IP")
                        .font(.system(size: 8.5))
                        .foregroundStyle(.white.opacity(0.65))
                    Spacer(minLength: 2)
                    Button {
                        if showPublicIP, let ip = publicIP {
                            copyText(ip, banner: "已複製公網 IP")
                        } else {
                            showPublicIP = true
                            if publicIP == nil { store.refreshPublicIP() }
                        }
                    } label: {
                        let displayText: String = {
                            if !showPublicIP { return "點擊顯示" }
                            guard let ip = publicIP else { return "讀取中…" }
                            if let cc = country, !cc.isEmpty { return "\(ip) \(cc)" }
                            return ip
                        }()
                        Text(displayText)
                            .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(showPublicIP ? .orange : .white.opacity(0.55))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .buttonStyle(.plain)
                    
                    Button {
                        showPublicIP = true
                        store.refreshPublicIP()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 7.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .buttonStyle(.plain)
                    .help("重新取得公網 IP")
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(vectorCardBackground(cornerRadius: 10))
    }
    
    private func compactInfoRow(dot: Color?, title: String, value: String, valueColor: Color) -> some View {
        HStack(spacing: 4) {
            if let dot {
                Circle()
                    .fill(dot)
                    .frame(width: 5, height: 5)
            }
            Text(title)
                .font(.system(size: 8.5))
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 9, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
    
    // MARK: - Actions
    
    private func copyText(_ text: String, banner: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        
        feedbackWorkItem?.cancel()
        withAnimation(.easeInOut(duration: 0.15)) {
            feedbackBanner = banner
        }
        let work = DispatchWorkItem {
            withAnimation(.easeInOut(duration: 0.2)) {
                feedbackBanner = nil
            }
        }
        feedbackWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }
    
    private func revealProcessInFinder(_ proc: NetworkDetailStore.ProcessItem) {
        guard let url = proc.revealURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    
    private func confirmAndForceQuit(_ proc: NetworkDetailStore.ProcessItem) {
        guard proc.canForceQuit else { return }
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.icon = proc.icon
            alert.messageText = "強制結束「\(proc.name)」？"
            alert.informativeText = "PID: \(proc.pid)\n強制結束程式可能會導致尚未儲存的資料遺失。"
            
            let cancelBtn = alert.addButton(withTitle: "取消")
            cancelBtn.keyEquivalent = "\u{1b}"
            let forceBtn = alert.addButton(withTitle: "強制結束")
            forceBtn.hasDestructiveAction = true
            
            alert.window.level = NSWindow.Level(rawValue: 205)
            NSApp.activate(ignoringOtherApps: true)
            
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            self.executeForceQuit(proc)
        }
    }
    
    private func executeForceQuit(_ proc: NetworkDetailStore.ProcessItem) {
        var terminated = false
        if let app = NSRunningApplication(processIdentifier: pid_t(proc.pid)) {
            terminated = app.forceTerminate()
        }
        if !terminated {
            let res = Darwin.kill(pid_t(proc.pid), SIGKILL)
            if res == 0 || errno == ESRCH {
                terminated = true
            } else if errno == EPERM {
                let errAlert = NSAlert()
                errAlert.alertStyle = .informational
                errAlert.icon = proc.icon
                errAlert.messageText = "無法強制結束「\(proc.name)」"
                errAlert.informativeText = "此行程（PID: \(proc.pid)）需要系統管理員權限，請改用「活動監視器」處理。"
                errAlert.addButton(withTitle: "好")
                errAlert.addButton(withTitle: "開啟活動監視器")
                errAlert.window.level = NSWindow.Level(rawValue: 205)
                NSApp.activate(ignoringOtherApps: true)
                if errAlert.runModal() == .alertSecondButtonReturn {
                    PowerMonitor.openActivityMonitor()
                }
                return
            }
        }
        if terminated {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                store.refreshProcessesNow()
            }
        }
    }
    
    // MARK: - Formatting Helpers
    
    private func connectionIconName() -> String {
        switch store.usage.connectionType {
        case .wifi: return "wifi"
        case .ethernet: return "cable.connector"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        default: return "network"
        }
    }
    
    private func connectionShortLabel() -> String {
        switch store.usage.connectionType {
        case .wifi:
            if let std = store.usage.wifiDetails.standard, !std.isEmpty, std != "none", std != "unknown" {
                return shortWiFiStandard(std)
            }
            return "Wi-Fi"
        case .ethernet:
            return "乙太網路"
        case .bluetooth:
            return "藍牙網路"
        default:
            return store.usage.status ? "已連線" : "未連線"
        }
    }
    
    private func shortWiFiStandard(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("be") { return "Wi-Fi 7" }
        if lower.contains("ax") { return "Wi-Fi 6" }
        if lower.contains("ac") { return "Wi-Fi 5" }
        if lower.contains("11n") { return "Wi-Fi 4" }
        return raw
    }
    
    private func rssiColor(_ rssi: Int) -> Color {
        if rssi >= -60 { return Self.goodColor }
        if rssi >= -75 { return .orange }
        return .red
    }
    
    private func formattedRate(_ bps: Double) -> String {
        guard bps.isFinite && bps >= 0 else { return "0 B/s" }
        if bps >= 1_000_000_000 { return String(format: "%.2f GB/s", bps / 1_000_000_000) }
        if bps >= 1_000_000 { return String(format: "%.2f MB/s", bps / 1_000_000) }
        if bps >= 1_000 { return String(format: "%.1f KB/s", bps / 1_000) }
        return String(format: "%.0f B/s", bps)
    }
    
    private func formattedCompactRate(_ bps: Double) -> String {
        guard bps.isFinite && bps >= 0 else { return "0B" }
        if bps >= 1_000_000_000 { return String(format: "%.1fG", bps / 1_000_000_000) }
        if bps >= 1_000_000 {
            let mb = bps / 1_000_000
            return mb >= 10 ? String(format: "%.0fM", mb) : String(format: "%.1fM", mb)
        }
        if bps >= 1_000 {
            let kb = bps / 1_000
            return kb >= 10 ? String(format: "%.0fK", kb) : String(format: "%.1fK", kb)
        }
        return String(format: "%.0fB", bps)
    }
    
    private func formattedCompactBytes(_ bytes: Int64) -> String {
        let b = Double(max(0, bytes))
        if b >= 1_073_741_824 { return String(format: "%.1fG", b / 1_073_741_824) }
        if b >= 1_048_576 { return String(format: "%.0fM", b / 1_048_576) }
        if b >= 1_024 { return String(format: "%.0fK", b / 1_024) }
        return String(format: "%.0fB", b)
    }
    
    private func formattedHeroMbps(_ mbps: Double, phase: NetworkSpeedTester.Phase) -> String {
        if phase == .idle && mbps <= 0 { return "--" }
        if phase == .ping && mbps <= 0 { return "…" }
        if mbps >= 100 { return String(format: "%.0f", mbps) }
        if mbps >= 10 { return String(format: "%.1f", mbps) }
        return String(format: "%.2f", mbps)
    }
    
    private func formattedMiniMbps(_ mbps: Double?) -> String {
        guard let mbps, mbps > 0 else { return "--" }
        if mbps >= 100 { return String(format: "%.0fM", mbps) }
        return String(format: "%.1fM", mbps)
    }
    
    private func formattedPing(_ ms: Double?) -> String {
        guard let ms, ms > 0 else { return "-- ms" }
        return String(format: "%.0f ms", ms)
    }
    
    private func computeAutoScaleCeiling(_ peakBps: Double) -> Double {
        let steps: [Double] = [
            100_000,        // 100 KB/s
            500_000,        // 500 KB/s
            1_000_000,      // 1 MB/s
            5_000_000,      // 5 MB/s
            10_000_000,     // 10 MB/s
            25_000_000,     // 25 MB/s
            50_000_000,     // 50 MB/s
            100_000_000,    // 100 MB/s
            250_000_000,    // 250 MB/s
            500_000_000,    // 500 MB/s
            1_000_000_000   // 1 GB/s
        ]
        let target = peakBps * 1.15
        for step in steps where target <= step {
            return step
        }
        return max(1_000_000_000, target)
    }
    
    private func vectorCardBackground(cornerRadius: CGFloat) -> some View {
        NetVectorRoundedRect(cornerRadius: cornerRadius)
            .fill(Self.netVectorFill(.gray, opacity: 0.20))
    }
    
    private static func netVectorFill(_ color: Color, opacity: Double) -> LinearGradient {
        let top = min(1.0, opacity * 1.02)
        let bottom = max(0.0, opacity * 0.98)
        return LinearGradient(
            colors: [color.opacity(top), color.opacity(bottom)],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

// MARK: - Pure Vector Shapes & Auto-Scaling Throughput Line Chart

private struct NetVectorRoundedRect: Shape {
    let cornerRadius: CGFloat
    
    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, min(rect.width, rect.height) * 0.5)
        return Path(roundedRect: rect, cornerRadius: r, style: .continuous)
    }
}

private enum NetChartSeries: Sendable {
    case download
    case upload
    
    func value(in sample: NetworkDetailStore.Sample) -> Double {
        switch self {
        case .download: return sample.downloadBps
        case .upload: return sample.uploadBps
        }
    }
}

private struct NetLineChart: View {
    let samples: [NetworkDetailStore.Sample]
    let maxPoints: Int
    let ceilingBps: Double
    let ceilingLabel: String
    @Binding var hoveredIndex: Int?
    
    private let dlColor = Color(red: 0.24, green: 0.78, blue: 1.0)
    private let ulColor = Color(red: 1.0, green: 0.44, blue: 0.48)
    
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let stepX = w / CGFloat(max(1, maxPoints - 1))
            let startOffset = maxPoints - samples.count
            let ceiling = max(1, ceilingBps)
            
            ZStack(alignment: .topLeading) {
                Path { path in
                    for level in [0.0, 0.5, 1.0] {
                        let y = h * (1.0 - level)
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: w, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 0.6, dash: [3, 3]))
                
                if !samples.isEmpty, w > 1, h > 1 {
                    NetSeriesAreaPath(samples: samples, maxPoints: maxPoints, ceiling: ceiling, series: .download)
                        .fill(
                            LinearGradient(
                                colors: [dlColor.opacity(0.32), dlColor.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    NetSeriesLinePath(samples: samples, maxPoints: maxPoints, ceiling: ceiling, series: .download)
                        .stroke(dlColor, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    
                    NetSeriesAreaPath(samples: samples, maxPoints: maxPoints, ceiling: ceiling, series: .upload)
                        .fill(
                            LinearGradient(
                                colors: [ulColor.opacity(0.26), ulColor.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    NetSeriesLinePath(samples: samples, maxPoints: maxPoints, ceiling: ceiling, series: .upload)
                        .stroke(ulColor.opacity(0.9), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                    
                    if let latest = samples.last {
                        let lastX = CGFloat(startOffset + samples.count - 1) * stepX
                        let lastY = h * (1.0 - CGFloat(min(max(latest.downloadBps / ceiling, 0), 1)))
                        Circle()
                            .fill(dlColor.opacity(0.35))
                            .frame(width: 8, height: 8)
                            .position(x: lastX, y: lastY)
                        Circle()
                            .fill(Color.white)
                            .frame(width: 4, height: 4)
                            .position(x: lastX, y: lastY)
                    }
                    
                    if let idx = hoveredIndex, samples.indices.contains(idx) {
                        let x = CGFloat(startOffset + idx) * stepX
                        let y = h * (1.0 - CGFloat(min(max(samples[idx].downloadBps / ceiling, 0), 1)))
                        Rectangle()
                            .fill(Color.white.opacity(0.35))
                            .frame(width: 0.8, height: h)
                            .position(x: x, y: h * 0.5)
                        Circle()
                            .fill(Color.white)
                            .frame(width: 5, height: 5)
                            .position(x: x, y: y)
                    }
                }
                
                Text(ceilingLabel)
                    .font(.system(size: 7, design: .rounded))
                    .foregroundStyle(.white.opacity(0.4))
                    .offset(x: 2, y: 0)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    guard !samples.isEmpty, w > 0 else {
                        hoveredIndex = nil
                        return
                    }
                    let slot = Int((location.x / stepX).rounded())
                    let idx = slot - startOffset
                    if samples.indices.contains(idx) {
                        if hoveredIndex != idx { hoveredIndex = idx }
                    } else {
                        hoveredIndex = nil
                    }
                case .ended:
                    hoveredIndex = nil
                }
            }
        }
    }
}

private struct NetSeriesLinePath: Shape {
    let samples: [NetworkDetailStore.Sample]
    let maxPoints: Int
    let ceiling: Double
    let series: NetChartSeries
    
    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard !samples.isEmpty, rect.width > 1, rect.height > 1 else { return path }
        let stepX = rect.width / CGFloat(max(1, maxPoints - 1))
        let startOffset = maxPoints - samples.count
        for (i, s) in samples.enumerated() {
            let x = CGFloat(startOffset + i) * stepX
            let v = min(max(series.value(in: s) / ceiling, 0), 1)
            let y = rect.height * (1.0 - CGFloat(v))
            if i == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        return path
    }
}

private struct NetSeriesAreaPath: Shape {
    let samples: [NetworkDetailStore.Sample]
    let maxPoints: Int
    let ceiling: Double
    let series: NetChartSeries
    
    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard !samples.isEmpty, rect.width > 1, rect.height > 1 else { return path }
        let stepX = rect.width / CGFloat(max(1, maxPoints - 1))
        let startOffset = maxPoints - samples.count
        for (i, s) in samples.enumerated() {
            let x = CGFloat(startOffset + i) * stepX
            let v = min(max(series.value(in: s) / ceiling, 0), 1)
            let y = rect.height * (1.0 - CGFloat(v))
            if i == 0 {
                path.move(to: CGPoint(x: x, y: rect.height))
                path.addLine(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        let lastX = CGFloat(startOffset + samples.count - 1) * stepX
        path.addLine(to: CGPoint(x: lastX, y: rect.height))
        path.closeSubpath()
        return path
    }
}
