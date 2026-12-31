// Synthetic notification tests: no real notification database, system permission or AX window is touched.
// xcrun swiftc -module-cache-path /tmp/dynamichelper-swift-module-cache DynamicHelper/componet/IslandNotifications/{IslandNotificationFileWatcher,NativeNotificationBannerManager,IslandNotificationReader,IslandNotificationAppCatalog,IslandNotificationQueue,IslandNotificationPreferences}.swift Tests/IslandNotifications/main.swift -o /tmp/dynamichelper-notification-tests && /tmp/dynamichelper-notification-tests
import Foundation
import CoreServices

precondition(IslandNotificationPreferences.watchdogInterval(watcherHealthy: true, nativeHiding: true) == 1)
precondition(IslandNotificationPreferences.watchdogInterval(watcherHealthy: false, nativeHiding: true) == 1)
precondition(IslandNotificationPreferences.watchdogInterval(watcherHealthy: true, nativeHiding: false) == 5)
precondition(IslandNotificationPreferences.watchdogInterval(watcherHealthy: false, nativeHiding: false) == 2)
print("PASS: adaptive notification watchdog policy.")
precondition(IslandNotificationPreferences.canArmUnconditionalHiding(requested: true, monitoring: true, locked: false, islandVisible: true, sourceReadable: true))
precondition(!IslandNotificationPreferences.canArmUnconditionalHiding(requested: false, monitoring: true, locked: false, islandVisible: true, sourceReadable: true))
precondition(!IslandNotificationPreferences.canArmUnconditionalHiding(requested: true, monitoring: true, locked: true, islandVisible: true, sourceReadable: true))
precondition(!IslandNotificationPreferences.canArmUnconditionalHiding(requested: true, monitoring: true, locked: false, islandVisible: false, sourceReadable: true))
precondition(!IslandNotificationPreferences.canArmUnconditionalHiding(requested: true, monitoring: true, locked: false, islandVisible: true, sourceReadable: false))
precondition(NativeBannerTreePolicy.marker(subrole: "AXNotificationCenterBanner", identifier: "") == .banner)
precondition(NativeBannerTreePolicy.marker(subrole: "AXNotificationCenterAlert", identifier: "") == .banner)
precondition(NativeBannerTreePolicy.marker(subrole: "AXUnknown", identifier: "NotificationCenterHistory") == .drawer)
precondition(NativeBannerTreePolicy.marker(subrole: "AXUnknown", identifier: "NotificationCenterListAlertStack") == .drawer)
precondition(NativeBannerTreePolicy.marker(subrole: "AXUnknown", identifier: "AlertStack") == .stack)
precondition(NativeBannerTreePolicy.marker(subrole: "AXUnknown", identifier: "") == .other)
precondition(NativeBannerTreePolicy.marker(subrole: "AXNotificationCenterAlert",
                                           identifier: "NotificationCenterHistory") == .drawer)
precondition(NativeBannerTreePolicy.marker(subrole: "AXUnknown", identifier: "NotificationCenterWidgetList") == .drawer)
precondition(NativeBannerTreePolicy.canPark(bannerCount: 1, containsStack: false))
precondition(!NativeBannerTreePolicy.canPark(bannerCount: 2, containsStack: false))
precondition(!NativeBannerTreePolicy.canPark(bannerCount: 0, containsStack: false))
precondition(!NativeBannerTreePolicy.canPark(bannerCount: 1, containsStack: true))
let notificationDisplays = [CGRect(x: 0, y: 0, width: 1440, height: 900),
                            CGRect(x: -1280, y: -100, width: 1280, height: 800)]
precondition(NativeBannerTreePolicy.isNearNotificationCenterMenu(pointer: CGPoint(x: 1410, y: 12), displays: notificationDisplays))
precondition(NativeBannerTreePolicy.isNearNotificationCenterMenu(pointer: CGPoint(x: -30, y: -88), displays: notificationDisplays))
precondition(!NativeBannerTreePolicy.isNearNotificationCenterMenu(pointer: CGPoint(x: 1410, y: 110), displays: notificationDisplays))
precondition(!NativeBannerTreePolicy.isNearNotificationCenterMenu(pointer: CGPoint(x: 700, y: 12), displays: notificationDisplays))
print("PASS: unconditional mode arming and structural banner/drawer policy.")


let manager = FileManager.default
let home = manager.temporaryDirectory.appendingPathComponent("DynamicHelperNotificationTests-" + UUID().uuidString).resolvingSymlinksInPath()
defer { try? manager.removeItem(at: home) }
let local = home.appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2")
let remote = home.appendingPathComponent("Library/Group Containers/group.com.apple.UserNotifications/Library/UserNotifications")
try manager.createDirectory(at: local, withIntermediateDirectories: true)
try manager.createDirectory(at: remote, withIntermediateDirectories: true)
let wal = local.appendingPathComponent("db-wal")
let shm = local.appendingPathComponent("db-shm")
let plist = remote.appendingPathComponent("DeliveredNotifications.plist")
try Data([0]).write(to: wal)
try Data([0]).write(to: shm)
try Data([0]).write(to: plist)

func waitUntil(_ deadline: TimeInterval, _ condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(deadline)
    while Date() < end {
        if condition() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    return condition()
}

let watcher = IslandNotificationFileWatcher(home: home)
var calls = 0
let modified = FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified)
let dropped = FSEventStreamEventFlags(kFSEventStreamEventFlagKernelDropped)
let rootChanged = FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)
func classify(_ file: URL, _ flag: FSEventStreamEventFlags = modified, remoteEnabled: Bool = true) -> (changed: Bool, restart: Bool) {
    IslandNotificationFileWatcher.classify(path: file.path, flag: flag, localRoot: local.path,
                                           remoteRoot: remoteEnabled ? remote.path : nil)
}
precondition(classify(wal).changed)
precondition(!classify(shm).changed)
precondition(classify(plist).changed)
precondition(!classify(plist, remoteEnabled: false).changed)
precondition(classify(shm, dropped).changed)
precondition(classify(local, rootChanged).restart)

if watcher.start(local: true, remote: true, onChange: { _ in calls += 1 }) {
    _ = waitUntil(0.4) { false }
    var before = calls
    try Data([1, 2]).write(to: wal)
    precondition(waitUntil(3) { calls > before }, "WAL write did not trigger")
    _ = waitUntil(0.4) { false }
    before = calls
    try Data([2, 3]).write(to: shm)
    precondition(!waitUntil(0.6) { calls > before }, "SHM should not trigger reads")
    try Data([3, 4]).write(to: plist, options: .atomic)
    precondition(waitUntil(3) { calls > before }, "Remote atomic replacement did not trigger")
    _ = waitUntil(0.4) { false }
    watcher.stop()
    before = calls
    try Data([4, 5]).write(to: wal)
    precondition(!waitUntil(0.6) { calls > before }, "Stopped watcher fired")
    precondition(watcher.start(local: true, remote: false) { _ in calls += 1 })
    _ = waitUntil(0.4) { false }
    before = calls
    try Data([5, 6]).write(to: plist, options: .atomic)
    precondition(!waitUntil(0.6) { calls > before }, "Remote event fired in local-only mode")
    try Data([6, 7]).write(to: wal, options: .atomic)
    precondition(waitUntil(3) { calls > before }, "WAL replacement did not trigger")
    watcher.stop()
    print("PASS: live FSEvents integration (synthetic files only).")
} else {
    print("SKIP: FSEvents unavailable in this environment; production monitor falls back to polling.")
}

let notification = IslandNotification(id: "db-1", appIdentifier: "example.app", title: " Hello   World ", body: "test message", date: Date())
let match = NativeBannerMatch(notification: notification, appNames: ["Example"])
precondition(match?.matches(appName: "example", title: "Hello World", body: "test message") == true)
precondition(match?.matches(appName: "Other", title: "Hello World", body: "test message") == false)
precondition(match?.matches(appName: "Example", title: "Hello World", body: "Other") == false)
precondition(NativeBannerMatch(notification: notification.withoutPreview(), appNames: ["Example"]) == nil)
precondition(match?.matches(appName: "Example，現在", title: "Hello World", body: "test message") == true)
precondition(match?.matches(appName: "Example Pro, Now", title: "Hello World", body: "test message") == false)
precondition(match?.matches(appName: "NotExample, Now", title: "Hello World", body: "test message") == false)
let titleOnly = IslandNotification(id: "db-2", appIdentifier: "example.app", title: "Hello", body: nil, date: Date())
let titleOnlyMatch = NativeBannerMatch(notification: titleOnly, appNames: ["Example"])
precondition(titleOnlyMatch?.matches(appName: "Example", title: "Hello", body: nil) == true)
precondition(titleOnlyMatch?.matches(appName: "Example", title: "Hello", body: "different") == false)
let longBody = String(repeating: "a", count: 250)
let truncated = IslandNotification(id: "db-3", appIdentifier: "example.app", title: "Hello", body: longBody, date: Date())
let truncatedMatch = NativeBannerMatch(notification: truncated, appNames: ["Example"])
precondition(truncatedMatch?.matches(appName: "Example", title: "Hello", body: longBody + "extra") == true)
precondition(truncatedMatch?.matches(appName: "Example", title: "Wrong", body: longBody + "extra") == false)
// Tahoe notification layout may place title in subtitle and body in a generic static text.
typealias Fields = NativeBannerMatch.Fields
precondition(match?.matchesContent(fields: Fields(titles: ["Example"], subtitles: ["Hello World"], staticTexts: ["test message", "now"])) == true)
precondition(match?.matchesContent(fields: Fields(titles: ["test message"], bodies: ["Hello World"])) == true)
precondition(match?.matchesContent(fields: Fields(staticTexts: ["Hello World\ntest message"])) == true)
precondition(match?.matchesContent(fields: Fields(titles: ["Hello World"], staticTexts: ["wrong message"])) == false)
precondition(match?.matchesContent(fields: Fields(titles: ["Hello World"], bodies: ["wrong message"], descriptions: ["Other, Hello World, test message"])) == false)
precondition(match?.matchesContent(fields: Fields(descriptions: ["Example，現在，Hello World，test message"])) == true)
precondition(match?.matchesContent(fields: Fields(descriptions: ["Example, Hello World test messages"])) == false)
precondition(match?.matchesContent(fields: Fields(titles: ["Hello\u{200B} World"], bodies: ["\u{200E}test message"])) == true)
let lengthy = IslandNotification(id: "db-4", appIdentifier: "example.app", title: "Hello World", body: "This is a reasonably long notification body containing detailed text", date: Date())
let lengthyMatch = NativeBannerMatch(notification: lengthy, appNames: ["Example"])
precondition(lengthyMatch?.matchesContent(fields: Fields(titles: ["Hello World"], bodies: ["This is a reasonably long notification…"])) == true)
precondition(lengthyMatch?.matchesContent(fields: Fields(titles: ["Other"], bodies: ["This is a reasonably long notification…"])) == false)
precondition(lengthyMatch?.matchesContent(fields: Fields(titles: ["Hello World"], bodies: ["This is…"])) == false)
precondition(titleOnlyMatch?.matchesContent(fields: Fields(titles: ["Example"], subtitles: ["Hello"])) == true)
precondition(titleOnlyMatch?.matchesContent(fields: Fields(titles: ["Hello"], bodies: ["different"])) == false)
precondition(titleOnlyMatch?.matchesContent(fields: Fields(descriptions: ["Example, Hello"])) == false)
let diagnostics = match?.diagnostic(Fields(titles: ["Hello World"], bodies: ["PRIVATE MESSAGE"])) ?? ""
precondition(!diagnostics.contains("Hello World") && !diagnostics.contains("PRIVATE MESSAGE"))
let displays = [CGRect(x: 0, y: 0, width: 1920, height: 1080), CGRect(x: -1280, y: 0, width: 1280, height: 800)]
let size = CGSize(width: 320, height: 100)
precondition(NativeBannerMatch.outsideDisplays(position: CGPoint(x: -10000, y: -10000), size: size, displays: displays))
precondition(NativeBannerMatch.outsideDisplays(position: CGPoint(x: -3000, y: 0), size: size, displays: displays))
precondition(!NativeBannerMatch.outsideDisplays(position: CGPoint(x: -1000, y: 20), size: size, displays: displays))
precondition(!NativeBannerMatch.outsideDisplays(position: CGPoint(x: -1500, y: 20), size: size, displays: displays))
precondition(!NativeBannerMatch.outsideDisplays(position: CGPoint(x: -10000, y: -10000), size: size, displays: []))
// Localized companion-app aliases are exact bundle-ID mappings, not fuzzy guesses.
let duo = IslandNotification(id: "remote-duo", appIdentifier: "com.duolingo.DuolingoMobile",
                             title: "Reminder", body: "Time to practice", date: Date())
let duoMatch = NativeBannerMatch(notification: duo, appNames: [duo.appIdentifier] + NativeBannerMatch.sourceAliases(for: [duo.appIdentifier]))
precondition(duoMatch?.matches(appName: "多鄰國，來自 iPhone", title: "Reminder", body: "Time to practice") == true)
precondition(duoMatch?.matches(appName: "多鄰國助手", title: "Reminder", body: "Time to practice") == false)
precondition(duoMatch?.matches(appName: "多鄰國", title: "Other", body: "Time to practice") == false)
precondition(duoMatch?.matchesSource("ABCDEFGHIJ.com.duolingo.DuolingoMobile") == true)
precondition(duoMatch?.matches(appName: "多鄰國（iPhone）", title: "Reminder", body: "Time to practice") == true)
precondition(duoMatch?.matches(appName: "iPhone: 多鄰國", title: "Reminder", body: "Time to practice") == true)
precondition(duoMatch?.matches(appName: "多鄰國 from iPhone", title: "Reminder", body: "Time to practice") == true)
precondition(duoMatch?.matches(appName: "iPhone: 多鄰國助手", title: "Reminder", body: "Time to practice") == false)
precondition(duoMatch?.matchesSource("iPhone") == false)
precondition(duoMatch?.matchesContent(fields: Fields(descriptions: ["iPhone: 多鄰國，Reminder，Time to practice"])) == true)
let sourceName = IslandNotificationReader.companionDisplayName(event: ["appDisplayName": "手機 App", "title": "Private title"], item: [:])
precondition(sourceName == "手機 App")
precondition(IslandNotificationReader.companionDisplayName(event: ["title": "Private title", "appName": "iPhone"], item: [:]) == nil)
let localizedRemote = IslandNotification(id: "remote-localized", appIdentifier: "example.mobile.app", title: "Hello", body: "World", date: Date(), sourceDisplayName: sourceName)
let localizedMatch = NativeBannerMatch(notification: localizedRemote, appNames: ["MobileApp", "iPhone"])
precondition(localizedMatch?.matches(appName: "手機 App（iPhone）", title: "Hello", body: "World") == true)
precondition(localizedMatch?.matches(appName: "iPhone", title: "Hello", body: "World") == false)
precondition(localizedRemote.withoutPreview().sourceDisplayName == sourceName)
precondition(NativeBannerMatch(notification: localizedRemote.withoutPreview(), appNames: ["手機 App"]) == nil)
precondition(match?.matchesSource("iPhone: Example") == false)

precondition(NativeBannerMatch.sourceAliases(for: ["example.duolingo.DuolingoMobile"]).isEmpty)
precondition(match?.hasConflictingVisibleContent(Fields()) == false)
precondition(match?.hasConflictingVisibleContent(Fields(titles: ["Hello World"])) == false)
precondition(match?.hasConflictingVisibleContent(Fields(titles: ["Hello World"], bodies: ["Different notification"])) == true)
precondition(match?.hasConflictingVisibleContent(Fields(titles: ["Different notification"])) == true)

var queue = IslandNotificationQueue()
precondition(queue.enqueue([notification, notification]) == [notification])
precondition(queue.dequeue() == notification)
precondition(queue.dequeue() == nil)
queue.configure(capacity: 2, maximumAge: 30)
precondition(queue.enqueue([notification, titleOnly, duo]) == [notification, titleOnly])
precondition(queue.enqueue([duo]).isEmpty)
precondition(queue.configure(capacity: 1, maximumAge: 30) == [titleOnly])
precondition(queue.notifications == [notification])
precondition(queue.remove { $0.id == notification.id } == [notification])
precondition(queue.notifications.isEmpty)
precondition(queue.enqueue([duo]) == [duo])
precondition(queue.clear() == [duo])
precondition(queue.notifications.isEmpty)
let queuedAt = Date()
precondition(queue.enqueue([notification], now: queuedAt) == [notification])
precondition(queue.configure(capacity: 1, maximumAge: 30, now: queuedAt.addingTimeInterval(31)) == [notification])
print("PASS: early banner admission, overflow, discard, FIFO, source aliases and partial AX exit content.")
print("PASS: event classification, SHM exclusion, source filtering, dropped/root events, strict banner matching, localized sources, truncated fields, off-screen geometry, hidden-preview safety and queue deduplication.")

var verificationQueue = IslandNotificationQueue()
verificationQueue.configure(capacity: 2, maximumAge: 30, now: queuedAt)
precondition(verificationQueue.enqueue([notification, titleOnly], now: queuedAt) == [notification, titleOnly])
let copyConfirmation = IslandNotification(id: IslandNotification.verificationCodePrefix + notification.id,
    appIdentifier: notification.appIdentifier, title: notification.title, body: notification.body, date: queuedAt)
precondition(copyConfirmation.showsVerificationCodeBadge && copyConfirmation.title == notification.title)
var visibleNotification = notification
visibleNotification.verificationCodeCopied = true
precondition(visibleNotification.id == notification.id && visibleNotification.showsVerificationCodeBadge)
precondition(visibleNotification.withoutPreview().title == nil && visibleNotification.withoutPreview().showsVerificationCodeBadge)
verificationQueue.prioritizeVerificationCodeConfirmation(copyConfirmation, now: queuedAt)
precondition(verificationQueue.enqueue([duo], now: queuedAt) == [duo])
verificationQueue.configure(capacity: 2, maximumAge: 30, now: queuedAt)
precondition(verificationQueue.notifications == [copyConfirmation, titleOnly, duo])
precondition(verificationQueue.dequeueVerificationCodeConfirmation(now: queuedAt) == copyConfirmation)
precondition(verificationQueue.dequeueVerificationCodeConfirmation(now: queuedAt) == nil)
precondition(verificationQueue.dequeue(now: queuedAt) == titleOnly)
precondition(verificationQueue.dequeue(now: queuedAt) == duo)
print("PASS: verification copy feedback replaces the original and is prioritized without consuming ordinary FIFO capacity.")

// Countdown completion retains the normal FIFO while awaiting confirmation.
let alarm = IslandNotification(id: "countdown-test", appIdentifier: "com.jason.DynamicHelper",
    title: "計時完成", body: "00:01 已結束", date: queuedAt, requiresAcknowledgement: true)
var alarmQueue = IslandNotificationQueue()
alarmQueue.configure(capacity: 1, maximumAge: 30, now: queuedAt)
precondition(alarmQueue.enqueue([notification], now: queuedAt) == [notification])
precondition(alarmQueue.enqueue([alarm], now: queuedAt) == [alarm])
precondition(alarmQueue.containsAcknowledgement)
precondition(alarmQueue.dequeue(now: queuedAt, acknowledgementOnly: true) == alarm)
precondition(alarmQueue.enqueue([titleOnly, duo], now: queuedAt.addingTimeInterval(60), awaitingAcknowledgement: true) == [titleOnly, duo])
precondition(alarmQueue.configure(capacity: 1, maximumAge: 30, now: queuedAt.addingTimeInterval(3600)).isEmpty)
precondition(alarmQueue.dequeue(now: queuedAt.addingTimeInterval(3600)) == notification)
precondition(alarmQueue.dequeue(now: queuedAt.addingTimeInterval(3600)) == titleOnly)
precondition(alarmQueue.dequeue(now: queuedAt.addingTimeInterval(3600)) == duo)
precondition(alarmQueue.dequeue(now: queuedAt.addingTimeInterval(3600)) == nil)
precondition(alarmQueue.enqueue([alarm], now: queuedAt) == [alarm])
precondition(alarmQueue.clear(keepingAcknowledgements: true).isEmpty)
precondition(alarmQueue.dequeue(now: queuedAt.addingTimeInterval(3600)) == alarm)
print("PASS: manual acknowledgement bypasses capacity/expiry and retained notifications preserve FIFO.")

// Source badges survive restarts and never reset per-app preferences.
let oldCatalogueJSON = """
[{"id":"example.app","name":"Example","identifiers":["example.app"],"enabled":false,"previewHidden":true}]
"""
var badgeCatalogue = IslandNotificationAppCatalog(data: Data(oldCatalogueJSON.utf8))
precondition(badgeCatalogue.apps.count == 1)
precondition(badgeCatalogue.apps[0].receivedRemoteNotification == nil)
let mirroredExample = IslandNotification(id: "remote-example", appIdentifier: "example.app", title: nil, body: nil, date: Date())
precondition(badgeCatalogue.recordRemoteSources([mirroredExample]))
precondition(!badgeCatalogue.recordRemoteSources([mirroredExample]))
precondition(badgeCatalogue.apps[0].receivedRemoteNotification == true)
precondition(!badgeCatalogue.apps[0].enabled && badgeCatalogue.apps[0].hidesPreview)
precondition(!badgeCatalogue.recordRemoteSources([duo]))
let restoredBadgeCatalogue = IslandNotificationAppCatalog(data: badgeCatalogue.encoded())
precondition(restoredBadgeCatalogue.apps == badgeCatalogue.apps)
let fakeResolve: (IslandNotification) -> IslandNotificationAppIdentity = {
    .init(id: $0.appIdentifier, name: "Example", identifiers: [$0.appIdentifier], url: nil)
}
var freshBadgeCatalogue = IslandNotificationAppCatalog()
precondition(freshBadgeCatalogue.record([duo], resolve: fakeResolve))
precondition(freshBadgeCatalogue.apps[0].receivedRemoteNotification == true)
precondition(freshBadgeCatalogue.record([notification], resolve: fakeResolve))
precondition(freshBadgeCatalogue.apps.first(where: { $0.id == notification.appIdentifier })?.receivedRemoteNotification == nil)
precondition(freshBadgeCatalogue.record([mirroredExample], resolve: fakeResolve))
precondition(freshBadgeCatalogue.apps.first(where: { $0.id == notification.appIdentifier })?.receivedRemoteNotification == true)
print("PASS: legacy catalogue decoding, mirrored source flags, persistence and preference preservation.")
