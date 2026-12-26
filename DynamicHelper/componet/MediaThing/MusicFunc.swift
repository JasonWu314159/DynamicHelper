//
//  MusicFunc.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 4/22/25.
//

import Foundation
import SwiftUI
import AppKit
import ImageIO


var MusicInfo:(TrackName:String,ArtistAndAlbumName:String,artwork: NSImage?,currentTime:Double,totalTime:Double,progress:Double, isPlay:Bool) = ("","",nil,0,0,0,false)

struct MediaInfo{
    var TrackName: String = ""
    var Artist: String = ""
    var Album: String = ""
    var currentTime: Double = 0
    var totalTime: Double = 0 
    var progress: Double = 0
    var bundleID: String = ""
    var artwork: NSImage? = nil
    var isPlaying: Bool = true
    
    init(
        TrackName: String = "",
        Artist: String = "",
        Album: String = "",
        currentTime: Double = 0,
        totalTime: Double = 0,
        progress: Double = 0,
        bundleID: String = "",
        artwork: NSImage? = nil,
        isPlaying: Bool = false
    ) {
        self.TrackName = TrackName
        self.Artist = Artist
        self.Album = Album
        self.currentTime = currentTime
        self.totalTime = totalTime
        self.progress = progress
        self.bundleID = bundleID
        self.artwork = artwork
        self.isPlaying = isPlaying
    }
    
}

struct MusicSnapshot {
    let isPlaying: Bool
    let trackName: String
    let artistName: String
    let albumName: String
    let duration: Double
    let position: Double
    
    var artistAndAlbumName: String {
        if artistName.isEmpty || albumName.isEmpty {
            return "\(artistName)\(albumName)"
        }
        return "\(artistName) - \(albumName)"
    }
    
    var trackKey: String {
        "\(trackName)\u{0}\(artistName)\u{0}\(albumName)"
    }
}

// MARK: - Serialized AppleScript Executor (zero subprocess spawning, pre-compiled scripts)

final class MusicScriptEngine {
    static let shared = MusicScriptEngine()
    
    let queue = DispatchQueue(label: "com.jason.DynamicHelper.MusicScriptQueue", qos: .userInitiated)
    
    private var snapshotScript: NSAppleScript?
    private var isPlayingScript: NSAppleScript?
    private var artworkScript: NSAppleScript?
    private var nextTrackScript: NSAppleScript?
    private var previousTrackScript: NSAppleScript?
    private var restartTrackScript: NSAppleScript?
    private var openMusicScript: NSAppleScript?
    
    private var lastPreviousPressTime: TimeInterval = 0
    private var cachedArtworkKey: String = ""
    private var cachedArtwork: NSImage?
    
    private init() {}
    
    static func isMusicAppRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty
    }
    
    private func compiledScript(_ storage: inout NSAppleScript?, source: String) -> NSAppleScript? {
        if let existing = storage {
            return existing
        }
        guard let script = NSAppleScript(source: source) else { return nil }
        var error: NSDictionary?
        script.compileAndReturnError(&error)
        if error != nil {
            return nil
        }
        storage = script
        return script
    }
    
    /// Executes a single batched AppleScript call to fetch playback state, metadata, duration, and position.
    func fetchSnapshotSync() -> MusicSnapshot? {
        guard Self.isMusicAppRunning() else {
            return MusicSnapshot(isPlaying: false, trackName: "", artistName: "", albumName: "", duration: 0, position: 0)
        }
        
        let source = """
        tell application "Music"
            if it is running and player state is playing then
                try
                    set t to current track
                    return {true, name of t, artist of t, album of t, duration of t, player position}
                on error
                    return {true, "", "", "", 0, 0}
                end try
            else
                return {false, "", "", "", 0, 0}
            end if
        end tell
        """
        
        guard let script = compiledScript(&snapshotScript, source: source) else { return nil }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if error != nil { return nil }
        guard result.numberOfItems >= 6 else { return nil }
        
        let playing = result.atIndex(1)?.booleanValue ?? false
        let track = (result.atIndex(2)?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = (result.atIndex(3)?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let album = (result.atIndex(4)?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let duration = Self.extractDouble(from: result.atIndex(5)) ?? 0
        let position = Self.extractDouble(from: result.atIndex(6)) ?? 0
        
        return MusicSnapshot(
            isPlaying: playing,
            trackName: track,
            artistName: artist,
            albumName: album,
            duration: max(0, duration),
            position: max(0, position)
        )
    }
    
    func isPlayingSync() -> Bool? {
        guard Self.isMusicAppRunning() else { return false }
        let source = """
        tell application "Music"
            if it is running then
                return player state is playing
            else
                return false
            end if
        end tell
        """
        guard let script = compiledScript(&isPlayingScript, source: source) else { return nil }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if error != nil { return nil }
        return result.booleanValue
    }
    
    /// Loads artwork directly in memory (with temp-file fallback only if needed) and downsamples to display size.
    func fetchArtworkSync(forTrackKey key: String) -> NSImage? {
        if !key.isEmpty && key == cachedArtworkKey, let cached = cachedArtwork {
            return cached
        }
        guard Self.isMusicAppRunning() else { return nil }
        
        let source = """
        tell application "Music"
            if it is running and player state is playing then
                try
                    return raw data of artwork 1 of current track
                on error
                    try
                        return data of artwork 1 of current track
                    on error
                        return missing value
                    end try
                end try
            end if
        end tell
        """
        
        var image: NSImage? = nil
        if let script = compiledScript(&artworkScript, source: source) {
            var error: NSDictionary?
            let descriptor = script.executeAndReturnError(&error)
            if error == nil {
                let rawData = descriptor.data
                if !rawData.isEmpty {
                    image = Self.downsampledImage(from: rawData, maxPixelSize: 256) ?? NSImage(data: rawData)
                }
            }
        }
        
        if image == nil {
            image = Self.loadArtworkViaTempFallback()
        }
        
        if !key.isEmpty, let image {
            cachedArtworkKey = key
            cachedArtwork = image
        }
        return image
    }
    
    func setPlaybackPositionSync(_ seconds: Double) {
        guard Self.isMusicAppRunning() else { return }
        let script = """
        tell application "Music"
            if it is running and player state is playing then
                set player position to \(seconds)
            end if
        end tell
        """
        var error: NSDictionary?
        _ = NSAppleScript(source: script)?.executeAndReturnError(&error)
    }
    
    func togglePlayPauseSync(_ isPlay: Bool? = nil) {
        let action = isPlay == nil ? "playpause" : (isPlay! ? "play" : "pause")
        let script = """
        tell application "Music"
            if it is not running then
                launch
                activate
            end if
            \(action)
        end tell
        """
        var error: NSDictionary?
        _ = NSAppleScript(source: script)?.executeAndReturnError(&error)
    }
    
    func nextTrackSync() {
        let playing = isPlayingSync()
        if playing == false || playing == nil {
            togglePlayPauseSync(true)
        }
        if let script = compiledScript(&nextTrackScript, source: "tell application \"Music\" to next track") {
            _ = script.executeAndReturnError(nil)
        }
    }
    
    func previousTrackSync(_ nowPlayingTime: Double = 0) {
        let playing = isPlayingSync()
        if playing == false || playing == nil {
            togglePlayPauseSync(true)
        }
        let currentTimestamp = Date().timeIntervalSince1970
        let shouldRestart = (currentTimestamp - lastPreviousPressTime > 2) && (nowPlayingTime > 5)
        lastPreviousPressTime = currentTimestamp
        
        if shouldRestart {
            if let script = compiledScript(&restartTrackScript, source: "tell application \"Music\" to set player position to 0") {
                _ = script.executeAndReturnError(nil)
            }
        } else {
            if let script = compiledScript(&previousTrackScript, source: "tell application \"Music\" to previous track") {
                _ = script.executeAndReturnError(nil)
            }
        }
    }
    
    func openMusicSync() {
        let source = """
        tell application "Music"
            if it is not running then
                launch
            end if
            activate
        end tell
        """
        if let script = compiledScript(&openMusicScript, source: source) {
            _ = script.executeAndReturnError(nil)
        }
    }
    
    private static func extractDouble(from descriptor: NSAppleEventDescriptor?) -> Double? {
        guard let descriptor else { return nil }
        if let coerced = descriptor.coerce(toDescriptorType: typeIEEE64BitFloatingPoint) {
            return coerced.doubleValue
        }
        return descriptor.doubleValue
    }
    
    private static func downsampledImage(from data: Data, maxPixelSize: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let scale: CGFloat = 2.0
        return NSImage(
            cgImage: cgImage,
            size: NSSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
        )
    }
    
    private static func loadArtworkViaTempFallback() -> NSImage? {
        let imagePath = "/tmp/music_artwork.jpg"
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: imagePath) {
            try? fileManager.removeItem(atPath: imagePath)
        }
        let script = """
        tell application "Music"
            if it is running and player state is playing then
                set albumArt to data of artwork 1 of current track
                set filePath to (POSIX file "/tmp/music_artwork.jpg")
                set outFile to open for access filePath with write permission
                try
                    set eof outFile to 0
                    write albumArt to outFile
                    close access outFile
                on error errMsg
                    try
                        close access outFile
                    end try
                    error errMsg
                end try
            end if
        end tell
        """
        var error: NSDictionary?
        _ = NSAppleScript(source: script)?.executeAndReturnError(&error)
        guard error == nil, let data = try? Data(contentsOf: URL(fileURLWithPath: imagePath)) else {
            return nil
        }
        try? fileManager.removeItem(atPath: imagePath)
        return downsampledImage(from: data, maxPixelSize: 256) ?? NSImage(data: data)
    }
}

// MARK: - Event-Driven Music Playback Monitor

final class MusicPlaybackMonitor: ObservableObject {
    static let shared = MusicPlaybackMonitor()
    
    @Published private(set) var trackName: String = MusicInfo.TrackName
    @Published private(set) var artistAndAlbumName: String = MusicInfo.ArtistAndAlbumName
    @Published private(set) var artwork: NSImage? = MusicInfo.artwork
    @Published private(set) var currentTime: Double = MusicInfo.currentTime
    @Published private(set) var totalTime: Double = MusicInfo.totalTime
    @Published private(set) var progress: Double = MusicInfo.progress
    @Published private(set) var isPlaying: Bool = MusicInfo.isPlay
    
    private var activeConsumers: Int = 0
    private var syncTimer: Timer?
    private var idleFallbackTimer: Timer?
    private var collapseTitleWorkItem: DispatchWorkItem?
    private var isFetching: Bool = false
    private var lastTrackKey: String = ""
    private var isSleeping: Bool = false
    private var lastScriptSyncUptime: TimeInterval = 0
    private var lastLocalTickUptime: TimeInterval = 0
    
    private var playerInfoObserver: NSObjectProtocol?
    private var launchObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var screenSleepObserver: NSObjectProtocol?
    private var screenWakeObserver: NSObjectProtocol?
    
    private init() {
        setupObservers()
        if MusicScriptEngine.isMusicAppRunning() {
            refreshNow(forceArtwork: false)
            updateTimers()
        }
    }
    
    deinit {
        if let observer = playerInfoObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        if let observer = launchObserver { wsCenter.removeObserver(observer) }
        if let observer = terminateObserver { wsCenter.removeObserver(observer) }
        if let observer = sleepObserver { wsCenter.removeObserver(observer) }
        if let observer = wakeObserver { wsCenter.removeObserver(observer) }
        if let observer = screenSleepObserver { wsCenter.removeObserver(observer) }
        if let observer = screenWakeObserver { wsCenter.removeObserver(observer) }
        syncTimer?.invalidate()
        idleFallbackTimer?.invalidate()
        collapseTitleWorkItem?.cancel()
    }
    
    private func setupObservers() {
        playerInfoObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.Music.playerInfo"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            self?.handlePlayerInfoNotification(notification)
        }
        
        let wsCenter = NSWorkspace.shared.notificationCenter
        launchObserver = wsCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == "com.apple.Music" else { return }
            self?.updateTimers()
            self?.refreshNow(forceArtwork: false)
        }
        
        terminateObserver = wsCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == "com.apple.Music" else { return }
            self?.handleMusicAppTerminated()
        }
        
        sleepObserver = wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.setSleeping(true)
        }
        
        wakeObserver = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.setSleeping(false)
        }
        
        screenSleepObserver = wsCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.setSleeping(true)
        }
        
        screenWakeObserver = wsCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.setSleeping(false)
        }
    }
    
    private func setSleeping(_ sleeping: Bool) {
        guard isSleeping != sleeping else { return }
        isSleeping = sleeping
        if sleeping {
            syncTimer?.invalidate()
            syncTimer = nil
            idleFallbackTimer?.invalidate()
            idleFallbackTimer = nil
        } else {
            updateTimers()
            if MusicScriptEngine.isMusicAppRunning() {
                refreshNow(forceArtwork: false)
            }
        }
    }
    
    private func handlePlayerInfoNotification(_ notification: Notification) {
        let info = notification.userInfo ?? [:]
        if let state = info["Player State"] as? String {
            let playing = (state == "Playing")
            if isPlaying != playing {
                isPlaying = playing
                syncGlobalMusicInfo()
            }
            if playing {
                let name = (info["Name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let artist = (info["Artist"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let album = (info["Album"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let key = "\(name)\u{0}\(artist)\u{0}\(album)"
                if !name.isEmpty {
                    let center = (artist.isEmpty || album.isEmpty) ? "" : " - "
                    let combined = "\(artist)\(center)\(album)"
                    if trackName != name { trackName = name }
                    if artistAndAlbumName != combined { artistAndAlbumName = combined }
                    if let totalMs = info["Total Time"] as? Double, totalMs > 0 {
                        totalTime = totalMs / 1000.0
                    }
                    syncGlobalMusicInfo()
                    refreshNow(forceArtwork: key != lastTrackKey || artwork == nil)
                } else {
                    refreshNow(forceArtwork: false)
                }
            }
        } else {
            refreshNow(forceArtwork: false)
        }
        updateTimers()
    }
    
    private func handleMusicAppTerminated() {
        idleFallbackTimer?.invalidate()
        idleFallbackTimer = nil
        if isPlaying {
            isPlaying = false
            syncGlobalMusicInfo()
        }
        updateTimers()
    }
    
    func beginActiveMonitoring() {
        activeConsumers += 1
        refreshNow(forceArtwork: artwork == nil)
        updateTimers()
    }
    
    func endActiveMonitoring() {
        activeConsumers = max(0, activeConsumers - 1)
        updateTimers()
    }
    
    /// 音樂小窗切歌時切到 `.onMusicChanging` 顯示歌名，並在 7 秒後切回 `.onMusicPlaying` 進度條模式。
    /// 計時器保留於單例中，避免 `IslandView` 因 `.id(island.NowType)` 重建 `MusicPlaying` 時被 `onDisappear` 提前取消。
    func triggerTrackNameBanner(duration: TimeInterval = 7.0) {
        guard IslandTypeManager.hasObstructedCenter else { return }
        let now = IslandTypeManager.shared.getNowIslandType()
        guard now == .onMusicPlaying || now == .onMusicChanging else { return }
        IslandTypeManager.shared.OutsideChangeIslandType(to: .onMusicChanging)
        collapseTitleWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.collapseTitleWorkItem = nil
            if IslandTypeManager.shared.getNowIslandType() == .onMusicChanging {
                IslandTypeManager.shared.OutsideChangeIslandType(to: .onMusicPlaying)
            }
        }
        collapseTitleWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
    
    func cancelTrackNameBannerTimer() {
        collapseTitleWorkItem?.cancel()
        collapseTitleWorkItem = nil
    }
    
    private func startIdleFallbackTimerIfNeeded() {
        guard !isSleeping, idleFallbackTimer == nil, MusicScriptEngine.isMusicAppRunning() else { return }
        // DistributedNotification handles instant play/pause/track changes; fallback runs sparsely to avoid OSA churn.
        let interval: TimeInterval = isPlaying ? 5.0 : 15.0
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self, !self.isSleeping else { return }
            guard MusicScriptEngine.isMusicAppRunning() else {
                self.handleMusicAppTerminated()
                return
            }
            if self.syncTimer == nil {
                self.refreshNow(forceArtwork: false)
            }
        }
        timer.tolerance = interval * 0.2
        idleFallbackTimer = timer
    }
    
    private func updateTimers() {
        if isSleeping {
            syncTimer?.invalidate()
            syncTimer = nil
            idleFallbackTimer?.invalidate()
            idleFallbackTimer = nil
            return
        }
        
        if activeConsumers > 0 && isPlaying {
            if syncTimer == nil {
                lastLocalTickUptime = ProcessInfo.processInfo.systemUptime
                let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                    self?.handleActiveSyncTick()
                }
                timer.tolerance = 0.1
                syncTimer = timer
            }
        } else {
            syncTimer?.invalidate()
            syncTimer = nil
        }
        
        idleFallbackTimer?.invalidate()
        idleFallbackTimer = nil
        if MusicScriptEngine.isMusicAppRunning() && syncTimer == nil {
            startIdleFallbackTimerIfNeeded()
        }
    }
    
    /// Interpolates playback position smoothly every 0.5s locally and re-syncs via AppleScript every 5s (or near track end), cutting OSA calls by ~90%.
    private func handleActiveSyncTick() {
        guard !isSleeping, isPlaying else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = lastLocalTickUptime > 0 ? min(max(now - lastLocalTickUptime, 0), 2.0) : 0.5
        lastLocalTickUptime = now
        
        if totalTime > 0 {
            let nextTime = min(totalTime, currentTime + dt)
            currentTime = nextTime
            progress = min(max(nextTime / totalTime, 0), 1)
            syncGlobalMusicInfo()
        }
        
        let nearTrackEnd = totalTime > 0 && (totalTime - currentTime) <= 1.5
        if nearTrackEnd || (now - lastScriptSyncUptime) >= 5.0 {
            refreshNow(forceArtwork: false)
        }
    }
    
    func refreshNow(forceArtwork: Bool = false) {
        guard !isFetching else { return }
        if !MusicScriptEngine.isMusicAppRunning() {
            if isPlaying {
                isPlaying = false
                syncGlobalMusicInfo()
            }
            return
        }
        
        isFetching = true
        lastScriptSyncUptime = ProcessInfo.processInfo.systemUptime
        let prevTrackKey = self.lastTrackKey
        let hasArtwork = (self.artwork != nil)
        
        MusicScriptEngine.shared.queue.async { [weak self] in
            var snapshot: MusicSnapshot? = nil
            var fetchedArtwork: NSImage? = nil
            var didFetchArtwork = false
            
            autoreleasepool {
                snapshot = MusicScriptEngine.shared.fetchSnapshotSync()
                if let snap = snapshot, snap.isPlaying, !snap.trackName.isEmpty {
                    let needArtwork = forceArtwork || !hasArtwork || (snap.trackKey != prevTrackKey)
                    if needArtwork {
                        fetchedArtwork = MusicScriptEngine.shared.fetchArtworkSync(forTrackKey: snap.trackKey)
                        didFetchArtwork = true
                    }
                }
            }
            
            DispatchQueue.main.async {
                guard let self else { return }
                self.isFetching = false
                self.lastLocalTickUptime = ProcessInfo.processInfo.systemUptime
                guard let snap = snapshot else { return }
                
                if self.isPlaying != snap.isPlaying {
                    self.isPlaying = snap.isPlaying
                }
                
                if snap.isPlaying && !snap.trackName.isEmpty {
                    let newTotal = snap.duration
                    let newCurrent = snap.position
                    let newProgress = newTotal == 0 ? 0 : min(max(newCurrent / newTotal, 0), 1)
                    
                    if self.totalTime != newTotal { self.totalTime = newTotal }
                    if self.currentTime != newCurrent { self.currentTime = newCurrent }
                    if self.progress != newProgress { self.progress = newProgress }
                    
                    if self.trackName != snap.trackName {
                        self.trackName = snap.trackName
                    }
                    let combined = snap.artistAndAlbumName
                    if self.artistAndAlbumName != combined {
                        self.artistAndAlbumName = combined
                    }
                    self.lastTrackKey = snap.trackKey
                    
                    if didFetchArtwork, let img = fetchedArtwork {
                        self.artwork = img
                    }
                }
                
                self.syncGlobalMusicInfo()
                self.updateTimers()
            }
        }
    }
    
    func seek(to seconds: Double) {
        let clamped = max(0, seconds)
        currentTime = clamped
        progress = totalTime == 0 ? 0 : min(max(clamped / totalTime, 0), 1)
        syncGlobalMusicInfo()
        MusicScriptEngine.shared.queue.async { [weak self] in
            autoreleasepool {
                MusicScriptEngine.shared.setPlaybackPositionSync(clamped)
            }
            DispatchQueue.main.async {
                self?.refreshNow(forceArtwork: false)
            }
        }
    }
    
    func togglePlayPause(seekAfterResume: Double? = nil) {
        MusicScriptEngine.shared.queue.async { [weak self] in
            autoreleasepool {
                MusicScriptEngine.shared.togglePlayPauseSync()
            }
            if let target = seekAfterResume {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    self?.seek(to: target)
                }
            }
            DispatchQueue.main.async {
                self?.refreshNow(forceArtwork: false)
            }
        }
    }
    
    func next() {
        isPlaying = true
        MusicScriptEngine.shared.queue.async { [weak self] in
            MusicScriptEngine.shared.nextTrackSync()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self?.refreshNow(forceArtwork: true)
            }
        }
    }
    
    func previous(currentTime: Double) {
        isPlaying = true
        MusicScriptEngine.shared.queue.async { [weak self] in
            MusicScriptEngine.shared.previousTrackSync(currentTime)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self?.refreshNow(forceArtwork: true)
            }
        }
    }
    
    private func syncGlobalMusicInfo() {
        MusicInfo = (trackName, artistAndAlbumName, artwork, currentTime, totalTime, progress, isPlaying)
    }
}

// MARK: - Legacy Compatible Helpers (optimized: zero osascript subprocess spawning)

func getMusicInfoViaShell() -> (trackName:String, artistName:String, albumName:String)? {
    guard let snap = MusicScriptEngine.shared.queue.sync(execute: { MusicScriptEngine.shared.fetchSnapshotSync() }),
          snap.isPlaying, !snap.trackName.isEmpty else {
        return nil
    }
    return (snap.trackName, snap.artistName, snap.albumName)
}

func getMusicPlaybackPosition() -> Double? {
    guard let snap = MusicScriptEngine.shared.queue.sync(execute: { MusicScriptEngine.shared.fetchSnapshotSync() }),
          snap.isPlaying else {
        return nil
    }
    return snap.position
}

func saveMusicArtworkToTemp() {
    _ = loadMusicArtworkImage()
}

func loadMusicArtworkImage() -> NSImage? {
    return MusicScriptEngine.shared.queue.sync {
        MusicScriptEngine.shared.fetchArtworkSync(forTrackKey: "")
    }
}

func getCurrentTrackDuration() -> Double? {
    guard let snap = MusicScriptEngine.shared.queue.sync(execute: { MusicScriptEngine.shared.fetchSnapshotSync() }),
          snap.isPlaying else {
        return nil
    }
    return snap.duration
}

func SecondToMMSS(_ seconds: Double) -> String {
    if seconds >= 0 && seconds.isFinite {
        let total = Int(seconds)
        let minutes = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", minutes, secs)
    } else {
        return "--:--"
    }
}

func setMusicPlaybackPosition(_ seconds: Double) {
    MusicScriptEngine.shared.queue.async {
        MusicScriptEngine.shared.setPlaybackPositionSync(seconds)
    }
}

func togglePlayPauseMusic(_ isPlay:Bool? = nil) {
    MusicScriptEngine.shared.queue.async {
        MusicScriptEngine.shared.togglePlayPauseSync(isPlay)
    }
}

func nextTrack() {
    MusicScriptEngine.shared.queue.async {
        MusicScriptEngine.shared.nextTrackSync()
    }
}

func previousTrack(_ NowPlayingTime: Double = 0) {
    MusicScriptEngine.shared.queue.async {
        MusicScriptEngine.shared.previousTrackSync(NowPlayingTime)
    }
}

func isMusicPlaying(timeout: TimeInterval = 1.0) -> Bool? {
    guard MusicScriptEngine.isMusicAppRunning() else { return false }
    return MusicScriptEngine.shared.queue.sync {
        MusicScriptEngine.shared.isPlayingSync()
    }
}

func openMusic() {
    MusicScriptEngine.shared.queue.async {
        MusicScriptEngine.shared.openMusicSync()
    }
}

private let appIconCacheLock = NSLock()
private var appIconCache: [String: NSImage] = [:]

func AppIcon(for bundleID: String) -> Image {
    appIconCacheLock.lock()
    if let cached = appIconCache[bundleID] {
        appIconCacheLock.unlock()
        return Image(nsImage: cached)
    }
    appIconCacheLock.unlock()
    
    let workspace = NSWorkspace.shared
    let icon: NSImage
    if let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID) {
        icon = workspace.icon(forFile: appURL.path)
    } else {
        icon = workspace.icon(for: .applicationBundle)
    }
    
    appIconCacheLock.lock()
    appIconCache[bundleID] = icon
    appIconCacheLock.unlock()
    
    return Image(nsImage: icon)
}
