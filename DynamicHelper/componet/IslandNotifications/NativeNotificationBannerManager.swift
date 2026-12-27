// Optional, reversible native banner hiding. Never dismisses notifications or alters their database.
// Accessibility queries run on a private serial queue after the notification is admitted to the island FIFO.
import AppKit
import ApplicationServices

struct NativeBannerMatch {
    let appNames: Set<String>
    let title: String?
    let body: String?
    let isRemote: Bool
    let sourceIDs: Set<String>

    static func normalized(_ text: String) -> String {
        // Native AX strings may add bidi controls, a presentation selector, or a
        // zero-width separator that isn't present in the stored notification.
        let ignored: Set<UInt32> = [0x200B, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D,
                                    0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0xFE0E, 0xFE0F, 0xFEFF]
        let clean = String(String.UnicodeScalarView(text.unicodeScalars.filter { !ignored.contains($0.value) }))
        return clean.precomposedStringWithCanonicalMapping.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func nonempty(_ text: String?) -> String? {
        guard let text else { return nil }
        let result = normalized(text)
        return result.isEmpty ? nil : result
    }

    init?(notification: IslandNotification, appNames: [String]) {
        // A hidden preview has no safely correlatable content.
        title = Self.nonempty(notification.title)
        body = Self.nonempty(notification.body)
        let remote = notification.id.hasPrefix("remote-")
        isRemote = remote
        sourceIDs = Set(IslandNotificationAppIdentity.identifiers(for: notification).compactMap(Self.safeBundleID))
        guard title != nil || body != nil else { return nil }
        let names = appNames + (notification.sourceDisplayName.map { [$0] } ?? [])
        let genericLabels: Set<String> = ["iphone", "ipad", "apple watch", "通知", "跨裝置通知", "notification", "unknown"]
        self.appNames = Set(names.map { Self.normalized($0).lowercased() }.filter {
            !$0.isEmpty && (!remote || !genericLabels.contains($0))
        })
        if self.appNames.isEmpty { return nil }
    }

    // Explicit bundle-ID aliases for localized companion-app labels, never a
    // generic substring or content-only match.
    static func sourceAliases(for identifiers: [String]) -> [String] {
        let known = Set(identifiers.map { IslandNotificationAppIdentity.normalize($0).lowercased() })
        if known.contains("com.duolingo.duolingomobile") {
            return ["Duolingo", "多鄰國", "多邻国"]
        }
        return []
    }

    static func safeBundleID(_ value: String) -> String? {
        let normalized = IslandNotificationAppIdentity.normalize(Self.normalized(value)).lowercased()
        guard normalized.count <= 150, normalized.contains("."),
              normalized.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
              }) else { return nil }
        return normalized
    }

    // Companion banners may prepend or append a device-origin label. Only accept
    // known wrappers directly adjacent to the complete app name (never a substring).
    private static let phonePrefixes = [
        "from iphone:", "from iphone,", "iphone:", "iphone：", "iphone，", "iphone · ",
        "來自 iphone：", "來自 iphone，", "来自 iphone：", "来自 iphone，",
        "iphone 上的 ", "iphone 上的", "來自 iphone 的 ", "来自 iphone 的 "
    ]
    private static let phoneSuffixes = [
        "(iphone)", "（iphone）", "· iphone", "from iphone",
        "來自 iphone", "来自 iphone", "iphone 上的通知"
    ]
    private static let sourceSeparators = ",，、:：;；·"

    private func sourceRemainder(_ value: String) -> String? {
        let text = Self.normalized(value)
        var variants = [text]
        if isRemote {
            let lower = text.lowercased()
            for prefix in Self.phonePrefixes where lower.hasPrefix(prefix) {
                variants.append(String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces))
            }
        }
        for candidate in variants {
            let lower = candidate.lowercased()
            for app in appNames.sorted(by: { $0.count > $1.count }) where lower.hasPrefix(app) {
                let rest = String(candidate.dropFirst(app.count)).trimmingCharacters(in: .whitespaces)
                if rest.isEmpty { return "" }
                if let separator = rest.first, Self.sourceSeparators.contains(separator) {
                    return Self.normalized(String(rest.dropFirst()))
                }
                if isRemote {
                    for suffix in Self.phoneSuffixes where rest.lowercased().hasPrefix(suffix) {
                        let remaining = String(rest.dropFirst(suffix.count)).trimmingCharacters(in: .whitespaces)
                        if remaining.isEmpty { return "" }
                        if let separator = remaining.first, Self.sourceSeparators.contains(separator) {
                            return Self.normalized(String(remaining.dropFirst()))
                        }
                    }
                }
            }
        }
        return nil
    }

    func matchesSource(_ value: String) -> Bool {
        if let bundleID = Self.safeBundleID(value), sourceIDs.contains(bundleID) { return true }
        return sourceRemainder(value) != nil
    }

    struct Fields {
        var titles: [String] = []
        var subtitles: [String] = []
        var bodies: [String] = []
        var staticTexts: [String] = []
        var descriptions: [String] = []

        var identified: [String] { titles + subtitles + bodies }
        var visible: [String] { identified + staticTexts }
    }

    enum Evidence {
        case none, exact, truncated
    }

    private func evidence(_ expected: String, _ actual: String) -> Evidence {
        if expected == actual { return .exact }
        // The database reader intentionally limits each field to 250 characters.
        if expected.count >= 240, actual.count > expected.count, actual.hasPrefix(expected) {
            return .truncated
        }
        // The system may explicitly ellipsize a long body. Require a generous
        // shared prefix and an independent exact match for the other field.
        var prefix = actual
        if prefix.hasSuffix("…") { prefix.removeLast() }
        else if prefix.hasSuffix("...") { prefix.removeLast(3) }
        else { return .none }
        prefix = Self.normalized(prefix)
        return prefix.count >= 20 && expected.count > prefix.count && expected.hasPrefix(prefix) ? .truncated : .none
    }

    private func cleanContent(_ values: [String]) -> [String] {
        values.compactMap(Self.nonempty)
    }

    // Exact per-field matches are intentionally independent of AX identifier.
    // Some notifications place the DB title in subtitle, and expose body as an
    // unnamed static text. Both nonempty DB fields must be accounted for.
    func matchesContent(fields: Fields) -> Bool {
        let identified = cleanContent(fields.identified)
        let visible = cleanContent(fields.visible)
        let expected = [title, body].compactMap { $0 }
        guard !expected.isEmpty else { return false }

        if expected.count == 1, let only = expected.first {
            // A single field supplies less evidence. Ignore the app label itself,
            // but never hide another notification with conflicting identified text.
            let content = identified.filter { !appNames.contains($0.lowercased()) }
            if !content.isEmpty {
                return content.contains { evidence(only, $0) == .exact } &&
                    content.allSatisfy { evidence(only, $0) == .exact }
            }
            let unnamed = visible.filter { !appNames.contains($0.lowercased()) }
            return Set(unnamed).count == 1 && unnamed.first == only
        }

        let first = expected[0], second = expected[1]
        // Matched fields must come from distinct pieces (not a single generic title).
        for i in visible.indices {
            let firstEvidence = evidence(first, visible[i])
            guard firstEvidence != .none else { continue }
            for j in visible.indices where i != j {
                let secondEvidence = evidence(second, visible[j])
                if secondEvidence != .none && (firstEvidence == .exact || secondEvidence == .exact) {
                    return true
                }
            }
        }

        // AX can expose the title and body together as one static text.
        for separator in [" ", ", ", "，", "， ", ": ", "：", "： ", " · "] {
            if visible.contains(first + separator + second) || visible.contains(second + separator + first) {
                return true
            }
        }

        // Last resort: a source-confirmed accessibility description can contain both
        // fields as one localized announcement. Require non-overlapping whole fields.
        // No fuzzy substring/sender-only matching, and never search unrelated windows.
        for description in fields.descriptions {
            guard let payload = sourceDescriptionPayload(description) else { continue }
            if let firstRange = delimitedRange(first, in: payload),
               let secondRange = delimitedRange(second, in: payload),
               !firstRange.overlaps(secondRange) { return true }
        }
        return false
    }

    func hasConflictingVisibleContent(_ fields: Fields) -> Bool {
        let visible = cleanContent(fields.identified).filter { !appNames.contains($0.lowercased()) }
        let expected = [title, body].compactMap { $0 }
        guard !visible.isEmpty else { return false }
        // During native exit, AX may expose only part of the original text.
        // Don't treat missing fields alone as proof that the host was recycled.
        if visible.count < expected.count {
            return !visible.contains { value in expected.contains { evidence($0, value) != .none } }
        }
        return !matchesContent(fields: fields)
    }

    func matchesContent(title: String?, body: String?) -> Bool {
        matchesContent(fields: Fields(titles: [title].compactMap { $0 }, bodies: [body].compactMap { $0 }))
    }

    private func sourceDescriptionPayload(_ value: String) -> String? {
        guard let remainder = sourceRemainder(value), !remainder.isEmpty else { return nil }
        return remainder
    }

    private func delimitedRange(_ needle: String, in haystack: String) -> Range<String.Index>? {
        guard !needle.isEmpty else { return nil }
        var start = haystack.startIndex
        while let range = haystack.range(of: needle, range: start..<haystack.endIndex) {
            let left = range.lowerBound == haystack.startIndex ||
                haystack[haystack.index(before: range.lowerBound)].isWhitespace ||
                ",，、:：;；·".contains(haystack[haystack.index(before: range.lowerBound)])
            let right = range.upperBound == haystack.endIndex ||
                haystack[range.upperBound].isWhitespace || ",，、:：;；·".contains(haystack[range.upperBound])
            if left && right { return range }
            guard range.upperBound < haystack.endIndex else { return nil }
            start = haystack.index(after: range.lowerBound)
        }
        return nil
    }

    // Metadata only: lengths, field counts and match booleans, never notification text.
    func diagnostic(_ fields: Fields) -> String {
        func lengths(_ values: [String]) -> String {
            let counts = cleanContent(values).prefix(5).map { String($0.count) }
            return counts.isEmpty ? "-" : counts.joined(separator: "/")
        }
        func matched(_ value: String?) -> String {
            guard let value else { return "-" }
            return cleanContent(fields.visible).contains { evidence(value, $0) != .none } ? "Y" : "N"
        }
        return "DB T=\(title?.count ?? 0) B=\(body?.count ?? 0)；AX T=\(lengths(fields.titles)) S=\(lengths(fields.subtitles)) B=\(lengths(fields.bodies)) text=\(fields.staticTexts.count) desc=\(fields.descriptions.count)；T/B match=\(matched(title))/\(matched(body))"
    }

    func matches(appName: String, title: String?, body: String?) -> Bool {
        matchesSource(appName) && matchesContent(title: title, body: body)
    }

    // AXPosition is the upper-left in global display coordinates (including negative coordinates).
    // Verify a move using the actual window frame, not an arbitrary negative-coordinate threshold.
    static func outsideDisplays(position: CGPoint, size: CGSize?, displays: [CGRect]) -> Bool {
        guard !displays.isEmpty else { return false }
        if let size, size.width > 0, size.height > 0 {
            return !displays.contains { $0.intersects(CGRect(origin: position, size: size)) }
        }
        // Without an AX size, use a generous margin; otherwise fail open.
        let union = displays.reduce(CGRect.null) { $0.union($1) }
        return position.x < union.minX - 8000 || position.y < union.minY - 8000
    }
}

// Structural AX classification only; unlike the matching policy, this never
// inspects notification text. A stack marker alone does not establish that
// the window is a banner; at least one actual banner/alert node is required.
enum NativeBannerTreePolicy {
    enum Marker { case banner, drawer, stack, other }

    static func marker(subrole: String, identifier: String) -> Marker {
        if subrole == "AXNotificationCenterBanner" || subrole == "AXNotificationCenterAlert" { return .banner }
        let label = (subrole + " " + identifier).lowercased()
        if label.contains("notificationcenterlist") || label.contains("notificationcenterpanel") ||
            label.contains("notificationcenterhistory") || label.contains("notificationcenternotificationlist") {
            return .drawer
        }
        if label.contains("alertstack") { return .stack }
        return .other
    }

    static func canHideAll(bannerCount: Int, containsDrawer: Bool, complete: Bool) -> Bool {
        complete && !containsDrawer && bannerCount > 0
    }
}

final class NativeNotificationBannerManager {
    private let queue = DispatchQueue(label: "DynamicHelper.NativeNotificationBanner", qos: .userInitiated)
    private let onStatus: (String) -> Void

    // Each admitted notification owns its own short-lived search and parking lease.
    // Finishing one compact preview must never restore another native banner.
    private final class Session {
        let id: String
        let match: NativeBannerMatch
        let searchDeadline: Date
        let displays: [CGRect]
        var parked: Parked?
        var restoreDeadline: Date
        var misses = 0
        var completed = false
        var lastContentCheck = Date.distantPast
        var lastReason = "尚未找到原生橫幅"
        var lastReasonRank = 0
        var sourceDiagnostics = Set<String>()

        init(id: String, match: NativeBannerMatch, displays: [CGRect], now: Date) {
            self.id = id
            self.match = match
            self.displays = displays
            self.searchDeadline = now.addingTimeInterval(4)
            self.restoreDeadline = now.addingTimeInterval(22)
        }
    }

    private struct Parked {
        let window: AXUIElement
        let banner: AXUIElement
        let bannerID: String?
        let origin: CGPoint
        let hiddenOrigin: CGPoint
        let pid: pid_t
        let retryCount: Int
    }
    private struct Candidate {
        let window: AXUIElement
        let banner: AXUIElement
        let identifier: String?
    }
    private enum MatchResult: Equatable {
        case matched
        case unknownSource
        case wrongSource
        case content(String)
        case structure

        var message: String {
            switch self {
            case .matched: return "內容匹配"
            case .unknownSource: return "無法辨識原生通知來源"
            case .wrongSource: return "來源不匹配"
            case .content(let details): return "標題或內文不匹配（" + details + "）"
            case .structure: return "無法取得完整通知內容"
            }
        }
    }
    private enum WindowResult {
        case banner(Candidate)
        case ignored
        case drawer
        case stack
        case unknown
    }

    private final class AllLease {
        let window: AXUIElement
        let pid: pid_t
        var origin: CGPoint
        var hiddenOrigin: CGPoint
        var lastBannerSeen: Date
        var misses = 0
        init(window: AXUIElement, pid: pid_t, origin: CGPoint, hiddenOrigin: CGPoint, lastBannerSeen: Date) {
            self.window = window
            self.pid = pid
            self.origin = origin
            self.hiddenOrigin = hiddenOrigin
            self.lastBannerSeen = lastBannerSeen
        }
    }

    private var allLeases: [AllLease] = []
    private var allDisplays: [CGRect] = []
    private var allTimer: DispatchSourceTimer?
    private var allFast = false
    private var allBurstUntil = Date.distantPast
    private var sessions: [Session] = []
    private var timer: DispatchSourceTimer?
    private var lastReported = ""
    private var inspectedSubroles = Set<String>()
    private var inspectedNodeCount = 0
    private let centerBundleID = "com.apple.notificationcenterui"

    init(onStatus: @escaping (String) -> Void = { _ in }) { self.onStatus = onStatus }

    private func report(_ message: String) {
        // Only static failure codes and counts; never log app names, identifiers, title or body.
        guard lastReported != message else { return }
        lastReported = message
        #if DEBUG
        print("[DH-NATIVE-BANNER] \(message)")
        #endif
        DispatchQueue.main.async { [onStatus] in onStatus(message) }
    }

    private func noteFailure(_ session: Session, _ message: String, rank: Int) {
        guard rank >= session.lastReasonRank else { return }
        session.lastReasonRank = rank
        session.lastReason = message
        report(message)
    }

    // Unconditional mode tracks only verified notification-shaped AX windows.
    // No title, body, app identity or delivered-notification ID is consulted.
    func setHideAll(_ enabled: Bool) {
        let displays = enabled ? NSScreen.screens.compactMap { screen -> CGRect? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return CGDisplayBounds(CGDirectDisplayID(number.uint32Value))
        } : []
        queue.async { [weak self] in
            guard let self else { return }
            guard enabled, !displays.isEmpty else {
                self.stopHideAll(reason: "全部隱藏停止")
                return
            }
            guard AXIsProcessTrusted() else {
                self.stopHideAll(reason: "輔助使用權限失效")
                self.report("未授權輔助使用")
                return
            }
            if self.allTimer == nil {
                self.finishAll(reason: "切換為全部隱藏")
                self.allDisplays = displays
                self.report("全部隱藏模式已啟用（不比對來源或內文）")
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.setEventHandler { [weak self] in self?.scanAll() }
                timer.schedule(deadline: .now(), repeating: .milliseconds(250), leeway: .milliseconds(15))
                self.allTimer = timer
                self.allFast = false
                timer.resume()
            } else if self.allDisplays != displays {
                // Display changes may make the saved coordinates invalid.
                self.releaseAllWindows(reason: "顯示器配置已變更")
                self.allDisplays = displays
            }
        }
    }

    func wakeHideAll() {
        queue.async { [weak self] in
            guard let self, self.allTimer != nil else { return }
            self.allBurstUntil = Date().addingTimeInterval(2)
            self.setAllScanSpeed(fast: true)
        }
    }

    private func setAllScanSpeed(fast: Bool) {
        guard let allTimer, allFast != fast else { return }
        allFast = fast
        allTimer.schedule(deadline: .now(), repeating: .milliseconds(fast ? 65 : 250),
                          leeway: .milliseconds(fast ? 5 : 15))
    }

    private func stopHideAll(reason: String) {
        allTimer?.cancel()
        allTimer = nil
        allFast = false
        allBurstUntil = .distantPast
        releaseAllWindows(reason: reason)
        allDisplays = []
    }

    private func releaseAllWindows(reason: String) {
        for lease in allLeases { releaseAllWindow(lease, reason: reason) }
    }

    private func releaseAllWindow(_ lease: AllLease, reason: String) {
        // A parked host is only restored if it remains at the position we set.
        if let current = point(lease.window),
           abs(current.x - lease.hiddenOrigin.x) < 2, abs(current.y - lease.hiddenOrigin.y) < 2 {
            if move(lease.window, to: lease.origin) == .success {
                report("全部隱藏：已恢復原生視窗（\(reason)）")
            }
        }
        allLeases.removeAll { $0 === lease }
    }

    private func scanAll() {
        guard allTimer != nil else { return }
        guard AXIsProcessTrusted() else {
            stopHideAll(reason: "輔助使用權限失效")
            report("輔助使用權限已失效")
            return
        }
        guard let center = NSRunningApplication.runningApplications(withBundleIdentifier: centerBundleID).first else {
            // AX references from a terminated process cannot be restored.
            allLeases.removeAll()
            setAllScanSpeed(fast: false)
            return
        }
        let pid = center.processIdentifier
        allLeases.removeAll { $0.pid != pid }
        if center.isActive {
            releaseAllWindows(reason: "通知中心正在操作")
            setAllScanSpeed(fast: false)
            return
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return }
        guard windows.count <= 16 else {
            releaseAllWindows(reason: "原生視窗過多")
            return
        }

        inspectedSubroles.removeAll(keepingCapacity: true)
        inspectedNodeCount = 0
        var inspected: [(AXUIElement, WindowResult)] = []
        let inspectionDeadline = Date().addingTimeInterval(0.9)
        for window in windows {
            guard Date() < inspectionDeadline else { return }
            // In all mode inspect every branch before accepting a stack, so a
            // history drawer containing notification rows is never moved.
            inspected.append((window, inspect(window, allowStack: true)))
        }
        if inspected.contains(where: { if case .drawer = $0.1 { return true }; return false }) {
            releaseAllWindows(reason: "通知中心面板開啟")
            setAllScanSpeed(fast: false)
            return
        }
        let now = Date()
        for lease in allLeases {
            guard let current = point(lease.window) else {
                lease.misses += 1
                if lease.misses >= 12 {
                    // The notification window disappeared on its own; do not
                    // restore it and accidentally replay the exit animation.
                    releaseAllWindow(lease, reason: "原生橫幅已離場")
                }
                continue
            }
            lease.misses = 0
            let size = windowSize(lease.window)
            let outside = NativeBannerMatch.outsideDisplays(position: current, size: size, displays: allDisplays)
            let listed = inspected.first { CFEqual($0.0, lease.window) }?.1
            switch listed {
            case .banner?, .stack?:
                lease.lastBannerSeen = now
                if !outside {
                    // The OS may move its reused host back on-screen. We can
                    // park it again without needing the old message identity.
                    if let hidden = hideAllWindow(lease.window, from: current, size: size) {
                        lease.origin = current
                        lease.hiddenOrigin = hidden
                        report("全部隱藏：原生橫幅被移回，已重新隱藏")
                    }
                }
            case .drawer?:
                releaseAllWindow(lease, reason: "通知中心面板開啟")
            default:
                if !outside || now.timeIntervalSince(lease.lastBannerSeen) >= 12 {
                    // An empty/unknown off-screen host can be normal during exit.
                    // Release it once no banner has been observed for a while.
                    releaseAllWindow(lease, reason: "原生橫幅生命週期結束")
                }
            }
        }

        for (window, result) in inspected {
            switch result {
            case .banner, .stack:
                guard allLeases.count < 16,
                      !allLeases.contains(where: { CFEqual($0.window, window) }),
                      let original = point(window) else { continue }
                let size = windowSize(window)
                guard !NativeBannerMatch.outsideDisplays(position: original, size: size, displays: allDisplays),
                      let hidden = hideAllWindow(window, from: original, size: size) else { continue }
                allLeases.append(AllLease(window: window, pid: pid, origin: original,
                                          hiddenOrigin: hidden, lastBannerSeen: now))
                // Per-window success log, no notification contents inspected.
                lastReported = ""
                report("全部隱藏：已隱藏原生通知橫幅（追蹤 \(allLeases.count) 個視窗）")
            default: continue
            }
        }
        // Fast monitoring while a banner is alive or during an AX event burst;
        // light fallback polling catches notifications that emit no AX event.
        let active = allLeases.contains { now.timeIntervalSince($0.lastBannerSeen) < 1.0 }
        setAllScanSpeed(fast: active || now < allBurstUntil)
    }

    private func hideAllWindow(_ window: AXUIElement, from original: CGPoint, size: CGSize?) -> CGPoint? {
        let bounds = allDisplays.reduce(CGRect.null) { $0.union($1) }
        guard !bounds.isNull else { return nil }
        let hidden = CGPoint(x: bounds.minX - 10000, y: bounds.minY - 10000)
        let result = move(window, to: hidden)
        guard result == .success else {
            report("全部隱藏：macOS 拒絕移動橫幅（AX \(result.rawValue)）")
            return nil
        }
        guard let position = point(window),
              NativeBannerMatch.outsideDisplays(position: position, size: size, displays: allDisplays) else {
            _ = move(window, to: original)
            report("全部隱藏：macOS 未將橫幅移出螢幕")
            return nil
        }
        return position
    }

    func present(_ notification: IslandNotification) {
        present([notification])
    }

    func present(_ notifications: [IslandNotification]) {
        guard !notifications.isEmpty else { return }
        let displays = NSScreen.screens.compactMap { screen -> CGRect? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return CGDisplayBounds(CGDirectDisplayID(number.uint32Value))
        }
        let requests = notifications.prefix(32).compactMap { notification -> (IslandNotification, NativeBannerMatch?, Bool)? in
            let age = Date().timeIntervalSince(notification.date)
            guard age >= -2, age <= 9 else { return nil }
            let identity = IslandNotificationAppIdentity.resolve(notification)
            let names = [identity.name] + identity.identifiers + identity.identifiers.flatMap {
                NSRunningApplication.runningApplications(withBundleIdentifier: $0).compactMap(\.localizedName)
            } + (identity.url.flatMap { Bundle(url: $0) }.flatMap { bundle in
                ["CFBundleName", "CFBundleDisplayName"].compactMap { bundle.object(forInfoDictionaryKey: $0) as? String }
            } ?? []) + NativeBannerMatch.sourceAliases(for: identity.identifiers)
            let hasSource = identity.url != nil || identity.identifiers.contains { UUID(uuidString: $0) == nil && $0.contains(".") }
                || (notification.id.hasPrefix("remote-") && NativeBannerMatch.nonempty(notification.sourceDisplayName) != nil)
            return (notification, NativeBannerMatch(notification: notification, appNames: names), hasSource)
        }
        guard !requests.isEmpty else { return }
        // Register a whole delivery batch before scanning so indistinguishable
        // entries in that batch cannot claim the same native banner.
        queue.async { [weak self] in
            guard let self, self.allTimer == nil else { return }
            guard AXIsProcessTrusted() else { self.report("未授權輔助使用"); return }
            guard !displays.isEmpty else { self.report("無法取得顯示器位置"); return }
            for (notification, match, hasSource) in requests {
                guard !self.sessions.contains(where: { $0.id == notification.id }) else { continue }
                guard self.sessions.count < 12 else { self.report("原生橫幅追蹤已滿，保留其他通知"); break }
                guard hasSource else { self.report("跨裝置通知來源無法確認"); continue }
                guard let match else { self.report("沒有可匹配的通知內容，請確認預覽設定"); continue }
                let now = Date()
                let age = now.timeIntervalSince(notification.date)
                guard age >= -2, age <= 9 else { continue }
                self.sessions.append(Session(id: notification.id, match: match, displays: displays, now: now))
                self.report("正在尋找相符的原生橫幅（通知年齡約 \(max(0, Int(age * 1000))) ms，追蹤 \(self.sessions.count) 則）")
            }
            if !self.sessions.isEmpty { self.startTimer() }
        }
    }

    func cancel(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        queue.async { [weak self] in
            guard let self else { return }
            for session in self.sessions.filter({ ids.contains($0.id) }) {
                self.finish(session, reason: "通知取消／移出佇列")
            }
        }
    }

    func end(id: String? = nil) {
        queue.async { [weak self] in
            guard let self else { return }
            if let id {
                // onChange follows natural completion. Keep the native banner parked
                // until macOS expires it, not until the compact preview disappears.
                if let session = self.sessions.first(where: { $0.id == id }), !session.completed {
                    self.finish(session, reason: "小窗提前結束")
                }
            } else {
                self.stopHideAll(reason: "通知功能停止")
                self.finishAll(reason: "通知功能停止")
            }
        }
    }

    func complete(id: String) {
        queue.async { [weak self] in
            self?.sessions.first(where: { $0.id == id })?.completed = true
        }
    }

    func stopSynchronously() {
        queue.sync {
            stopHideAll(reason: "程式結束")
            finishAll(reason: "程式結束")
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.scan() }
        // Short interval only during active searches/leases. A serial timer
        // coalesces slow AX work rather than launching overlapping AX requests.
        timer.schedule(deadline: .now(), repeating: .milliseconds(80), leeway: .milliseconds(10))
        self.timer = timer
        timer.resume()
    }

    private func finishAll(reason: String) {
        for session in sessions { finish(session, reason: reason) }
    }

    private func finish(_ session: Session, reason: String) {
        if let parked = session.parked {
            // Restore only our own off-screen position; never override OS/user movement.
            if let current = point(parked.window), abs(current.x - parked.hiddenOrigin.x) < 2,
               abs(current.y - parked.hiddenOrigin.y) < 2 {
                if move(parked.window, to: parked.origin) == .success {
                    report("已恢復原生視窗（\(reason)）")
                }
            } else if reason == "原生橫幅已離場" {
                report("原生橫幅已離場，不需恢復")
            }
        }
        sessions.removeAll { $0 === session }
        if sessions.isEmpty {
            timer?.cancel()
            timer = nil
        }
    }

    private func scan() {
        guard !sessions.isEmpty else { timer?.cancel(); timer = nil; return }
        guard AXIsProcessTrusted() else { report("輔助使用權限已失效"); finishAll(reason: "權限失效"); return }
        let now = Date()
        for session in sessions {
            if session.parked == nil, now >= session.searchDeadline {
                report(session.lastReason)
                finish(session, reason: "搜尋逾時")
            } else if session.parked != nil, now >= session.restoreDeadline {
                // Persistent alerts / system window reuse must never stay hidden indefinitely.
                finish(session, reason: "原生橫幅安全期限")
            }
        }
        guard !sessions.isEmpty else { return }
        guard let center = NSRunningApplication.runningApplications(withBundleIdentifier: centerBundleID).first else {
            for session in sessions where session.parked == nil {
                noteFailure(session, "找不到通知中心處理程序", rank: 1)
            }
            return
        }
        if center.isActive {
            report("通知中心正在操作，保留原生視窗")
            finishAll(reason: "通知中心正在操作")
            return
        }
        let app = AXUIElementCreateApplication(center.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.15)
        let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        guard windows.count <= 16 else {
            finishAll(reason: "原生通知視窗過多")
            return
        }

        // A single scan evaluates each AX window once. A lease must not block
        // unrelated notifications in different windows, nor hide a recycled host.
        inspectedSubroles.removeAll(keepingCapacity: true)
        inspectedNodeCount = 0
        var inspected: [(AXUIElement, WindowResult)] = []
        let scanDeadline = Date().addingTimeInterval(1.1)
        for window in windows {
            guard Date() < scanDeadline else { return }
            inspected.append((window, inspect(window)))
        }
        if inspected.contains(where: { if case .drawer = $0.1 { return true }; return false }) {
            finishAll(reason: "通知中心面板開啟")
            return
        }
        for session in sessions {
            guard let parked = session.parked else { continue }
            let result = inspected.first { CFEqual($0.0, parked.window) }?.1
            monitorParked(parked, session: session, pid: center.processIdentifier, listedResult: result)
        }

        let waiting = sessions.filter { $0.parked == nil && Date() < $0.searchDeadline }
        guard !waiting.isEmpty else { return }
        var pairs: [(Session, Candidate)] = []
        for (_, result) in inspected {
            guard case .banner(let candidate) = result,
                  !sessions.contains(where: { session in
                      session.parked.map { CFEqual($0.window, candidate.window) } ?? false
                  }) else { continue }
            guard let evidence = readEvidence(candidate.banner) else { continue }
            for session in waiting {
                let result = match(evidence, session.match)
                if result == .matched {
                    pairs.append((session, candidate))
                } else {
                    #if DEBUG
                    if (result == .wrongSource || result == .unknownSource), session.sourceDiagnostics.count < 3 {
                        let detail = sourceDiagnostic(evidence, session.match)
                        if session.sourceDiagnostics.insert(detail).inserted {
                            print("[DH-NATIVE-BANNER] 來源診斷：\(detail)")
                        }
                    }
                    #endif
                    noteFailure(session, result.message, rank: 3)
                }
            }
        }
        for session in waiting {
            let matches = pairs.filter { $0.0 === session }
            if matches.count > 1 {
                noteFailure(session, "多個橫幅內容相同，保留原樣", rank: 4)
                continue
            }
            if let candidate = matches.first?.1 {
                // A single native banner must be attributable to exactly one admitted entry.
                guard pairs.filter({ CFEqual($0.1.window, candidate.window) }).count == 1 else {
                    noteFailure(session, "多則佇列通知對應同一橫幅，保留原樣", rank: 4)
                    continue
                }
                park(candidate, session: session, pid: center.processIdentifier)
            } else if pairs.isEmpty && !inspected.contains(where: { if case .banner = $0.1 { return true }; return false }) {
                let roles = inspectedSubroles.sorted().prefix(8).joined(separator: ",")
                noteFailure(session, "找不到可辨識的原生橫幅（視窗數：\(windows.count)，AX 節點：\(inspectedNodeCount)，子類型：\(roles)）", rank: 2)
            }
        }
    }

    private func park(_ candidate: Candidate, session: Session, pid: pid_t) {
        guard Date() < session.searchDeadline, let original = point(candidate.window) else { return }
        let size = windowSize(candidate.window)
        guard !NativeBannerMatch.outsideDisplays(position: original, size: size, displays: session.displays) else { return }
        if let parked = moveOffscreen(candidate, session: session, pid: pid, original: original, size: size, retries: 0) {
            session.parked = parked
            // Keep the native lifetime independent of playback duration. Normal banners
            // disappear on their own; a safety deadline restores any persistent window.
            session.restoreDeadline = Date().addingTimeInterval(18)
            report("已隱藏原生通知橫幅（獨立追蹤至原生退場）")
        }
    }

    private func moveOffscreen(_ candidate: Candidate, session: Session, pid: pid_t,
                               original: CGPoint, size: CGSize?, retries: Int) -> Parked? {
        let bounds = session.displays.reduce(CGRect.null) { $0.union($1) }
        let hidden = CGPoint(x: bounds.minX - 10000, y: bounds.minY - 10000)
        let result = move(candidate.window, to: hidden)
        guard result == .success else {
            noteFailure(session, "macOS 拒絕移動橫幅（AX \(result.rawValue)）", rank: 5)
            return nil
        }
        guard let resulting = point(candidate.window),
              NativeBannerMatch.outsideDisplays(position: resulting, size: size, displays: session.displays) else {
            _ = move(candidate.window, to: original)
            noteFailure(session, "macOS 未將橫幅移出螢幕", rank: 5)
            return nil
        }
        return Parked(window: candidate.window, banner: candidate.banner, bannerID: candidate.identifier,
                      origin: original, hiddenOrigin: resulting, pid: pid, retryCount: retries)
    }

    private func monitorParked(_ parked: Parked, session: Session, pid: pid_t, listedResult: WindowResult?) {
        guard parked.pid == pid else { finish(session, reason: "通知中心已重新啟動"); return }
        guard let position = point(parked.window) else {
            session.misses += 1
            // AX can become briefly unavailable during the exit animation. Give it
            // time to expire instead of immediately undoing the move.
            if session.misses >= 16 { finish(session, reason: "原生橫幅已離場") }
            return
        }
        let size = windowSize(parked.window)
        let outside = NativeBannerMatch.outsideDisplays(position: position, size: size, displays: session.displays)
        if listedResult == nil && !outside {
            finish(session, reason: "視窗移回但無法驗證")
            return
        }
        switch listedResult ?? inspect(parked.window) {
        case .drawer, .stack:
            finish(session, reason: "原生視窗包含其他通知")
        case .ignored, .unknown:
            // An empty off-screen tree during exit is normal. Don't restore it
            // solely because its notification disappeared from AXWindows.
            if !outside { finish(session, reason: "原生橫幅結構已改變") }
            else { session.misses = 0 }
        case .banner(let candidate):
            let sameBanner: Bool
            if let old = parked.bannerID, let new = candidate.identifier { sameBanner = old == new }
            else { sameBanner = CFEqual(candidate.banner, parked.banner) }
            guard sameBanner else { finish(session, reason: "原生視窗已換成其他通知"); return }
            session.misses = 0
            // A reused AX host may keep the same ID. Even if its position is
            // unchanged, release it if new content is positively identified.
            if outside {
                // Geometry stays on the fast path; re-read content at a bounded rate.
                guard Date().timeIntervalSince(session.lastContentCheck) >= 0.3 else { return }
                session.lastContentCheck = Date()
                if let evidence = readEvidence(candidate.banner) {
                    let wrongExplicitSource = !evidence.explicitSources.isEmpty &&
                        !evidence.explicitSources.contains(where: session.match.matchesSource)
                    if match(evidence, session.match) != .matched &&
                        (wrongExplicitSource || session.match.hasConflictingVisibleContent(evidence.fields)) {
                        finish(session, reason: "原生視窗內容已換成其他通知")
                    }
                }
                return
            }
            guard parked.retryCount < 30,
                  let evidence = readEvidence(candidate.banner),
                  match(evidence, session.match) == .matched else {
                finish(session, reason: "視窗移回後無法安全重新隱藏")
                return
            }
            if let updated = moveOffscreen(candidate, session: session, pid: pid, original: position,
                                           size: size, retries: parked.retryCount + 1) {
                session.parked = updated
                report("原生橫幅被系統移回，已重新隱藏（\(updated.retryCount)）")
            } else {
                finish(session, reason: "重新隱藏失敗")
            }
        }
    }

    private func inspect(_ window: AXUIElement, allowStack: Bool = false) -> WindowResult {
        // Notification Center windows may share generic AX identifiers. Reject only
        // actual drawer/stack markers, not the generic "NotificationCenterWindow".
        let subrole = string(window, kAXSubroleAttribute)
        // Keep the window-level guard; a standard window could be the historical drawer.
        if allowStack && subrole == "AXStandardWindow" { return .drawer }
        guard subrole == "AXSystemDialog" || subrole == nil || subrole == "AXUnknown" else { return .ignored }
        let deadline = Date().addingTimeInterval(0.7)
        var pending: [(AXUIElement, Int)] = [(window, 0)]
        var banners: [AXUIElement] = []
        var stackMarker = false
        var visited = 0
        while let (element, depth) = pending.popLast() {
            visited += 1
            guard visited <= 120, depth <= 14, Date() < deadline else { return .unknown }
            let subrole = string(element, kAXSubroleAttribute) ?? ""
            inspectedNodeCount += 1
            inspectedSubroles.insert(safeSubrole(subrole))
            if NativeBannerTreePolicy.marker(subrole: subrole, identifier: "") == .banner {
                banners.append(element)
                if banners.count > 1 && !allowStack { return .stack }
                continue
            }
            let identifier = string(element, kAXIdentifierAttribute) ?? ""
            switch NativeBannerTreePolicy.marker(subrole: subrole, identifier: identifier) {
            case .drawer: return .drawer
            case .stack:
                if !allowStack { return .stack }
                stackMarker = true
            default: break
            }
            let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            pending.append(contentsOf: children.map { ($0, depth + 1) })
        }
        guard let banner = banners.first else { return .ignored }
        if allowStack && !NativeBannerTreePolicy.canHideAll(bannerCount: banners.count, containsDrawer: false, complete: true) {
            return .ignored
        }
        if allowStack && (banners.count > 1 || stackMarker) { return .stack }
        return .banner(Candidate(window: window, banner: banner, identifier: string(banner, kAXIdentifierAttribute)))
    }

    private func safeSubrole(_ value: String?) -> String {
        guard let value, value.hasPrefix("AX"), value.count <= 60,
              value.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) else { return "unknown" }
        return value
    }

    private struct BannerEvidence {
        let sources: [String]
        let explicitSources: [String]
        let bundleIDs: [String]
        let appLabels: [String]
        let fields: NativeBannerMatch.Fields
    }

    private func readEvidence(_ banner: AXUIElement) -> BannerEvidence? {
        var sources: [String] = []
        var explicitSources: [String] = []
        var bundleIDs: [String] = []
        var appLabels: [String] = []
        var fields = NativeBannerMatch.Fields()
        for key in ["AXAttributedDescription", kAXDescriptionAttribute, "AXApplicationBundleIdentifier", "AXBundleIdentifier"] {
            if let text = textValue(banner, key) {
                sources.append(text)
                if key == "AXAttributedDescription" || key == kAXDescriptionAttribute {
                    fields.descriptions.append(text)
                } else {
                    explicitSources.append(text)
                    if let id = NativeBannerMatch.safeBundleID(text) { bundleIDs.append(id) }
                }
            }
        }
        let deadline = Date().addingTimeInterval(0.9)
        var pending: [(AXUIElement, Int)] = [(banner, 0)]
        var visited = 0
        while let (element, depth) = pending.popLast() {
            visited += 1
            guard visited <= 100, depth <= 12, Date() < deadline else { return nil }
            let identifier = string(element, kAXIdentifierAttribute)?.lowercased() ?? ""
            let role = string(element, kAXRoleAttribute) ?? ""
            // Do not use reply buttons, inline text entry or action labels as content evidence.
            if [kAXButtonRole, kAXMenuButtonRole, kAXMenuRole, kAXTextFieldRole, kAXTextAreaRole].contains(role) {
                continue
            }
            let known = ["title", "subtitle", "body", "appname", "applicationname", "appdisplayname", "app", "application", "applicationbundleidentifier", "bundleidentifier", "sectionidentifier", "sourceappname", "sourceappdisplayname"].contains(identifier)
            if known || role == kAXStaticTextRole {
                // Keep every distinct AX text element, not just the last field
                // with a given identifier. Never collect action/control labels.
                let value = [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
                    .lazy.compactMap { NativeBannerMatch.nonempty(self.textValue(element, $0)) }.first
                if let value {
                    switch identifier {
                    case "title": fields.titles.append(value)
                    case "subtitle": fields.subtitles.append(value)
                    case "body": fields.bodies.append(value)
                    case "appname", "applicationname", "appdisplayname", "app", "application", "sourceappname", "sourceappdisplayname":
                        sources.append(value)
                        explicitSources.append(value)
                        if identifier != "app" && identifier != "application" { appLabels.append(value) }
                    case "applicationbundleidentifier", "bundleidentifier", "sectionidentifier":
                        if let id = NativeBannerMatch.safeBundleID(value) {
                            sources.append(id)
                            explicitSources.append(id)
                            bundleIDs.append(id)
                        }
                    default: fields.staticTexts.append(value)
                    }
                }
            }
            let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            pending.append(contentsOf: children.reversed().map { ($0, depth + 1) })
        }
        return BannerEvidence(sources: sources, explicitSources: explicitSources, bundleIDs: bundleIDs,
                              appLabels: appLabels, fields: fields)
    }

    private func match(_ evidence: BannerEvidence, _ expected: NativeBannerMatch) -> MatchResult {
        guard !evidence.sources.isEmpty else { return .unknownSource }
        guard evidence.sources.contains(where: expected.matchesSource) else { return .wrongSource }
        guard expected.matchesContent(fields: evidence.fields) else { return .content(expected.diagnostic(evidence.fields)) }
        return .matched
    }

    private func sourceDiagnostic(_ evidence: BannerEvidence, _ expected: NativeBannerMatch) -> String {
        // Only explicit app-name / bundle-ID fields, never AXDescription (it can
        // contain the entire private message). Do not log raw notification IDs.
        let names = evidence.appLabels.map(NativeBannerMatch.normalized).filter {
            !$0.isEmpty && $0.count <= 60 && $0.allSatisfy { $0.isLetter || $0.isNumber || $0.isWhitespace || ".-_()（）·".contains($0) }
        }
        let expectedIDs = expected.sourceIDs.sorted().prefix(4).joined(separator: ",")
        let observedIDs = Set(evidence.bundleIDs).sorted().prefix(4).joined(separator: ",")
        let labels = Set(names).sorted().prefix(4).joined(separator: ",")
        return "\(expected.isRemote ? "跨裝置" : "本機")；預期 Bundle=\(expectedIDs.isEmpty ? "-" : expectedIDs)；AX Bundle=\(observedIDs.isEmpty ? "-" : observedIDs)；AX App=\(labels.isEmpty ? "-" : labels)；來源欄位=\(evidence.sources.count)；\(expected.diagnostic(evidence.fields))"
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> Any? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func string(_ element: AXUIElement, _ name: String) -> String? {
        attribute(element, name) as? String
    }

    private func textValue(_ element: AXUIElement, _ name: String) -> String? {
        let value = attribute(element, name)
        return (value as? String) ?? (value as? NSAttributedString)?.string
    }

    private func point(_ element: AXUIElement) -> CGPoint? {
        guard let value = attribute(element, kAXPositionAttribute),
              CFGetTypeID(value as CFTypeRef) == AXValueGetTypeID() else { return nil }
        var result = CGPoint.zero
        guard AXValueGetValue(value as! AXValue, .cgPoint, &result) else { return nil }
        return result
    }

    private func windowSize(_ element: AXUIElement) -> CGSize? {
        guard let value = attribute(element, kAXSizeAttribute),
              CFGetTypeID(value as CFTypeRef) == AXValueGetTypeID() else { return nil }
        var result = CGSize.zero
        guard AXValueGetValue(value as! AXValue, .cgSize, &result) else { return nil }
        return result
    }

    private func move(_ element: AXUIElement, to position: CGPoint) -> AXError {
        var position = position
        guard let value = AXValueCreate(.cgPoint, &position) else { return .failure }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
    }
}
