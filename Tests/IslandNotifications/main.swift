// Synthetic notification tests: no real notification database, system permission or AX window is touched.
// xcrun swiftc -module-cache-path /tmp/dynamichelper-swift-module-cache DynamicHelper/componet/IslandNotifications/{IslandNotificationFileWatcher,NativeNotificationBannerManager,IslandNotificationReader,IslandNotificationAppCatalog,IslandNotificationQueue,IslandNotificationPreferences}.swift Tests/IslandNotifications/main.swift -o /tmp/dynamichelper-notification-tests && /tmp/dynamichelper-notification-tests
import Foundation
import CoreServices

precondition(IslandNotificationPreferences.watchdogInterval(watcherHealthy: true, nativeHiding: true) == 1)
precondition(IslandNotificationPreferences.watchdogInterval(watcherHealthy: false, nativeHiding: true) == 1)
precondition(IslandNotificationPreferences.watchdogInterval(watcherHealthy: true, nativeHiding: false) == 5)
precondition(IslandNotificationPreferences.watchdogInterval(watcherHealthy: false, nativeHiding: false) == 2)
print("PASS: adaptive notification watchdog policy.")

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
var queue = IslandNotificationQueue()
queue.enqueue([notification, notification])
precondition(queue.dequeue() == notification)
precondition(queue.dequeue() == nil)
print("PASS: event classification, SHM exclusion, source filtering, dropped/root events, strict banner matching, localized sources, truncated fields, off-screen geometry, hidden-preview safety and queue deduplication.")
