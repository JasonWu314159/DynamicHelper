// Opt-in, bounded notification monitoring. Only new events are published on the main thread.
import Foundation
import AppKit
import Combine
import EventKit

final class IslandNotificationMonitor: ObservableObject {
    static let shared = IslandNotificationMonitor()
    static let enabledKey = "IslandNotifications.enabled"
    static let previewKey = "IslandNotifications.preview"
    static let durationKey = "IslandNotifications.duration"
    private static let catalogueKey = "IslandNotifications.appCatalogue.v1"

    @Published private(set) var status = "未啟用"
    @Published private(set) var nativeBannerStatus = "等待真實系統通知"
    @Published private(set) var knownApps: [IslandNotificationApp] = []
    let appFilterChanged = PassthroughSubject<Void, Never>()
    let playbackSettingsChanged = PassthroughSubject<Void, Never>()
    let clearQueueRequested = PassthroughSubject<Void, Never>()
    private var catalogue = IslandNotificationAppCatalog(data: UserDefaults.standard.data(forKey: IslandNotificationMonitor.catalogueKey))
    // nil resets playback; a nonempty batch is delivered in chronological order.
    let events = PassthroughSubject<[IslandNotification]?, Never>()
    private let queue = DispatchQueue(label: "DynamicHelper.Notifications", qos: .utility)
    private var timer: Timer?
    private let fileWatcher = IslandNotificationFileWatcher()
    private let nativeWakeObserver = NativeNotificationWakeObserver()
    private var nativeWakeFollowup: DispatchWorkItem?
    private var watcherHealthy = false
    private var lastWatcherAttempt = Date.distantPast
    private var lastNativeWakeLog = Date.distantPast
    private var readWork: DispatchWorkItem?
    private var readPending = false
    private var readPendingUrgent = false
    private var verificationCodeTask: Task<Void, Never>?
    private lazy var bannerManager = NativeNotificationBannerManager { [weak self] message in
        guard IslandNotificationPreferences.hideNativeBanner else { return }
        self?.nativeBannerStatus = message
    }
    private var generation = UUID()
    private var startDate = Date()
    private var busy = false
    private var deduplicator = IslandNotificationDeduplicator()
    private var reader = IslandNotificationReader()
    private var observers: [NSObjectProtocol] = []
    private var locked = false
    private var islandViewAvailable = false
    private var readableSourceAvailable = false
    private var consecutiveReadFailures = 0

    private init() {
        knownApps = catalogue.apps
        let center = DistributedNotificationCenter.default()
        observers.append(center.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.locked = true
            self?.reload()
        })
        observers.append(center.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.locked = false
            self?.reload()
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.timer != nil, !self.locked else { return }
            self.configureWatcher()
            self.configureNativeWake()
            self.poll()
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.stopNativeWake()
            self?.bannerManager.stopSynchronously()
        })
    }

    func start() {
        islandViewAvailable = true
        if timer == nil { reload() }
        else { configureNativeWake() }
    }

    func reload() {
        timer?.invalidate()
        timer = nil
        fileWatcher.stop()
        stopNativeWake()
        watcherHealthy = false
        readableSourceAvailable = false
        consecutiveReadFailures = 0
        readWork?.cancel()
        readWork = nil
        readPending = false
        readPendingUrgent = false
        verificationCodeTask?.cancel()
        verificationCodeTask = nil
        lastNativeWakeLog = .distantPast
        bannerManager.end()
        generation = UUID()
        startDate = Date()
        deduplicator.reset()
        reader = IslandNotificationReader()
        events.send(nil)
        guard UserDefaults.standard.bool(forKey: Self.enabledKey) else { status = "未啟用"; return }
        guard !locked else { status = "螢幕鎖定，已暫停"; return }
        status = "正在確認讀取權限…"
        configureWatcher()
        configureNativeWake()
        poll()
    }

    private func configureNativeWake() {
        guard timer != nil, !locked, IslandNotificationPreferences.hideNativeBanner else {
            stopNativeWake()
            bannerManager.setHideAll(false)
            return
        }
        nativeWakeObserver.ensureRunning { [weak self] in self?.nativeWindowCreated() }
        configureUnconditionalHiding()
    }

    private func configureUnconditionalHiding() {
        let enabled = IslandNotificationPreferences.canArmUnconditionalHiding(
            requested: IslandNotificationPreferences.hideAllNativeBanners,
            monitoring: timer != nil, locked: locked, islandVisible: islandViewAvailable,
            sourceReadable: readableSourceAvailable)
        bannerManager.setHideAll(enabled)
    }

    private func stopNativeWake() {
        nativeWakeObserver.stop()
        nativeWakeFollowup?.cancel()
        nativeWakeFollowup = nil
    }

    private func nativeWindowCreated() {
        guard timer != nil, !locked, IslandNotificationPreferences.hideNativeBanner else { return }
        #if DEBUG
        if Date().timeIntervalSince(lastNativeWakeLog) >= 1 {
            lastNativeWakeLog = Date()
            print("[DH-NATIVE-BANNER] 收到 AX 原生視窗事件")
        }
        #endif
        // In unconditional mode, hide the native window immediately, independently
        // of how long the existing database reader takes to receive its contents.
        if IslandNotificationPreferences.hideAllNativeBanners { bannerManager.wakeHideAll() }
        // AX is an urgent signal; replace any pending debounced file read.
        poll(trigger: "AX", urgent: true)
        // A native window can precede the database commit. One coalesced follow-up
        // covers that race without continuously polling the notification center.
        guard nativeWakeFollowup == nil else { return }
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token else { return }
            self.nativeWakeFollowup = nil
            guard IslandNotificationPreferences.hideNativeBanner else { return }
            self.poll(trigger: "AX 補讀", urgent: true)
        }
        nativeWakeFollowup = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    private func configureWatcher() {
        let source = IslandNotificationPreferences.source
        let token = generation
        lastWatcherAttempt = Date()
        watcherHealthy = fileWatcher.start(local: source != .remote, remote: source != .local) { [weak self] restart in
            guard let self, self.generation == token, !self.locked else { return }
            if restart { self.watcherHealthy = false }
            self.requestRead()
        }
        configureFallbackTimer()
    }

    private func configureFallbackTimer() {
        timer?.invalidate()
        let token = generation
        // A native banner has a much shorter lifetime than the database freshness
        // window. Use a fast fallback only when the user opts into replacement.
        let interval = IslandNotificationPreferences.watchdogInterval(
            watcherHealthy: watcherHealthy, nativeHiding: IslandNotificationPreferences.hideNativeBanner)
        let fallback = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            guard let self, self.generation == token else { return }
            let restartDelay: TimeInterval = IslandNotificationPreferences.hideNativeBanner ? 5 : 2
            if !self.watcherHealthy, Date().timeIntervalSince(self.lastWatcherAttempt) >= restartDelay {
                self.configureWatcher()
            }
            self.configureNativeWake()
            self.poll(trigger: "備援")
        }
        fallback.tolerance = IslandNotificationPreferences.hideNativeBanner ? 0.1 : 0.4
        RunLoop.main.add(fallback, forMode: .common)
        timer = fallback
    }

    private func requestRead(urgent: Bool = false) {
        guard timer != nil, !locked else { return }
        if urgent { poll(trigger: "AX 待補讀", urgent: true); return }
        if busy { readPending = true; return }
        guard readWork == nil else { return }
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token else { return }
            self.readWork = nil
            self.poll(trigger: "檔案事件／補讀")
        }
        readWork = work
        let debounce = IslandNotificationPreferences.hideNativeBanner ? 0.025 : 0.15
        DispatchQueue.main.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    private func poll(trigger: String = "啟動／喚醒", urgent: Bool = false) {
        guard timer != nil, !locked else { return }
        if busy {
            readPending = true
            readPendingUrgent = readPendingUrgent || urgent
            return
        }
        readWork?.cancel()
        readWork = nil
        readPending = false
        readPendingUrgent = false
        busy = true
        let readStarted = Date()
        let token = generation
        let reader = self.reader
        let cutoff = max(startDate, Date().addingTimeInterval(-12))
        let readText = UserDefaults.standard.bool(forKey: Self.previewKey) || IslandNotificationPreferences.copyVerificationCodes
        let source = IslandNotificationPreferences.source
        queue.async { [weak self] in
            // Only query the sources selected by the user.
            let db = source == .remote ? nil : try? reader.readDatabase(since: cutoff, preview: readText)
            let remote = source == .local ? nil : try? reader.readRemote(since: cutoff, preview: readText)
            // SQLite returns newest first; reverse it to retain row order for ties.
            let list = Array((db ?? []).reversed()) + (remote ?? [])
            let dbOK = db != nil
            let remoteOK = remote != nil
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                // A reload or another file change can arrive during a background read.
                // Never publish stale results; make sure the new generation gets its read.
                defer {
                    if self.readPending { self.requestRead(urgent: self.readPendingUrgent) }
                }
                guard self.generation == token, !self.locked else { return }
                let sourceStatus = dbOK && remoteOK ? "本機與跨裝置" : dbOK ? "本機" : "跨裝置"
                let mode = self.watcherHealthy ? "事件優先" : self.fileWatcher.isRunning ? "部分事件＋輪詢" : "備援輪詢"
                let status = dbOK || remoteOK ? "\(mode) · \(sourceStatus)" : "無法讀取，請確認完整磁碟取用權限"
                if self.status != status { self.status = status }
                // Do not globally hide banners if both data sources become unreadable.
                // A single transient SQLite busy/read failure must not flash a parked banner.
                if dbOK || remoteOK {
                    self.consecutiveReadFailures = 0
                    if !self.readableSourceAvailable {
                        self.readableSourceAvailable = true
                        self.configureUnconditionalHiding()
                    }
                } else {
                    self.consecutiveReadFailures += 1
                    if self.consecutiveReadFailures >= 3 && self.readableSourceAvailable {
                        self.readableSourceAvailable = false
                        self.configureUnconditionalHiding()
                    }
                    if !self.readableSourceAvailable && IslandNotificationPreferences.hideAllNativeBanners &&
                        self.nativeBannerStatus != "通知讀取失敗，暫停全部隱藏" {
                        self.nativeBannerStatus = "通知讀取失敗，暫停全部隱藏"
                    }
                }
                let deliveries = self.deduplicator.newDeliveries(list, since: cutoff)
                let remoteIDs = (remote ?? []).flatMap(IslandNotificationAppIdentity.identifiers(for:))
                if !remoteIDs.isEmpty { IslandRemoteIconStore.shared.request(remoteIDs) }
                // Discover sources even when they are disabled. Only display allowed apps.
                let catalogueChanged = self.catalogue.record(deliveries, defaultEnabled: IslandNotificationPreferences.newAppsEnabled)
                // Deduplicated mirrored deliveries still provide source metadata.
                let sourceChanged = self.catalogue.recordRemoteSources(remote ?? [])
                if catalogueChanged || sourceChanged { self.saveCatalogue() }
                if catalogueChanged {
                    // A newly discovered alias may inherit a muted preference.
                    self.appFilterChanged.send(())
                }
                let permitted = deliveries.filter { self.catalogue.allows($0) }
                let allowed = permitted.map { self.sanitized($0) }
                if !allowed.isEmpty {
                    #if DEBUG
                    if IslandNotificationPreferences.hideNativeBanner {
                        let now = Date()
                        let ages = allowed.map { Int(max(0, now.timeIntervalSince($0.date)) * 1000) }
                        let localCount = allowed.filter { $0.id.hasPrefix("db-") }.count
                        print("[DH-NATIVE-BANNER] 讀取觸發：\(trigger)，\(allowed.count) 則（本機 \(localCount)，跨裝置 \(allowed.count - localCount)），讀取耗時 \(Int(now.timeIntervalSince(readStarted) * 1000)) ms，通知年齡 \(ages.min() ?? 0)–\(ages.max() ?? 0) ms")
                    }
                    #endif
                    self.events.send(allowed)
                    self.recognizeVerificationCode(in: permitted)
                }
            }
        }
    }

    @MainActor
    private func recognizeVerificationCode(in notifications: [IslandNotification]) {
        guard IslandNotificationPreferences.copyVerificationCodes else { return }
        let candidates = notifications.reversed().compactMap { notification -> (IslandNotification, NotificationVerificationCode.Candidate)? in
            guard !catalogue.hidesPreview(notification),
                  let candidate = NotificationVerificationCode.Candidate(title: notification.title, body: notification.body)
            else { return nil }
            return (notification, candidate)
        }.prefix(4)
        guard !candidates.isEmpty else { return }
        verificationCodeTask?.cancel()
        let token = generation
        let pasteboard = NSPasteboard.general
        let version = pasteboard.changeCount
        verificationCodeTask = Task { @MainActor [weak self] in
            for (notification, candidate) in candidates {
                guard let self, !Task.isCancelled, generation == token, !locked,
                      IslandNotificationPreferences.copyVerificationCodes,
                      pasteboard.changeCount == version else { return }
                guard let code = await NotificationVerificationCode.recognize(candidate) else { continue }
                guard !Task.isCancelled, generation == token, !locked,
                      IslandNotificationPreferences.copyVerificationCodes,
                      Date().timeIntervalSince(notification.date) < 30 else { return }
                guard catalogue.allows(notification), !catalogue.hidesPreview(notification) else { continue }
                guard NotificationVerificationCode.copy(code, to: pasteboard, unchangedSince: version) else { return }
                let original = sanitized(notification)
                events.send([IslandNotification(id: IslandNotification.verificationCodePrefix + notification.id,
                    appIdentifier: notification.appIdentifier, title: original.title, body: original.body,
                    date: Date(), alternateAppIdentifier: notification.alternateAppIdentifier,
                    sourceDisplayName: notification.sourceDisplayName)])
                return
            }
        }
    }

    func didAccept(_ admitted: [IslandNotification]) {
        guard !locked, UserDefaults.standard.bool(forKey: Self.enabledKey),
              IslandNotificationPreferences.hideNativeBanner,
              !IslandNotificationPreferences.hideAllNativeBanners else { return }
        let eligible = admitted.filter {
            !$0.requiresAcknowledgement && !$0.isAgendaReminder && !$0.isAgentNotification &&
                !$0.isVerificationCodeConfirmation && !$0.id.hasPrefix("test-") && allows($0)
        }.map { sanitized($0) }
        bannerManager.present(eligible)
    }

    func didDiscard(_ discarded: [IslandNotification]) {
        guard IslandNotificationPreferences.hideNativeBanner,
              !IslandNotificationPreferences.hideAllNativeBanners, !discarded.isEmpty else { return }
        bannerManager.cancel(ids: Set(discarded.map(\.id)))
    }

    func didPresent(_ notification: IslandNotification) {
        guard !notification.requiresAcknowledgement, !notification.isAgendaReminder,
              !notification.isAgentNotification, !notification.isVerificationCodeConfirmation else { return }
        guard !locked, UserDefaults.standard.bool(forKey: Self.enabledKey),
              IslandNotificationPreferences.hideNativeBanner,
              !IslandNotificationPreferences.hideAllNativeBanners, allows(notification) else { return }
        guard !notification.id.hasPrefix("test-") else {
            nativeBannerStatus = "內建測試不會建立原生通知，請使用真實通知"
            return
        }
        bannerManager.present(sanitized(notification))
    }

    func nativeBannerPreferenceChanged(_ enabled: Bool) {
        // Release the old mode before changing ownership of native windows.
        bannerManager.end()
        if !enabled { stopNativeWake() }
        else { configureNativeWake() }
        if timer != nil { configureFallbackTimer() }
        nativeBannerStatus = enabled ? "等待真實系統通知" : "未啟用"
    }

    func didCompletePresentation(id: String) {
        if IslandNotificationPreferences.hideNativeBanner && !IslandNotificationPreferences.hideAllNativeBanners {
            bannerManager.complete(id: id)
        }
    }

    func didEndPresentation(id: String? = nil) {
        if id == nil { islandViewAvailable = false }
        if id == nil || !IslandNotificationPreferences.hideAllNativeBanners { bannerManager.end(id: id) }
    }

    private func saveCatalogue() {
        if let data = catalogue.encoded() {
            UserDefaults.standard.set(data, forKey: Self.catalogueKey)
        }
        knownApps = catalogue.apps
    }

    func setAppEnabled(_ enabled: Bool, id: String) {
        guard catalogue.setEnabled(enabled, id: id) else { return }
        saveCatalogue()
        appFilterChanged.send(())
    }

    func setAppPreviewHidden(_ hidden: Bool, id: String) {
        guard catalogue.setPreviewHidden(hidden, id: id) else { return }
        saveCatalogue()
        appFilterChanged.send(())
    }

    func sanitized(_ notification: IslandNotification) -> IslandNotification {
        if notification.isAgentNotification { return notification }
        if notification.isAgendaReminder {
            if notification.id.hasPrefix("agenda-event-"), let start = notification.agendaDeadline {
                let minutes = max(1, Int(ceil(start.timeIntervalSinceNow / 60)))
                let formatter = DateFormatter()
                formatter.dateFormat = "HH:mm"
                return IslandNotification(id: notification.id, appIdentifier: notification.appIdentifier,
                    title: notification.title, body: "\(minutes) 分鐘後開始 · \(formatter.string(from: start))",
                    date: notification.date, sourceDisplayName: notification.sourceDisplayName, agendaDeadline: start)
            }
            return notification
        }
        if notification.requiresAcknowledgement || notification.id.hasPrefix("test-") { return notification }
        return !UserDefaults.standard.bool(forKey: Self.previewKey) || catalogue.hidesPreview(notification)
            ? notification.withoutPreview() : notification
    }

    func allows(_ notification: IslandNotification) -> Bool {
        if notification.isAgentNotification { return !locked && IslandNotificationPreferences.agentEnabled }
        if notification.isVerificationCodeConfirmation {
            return !locked && IslandNotificationPreferences.copyVerificationCodes &&
                !catalogue.hidesPreview(notification) && catalogue.allows(notification)
        }
        if notification.isAgendaReminder {
            let preferences = AgendaReminderPreferences.current
            return preferences.enabled && EKEventStore.authorizationStatus(for: .event) == .fullAccess &&
                (notification.agendaDeadline.map { $0 > Date() } ?? false) &&
                (notification.id.hasPrefix("agenda-daily-") ? preferences.daily : preferences.upcoming)
        }
        return notification.requiresAcknowledgement || catalogue.allows(notification)
    }

    func test() {
        guard !locked else { return }
        events.send([IslandNotification(id: "test-" + UUID().uuidString, appIdentifier: Bundle.main.bundleIdentifier ?? "DynamicHelper",
            title: "測試通知", body: "這是 DynamicHelper 的通知預覽。", date: Date())])
    }

    func testQueue() {
        guard !locked else { return }
        let batch = (1...3).map { index in
            IslandNotification(id: "test-" + UUID().uuidString, appIdentifier: Bundle.main.bundleIdentifier ?? "DynamicHelper",
                title: "測試通知 \(index) / 3", body: "這是第 \(index) 則佇列測試通知。", date: Date())
        }
        events.send(batch)
    }
}
