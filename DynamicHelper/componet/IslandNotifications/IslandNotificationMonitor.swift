// Opt-in, bounded notification monitoring. Only new events are published on the main thread.
import Foundation
import AppKit
import Combine

final class IslandNotificationMonitor: ObservableObject {
    static let shared = IslandNotificationMonitor()
    static let enabledKey = "IslandNotifications.enabled"
    static let previewKey = "IslandNotifications.preview"
    static let durationKey = "IslandNotifications.duration"
    private static let catalogueKey = "IslandNotifications.appCatalogue.v1"

    @Published private(set) var status = "未啟用"
    @Published private(set) var knownApps: [IslandNotificationApp] = []
    let appFilterChanged = PassthroughSubject<Void, Never>()
    let playbackSettingsChanged = PassthroughSubject<Void, Never>()
    let clearQueueRequested = PassthroughSubject<Void, Never>()
    private var catalogue = IslandNotificationAppCatalog(data: UserDefaults.standard.data(forKey: IslandNotificationMonitor.catalogueKey))
    // nil resets playback; a nonempty batch is delivered in chronological order.
    let events = PassthroughSubject<[IslandNotification]?, Never>()
    private let queue = DispatchQueue(label: "DynamicHelper.Notifications", qos: .utility)
    private var timer: Timer?
    private var generation = UUID()
    private var startDate = Date()
    private var busy = false
    private var deduplicator = IslandNotificationDeduplicator()
    private var reader = IslandNotificationReader()
    private var observers: [NSObjectProtocol] = []
    private var locked = false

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
    }

    func start() {
        if timer == nil { reload() }
    }

    func reload() {
        timer?.invalidate()
        timer = nil
        generation = UUID()
        startDate = Date()
        deduplicator.reset()
        reader = IslandNotificationReader()
        events.send(nil)
        guard UserDefaults.standard.bool(forKey: Self.enabledKey) else { status = "未啟用"; return }
        guard !locked else { status = "螢幕鎖定，已暫停"; return }
        status = "正在確認讀取權限…"
        // A single low-frequency timer; all SQLite/plist work is off the UI thread.
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.poll() }
        timer.tolerance = 0.4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        poll()
    }

    private func poll() {
        guard !busy, timer != nil, !locked else { return }
        busy = true
        let token = generation
        let reader = self.reader
        let cutoff = max(startDate, Date().addingTimeInterval(-12))
        let preview = UserDefaults.standard.bool(forKey: Self.previewKey)
        let source = IslandNotificationPreferences.source
        queue.async { [weak self] in
            // Only query the sources selected by the user.
            let db = source == .remote ? nil : try? reader.readDatabase(since: cutoff, preview: preview)
            let remote = source == .local ? nil : try? reader.readRemote(since: cutoff, preview: preview)
            // SQLite returns newest first; reverse it to retain row order for ties.
            let list = Array((db ?? []).reversed()) + (remote ?? [])
            let dbOK = db != nil
            let remoteOK = remote != nil
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                guard self.generation == token, !self.locked else { return }
                let status = dbOK && remoteOK ? "監聽中 · 本機與跨裝置" :
                    dbOK ? "監聽中 · 本機" : remoteOK ? "監聽中 · 跨裝置" : "無法讀取，請確認完整磁碟取用權限"
                if self.status != status { self.status = status }
                let deliveries = self.deduplicator.newDeliveries(list, since: cutoff)
                // Discover sources even when they are disabled. Only display allowed apps.
                if self.catalogue.record(deliveries, defaultEnabled: IslandNotificationPreferences.newAppsEnabled) {
                    self.saveCatalogue()
                    // A newly discovered alias may inherit a muted preference.
                    self.appFilterChanged.send(())
                }
                let allowed = deliveries.filter { self.catalogue.allows($0) }.map { self.sanitized($0) }
                if !allowed.isEmpty { self.events.send(allowed) }
            }
        }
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
        if notification.id.hasPrefix("test-") { return notification }
        return !UserDefaults.standard.bool(forKey: Self.previewKey) || catalogue.hidesPreview(notification)
            ? notification.withoutPreview() : notification
    }

    func allows(_ notification: IslandNotification) -> Bool {
        catalogue.allows(notification)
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
