// Optional, reversible native banner hiding. Never dismisses notifications or alters their database.
// Accessibility queries run on a private serial queue, during a committed island preview.
import AppKit
import ApplicationServices

struct NativeBannerMatch {
    let appNames: Set<String>
    let title: String?
    let body: String?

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
        guard title != nil || body != nil else { return nil }
        self.appNames = Set(appNames.map { Self.normalized($0).lowercased() }.filter { !$0.isEmpty })
        if self.appNames.isEmpty { return nil }
    }

    func matchesSource(_ value: String) -> Bool {
        let normalized = Self.normalized(value).lowercased()
        // AXAttributedDescription may contain the app name followed by localized punctuation.
        // Do not accept arbitrary substrings (e.g. Mail in Gmail).
        return appNames.contains { app in
            if normalized == app { return true }
            guard normalized.hasPrefix(app) else { return false }
            let rest = normalized.dropFirst(app.count).drop(while: { $0.isWhitespace })
            return rest.first.map { ",，、:：;；".contains($0) } ?? false
        }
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

    func matchesContent(title: String?, body: String?) -> Bool {
        matchesContent(fields: Fields(titles: [title].compactMap { $0 }, bodies: [body].compactMap { $0 }))
    }

    private func sourceDescriptionPayload(_ value: String) -> String? {
        let text = Self.normalized(value)
        let lower = text.lowercased()
        // Prefer longer names in case aliases share a prefix.
        for app in appNames.sorted(by: { $0.count > $1.count }) where lower.hasPrefix(app) {
            let remainder = text.dropFirst(app.count).drop(while: { $0.isWhitespace })
            guard let separator = remainder.first, ",，、:：;；".contains(separator) else { continue }
            return Self.normalized(String(remainder.dropFirst()))
        }
        return nil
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

final class NativeNotificationBannerManager {
    private let queue = DispatchQueue(label: "DynamicHelper.NativeNotificationBanner", qos: .utility)
    private let onStatus: (String) -> Void
    private struct Session {
        let id: String
        let match: NativeBannerMatch
        let searchDeadline: Date
        let restoreDeadline: Date
        let displays: [CGRect]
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

    private var session: Session?
    private var parked: Parked?
    private var timer: DispatchSourceTimer?
    private var lastReason = ""
    private var lastReasonRank = 0
    private var naturalCompletionDeadline: Date?
    private var lastReported = ""
    private var parkedMisses = 0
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

    // Preserve the deepest failure: a banner disappearing after a rejected move must
    // not replace the useful AX error with a generic "no banner" diagnosis.
    private func noteFailure(_ message: String, rank: Int) {
        guard rank >= lastReasonRank else { return }
        lastReasonRank = rank
        lastReason = message
        report(message)
    }

    func present(_ notification: IslandNotification) {
        let age = Date().timeIntervalSince(notification.date)
        let identity = IslandNotificationAppIdentity.resolve(notification)
        let names = [identity.name] + identity.identifiers + identity.identifiers.flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).compactMap(\.localizedName)
        } + (identity.url.flatMap { Bundle(url: $0) }.flatMap { bundle in
            ["CFBundleName", "CFBundleDisplayName"].compactMap { bundle.object(forInfoDictionaryKey: $0) as? String }
        } ?? [])
        // Resolve remote-only bundle IDs conservatively: the last component is usable only
        // together with matching content. A UUID-only remote source has no verifiable name.
        let hasSource = identity.url != nil || identity.identifiers.contains { UUID(uuidString: $0) == nil && $0.contains(".") }
        let displays = NSScreen.screens.compactMap { screen -> CGRect? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return CGDisplayBounds(CGDirectDisplayID(number.uint32Value))
        }
        queue.async { [weak self] in
            guard let self else { return }
            self.finish()
            self.lastReported = ""
            guard AXIsProcessTrusted() else { self.report("未授權輔助使用"); return }
            // A watchdog read can arrive several seconds after delivery. Only a fresh,
            // selected island preview may hide a uniquely matching native banner.
            guard age >= -2, age <= 9 else { self.report("通知已過久，保留原生橫幅"); return }
            guard hasSource else { self.report("跨裝置通知來源無法確認"); return }
            guard let match = NativeBannerMatch(notification: notification, appNames: names) else {
                self.report("沒有可匹配的通知內容，請確認預覽設定")
                return
            }
            guard !displays.isEmpty else { self.report("無法取得顯示器位置"); return }
            self.lastReason = "尚未找到原生橫幅"
            self.lastReasonRank = 0
            self.session = Session(id: notification.id, match: match,
                                   searchDeadline: Date().addingTimeInterval(4),
                                   restoreDeadline: Date().addingTimeInterval(12), displays: displays)
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.setEventHandler { [weak self] in self?.scan() }
            timer.schedule(deadline: .now(), repeating: .milliseconds(200), leeway: .milliseconds(30))
            self.timer = timer
            self.report("正在尋找相符的原生橫幅（通知延遲約 \(max(0, Int(age * 1000))) ms）")
            timer.resume()
        }
    }

    func end(id: String? = nil) {
        queue.async { [weak self] in
            guard let self, id == nil || self.session?.id == id else { return }
            // SwiftUI also reports removal after a naturally completed preview.
            if id != nil, self.naturalCompletionDeadline != nil { return }
            if self.parked == nil, self.session != nil { self.report(self.lastReason) }
            self.finish()
        }
    }

    // A default 4-second island hint may finish before macOS's own banner lifetime.
    // Give a successfully parked banner a short grace to expire, without hiding persistent alerts indefinitely.
    func complete(id: String) {
        queue.async { [weak self] in
            guard let self, self.session?.id == id else { return }
            guard self.parked != nil else { self.report(self.lastReason); self.finish(); return }
            self.naturalCompletionDeadline = Date().addingTimeInterval(2.5)
        }
    }

    func stopSynchronously() { queue.sync { finish() } }

    private func finish() {
        timer?.cancel()
        timer = nil
        session = nil
        if let parked {
            // Restore only if it is still at our position; do not undo a move by the OS/user.
            if let current = point(parked.window), abs(current.x - parked.hiddenOrigin.x) < 2,
               abs(current.y - parked.hiddenOrigin.y) < 2 {
                _ = move(parked.window, to: parked.origin)
            }
        }
        parked = nil
        parkedMisses = 0
        naturalCompletionDeadline = nil
    }

    private func scan() {
        guard let session else { finish(); return }
        guard AXIsProcessTrusted() else { report("輔助使用權限已失效"); finish(); return }
        guard Date() < session.restoreDeadline,
              naturalCompletionDeadline.map({ Date() < $0 }) ?? true else { finish(); return }
        guard let center = NSRunningApplication.runningApplications(withBundleIdentifier: centerBundleID).first else {
            noteFailure("找不到通知中心處理程序", rank: 1)
            if Date() >= session.searchDeadline { report(lastReason); finish() }
            return
        }
        let app = AXUIElementCreateApplication(center.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.25)
        // A focused element can be the *banner* itself. Do not reject it merely
        // for having focus; distinguish an actually active Notification Center drawer.
        if center.isActive {
            report("通知中心正在操作，保留原生視窗")
            finish()
            return
        }
        guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else {
            if let parked {
                monitorParked(parked, session: session, pid: center.processIdentifier, windows: [])
            } else {
                noteFailure("無法讀取通知中心視窗", rank: 1)
                if Date() >= session.searchDeadline { report(lastReason); finish() }
            }
            return
        }
        if let parked {
            monitorParked(parked, session: session, pid: center.processIdentifier, windows: windows)
            return
        }
        guard Date() < session.searchDeadline else { report(lastReason); finish(); return }
        guard !windows.isEmpty else { noteFailure("通知中心沒有原生橫幅", rank: 1); return }
        guard windows.count <= 16 else { report("原生通知視窗過多，保留原樣"); finish(); return }
        inspectedSubroles.removeAll(keepingCapacity: true)
        inspectedNodeCount = 0
        var candidates: [Candidate] = []
        var bannerCount = 0
        var sawStack = false
        var sawDrawer = false
        for window in windows {
            guard Date() < session.searchDeadline else { report(lastReason); finish(); return }
            switch inspect(window) {
            case .banner(let candidate):
                bannerCount += 1
                let result = match(candidate.banner, session.match)
                if result == .matched {
                    candidates.append(candidate)
                    if candidates.count > 1 { report("多個橫幅內容相同，保留原樣"); finish(); return }
                } else { noteFailure(result.message, rank: 3) }
            case .stack: sawStack = true
            case .drawer: sawDrawer = true
            default: break
            }
        }
        // When the historical drawer is open, don't move any Notification Center window.
        if sawDrawer { noteFailure("偵測到通知中心面板，保留原生視窗", rank: 4); return }
        guard let candidate = candidates.first else {
            if sawStack { noteFailure("原生通知堆疊，無法安全單獨隱藏", rank: 2) }
            else if bannerCount == 0 {
                let roles = windows.prefix(5).map { safeSubrole(string($0, kAXSubroleAttribute)) }.joined(separator: ",")
                let tree = inspectedSubroles.sorted().prefix(8).joined(separator: ",")
                noteFailure("找不到可辨識的原生橫幅（視窗數：\(windows.count)，類型：\(roles)，AX 節點：\(inspectedNodeCount)，子類型：\(tree)）", rank: 2)
            }
            return
        }
        guard let original = point(candidate.window) else { noteFailure("無法讀取橫幅位置", rank: 4); return }
        let size = windowSize(candidate.window)
        guard !NativeBannerMatch.outsideDisplays(position: original, size: size, displays: session.displays) else {
            report("原生橫幅已在螢幕外")
            finish()
            return
        }
        let bounds = session.displays.reduce(CGRect.null) { $0.union($1) }
        let hidden = CGPoint(x: bounds.minX - 10000, y: bounds.minY - 10000)
        guard Date() < session.searchDeadline else { report("原生橫幅辨識逾時"); finish(); return }
        let result = move(candidate.window, to: hidden)
        guard result == .success else {
            noteFailure("macOS 拒絕移動橫幅（AX \(result.rawValue)）", rank: 5)
            return
        }
        if let resulting = point(candidate.window),
           NativeBannerMatch.outsideDisplays(position: resulting, size: size, displays: session.displays) {
            parked = Parked(window: candidate.window, banner: candidate.banner, bannerID: candidate.identifier,
                            origin: original, hiddenOrigin: resulting, pid: center.processIdentifier, retryCount: 0)
            report("已隱藏原生通知橫幅")
        } else {
            _ = move(candidate.window, to: original)
            noteFailure("macOS 未將橫幅移出螢幕", rank: 5)
        }
    }

    // AXWindows may temporarily omit a successfully moved window. In particular,
    // restoring it simply because it disappeared from the list can undo our own move.
    private func monitorParked(_ parked: Parked, session: Session, pid: pid_t, windows: [AXUIElement]) {
        guard parked.pid == pid else { finish(); return }
        let isListed = windows.contains { CFEqual($0, parked.window) }
        guard let position = point(parked.window) else {
            parkedMisses += 1
            if parkedMisses >= 5 {
                // Attempt the normal guarded restoration if AX becomes available again.
                report("原生橫幅已離開或視窗已失效")
                finish()
            }
            return
        }
        let size = windowSize(parked.window)
        let outside = NativeBannerMatch.outsideDisplays(position: position, size: size, displays: session.displays)
        if !isListed && !outside {
            report("原生視窗已移回畫面但無法驗證，保留原樣")
            finish()
            return
        }

        inspectedSubroles.removeAll(keepingCapacity: true)
        inspectedNodeCount = 0
        switch inspect(parked.window) {
        case .drawer, .stack:
            report("原生視窗包含其他通知，已恢復")
            finish()
        case .ignored, .unknown:
            // Omitted off-screen windows can have an empty accessibility tree.
            // Do not restore solely because our own move removed it from AXWindows.
            if !isListed && outside { parkedMisses = 0; return }
            parkedMisses += 1
            // A parked tree can become transiently unreadable. Avoid immediately
            // restoring an otherwise stable off-screen window; fail open on-screen.
            if !outside || parkedMisses >= 8 {
                report("原生橫幅結構無法再次確認，保留原樣")
                finish()
            }
        case .banner(let candidate):
            // When both identifiers exist they take priority over AX element equality:
            // a host window (and its AX element) may be recycled for another notification.
            let sameBanner: Bool
            if let old = parked.bannerID, let new = candidate.identifier {
                sameBanner = old == new
            } else {
                sameBanner = CFEqual(candidate.banner, parked.banner)
            }
            guard sameBanner else { report("原生視窗已換成其他通知，已恢復"); finish(); return }
            parkedMisses = 0

            if outside {
                // Different off-screen coordinates may be an OS repositioning.
                // Do not change our recorded restoration position for unrelated moves.
                return
            }

            // Notification Center may reset AXPosition during its entry animation.
            // Re-park only a unique, still-identical notification after content matching,
            // and never intercept a stack, unrelated alert, or historical drawer.
            guard parked.retryCount < 5 else {
                report("macOS 持續移回原生橫幅，停止重試")
                finish()
                return
            }
            guard match(candidate.banner, session.match) == .matched else {
                report("原生橫幅移回畫面後內容已無法確認，保留原樣")
                finish()
                return
            }
            let bounds = session.displays.reduce(CGRect.null) { $0.union($1) }
            let hidden = CGPoint(x: bounds.minX - 10000, y: bounds.minY - 10000)
            let result = move(candidate.window, to: hidden)
            guard result == .success else {
                report("重新隱藏原生橫幅失敗（AX \(result.rawValue)）")
                finish()
                return
            }
            guard let resulting = point(candidate.window),
                  NativeBannerMatch.outsideDisplays(position: resulting, size: size, displays: session.displays) else {
                _ = move(candidate.window, to: position)
                report("macOS 未接受重新隱藏，保留原樣")
                finish()
                return
            }
            self.parked = Parked(window: candidate.window, banner: candidate.banner,
                                 bannerID: candidate.identifier, origin: position,
                                 hiddenOrigin: resulting, pid: pid, retryCount: parked.retryCount + 1)
            report("原生橫幅被系統移回，已重新隱藏（\(parked.retryCount + 1)）")
        }
    }

    private func inspect(_ window: AXUIElement) -> WindowResult {
        // Notification Center windows may share generic AX identifiers. Reject only
        // actual drawer/stack markers, not the generic "NotificationCenterWindow".
        let subrole = string(window, kAXSubroleAttribute)
        // Keep the window-level guard; a standard window could be the historical drawer.
        guard subrole == "AXSystemDialog" || subrole == nil || subrole == "AXUnknown" else { return .ignored }
        let deadline = Date().addingTimeInterval(0.7)
        var pending: [(AXUIElement, Int)] = [(window, 0)]
        var banners: [AXUIElement] = []
        var visited = 0
        while let (element, depth) = pending.popLast() {
            visited += 1
            guard visited <= 120, depth <= 14, Date() < deadline else { return .unknown }
            let subrole = string(element, kAXSubroleAttribute) ?? ""
            inspectedNodeCount += 1
            inspectedSubroles.insert(safeSubrole(subrole))
            if subrole == "AXNotificationCenterBanner" || subrole == "AXNotificationCenterAlert" {
                banners.append(element)
                if banners.count > 1 { return .stack }
                continue
            }
            let identifier = string(element, kAXIdentifierAttribute) ?? ""
            let label = (subrole + " " + identifier).lowercased()
            if label.contains("alertstack") { return .stack }
            if label.contains("notificationcenterlist") || label.contains("notificationcenterpanel") ||
                label.contains("notificationcenterhistory") || label.contains("notificationcenternotificationlist") {
                return .drawer
            }
            let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            pending.append(contentsOf: children.map { ($0, depth + 1) })
        }
        guard let banner = banners.first else { return .ignored }
        return .banner(Candidate(window: window, banner: banner, identifier: string(banner, kAXIdentifierAttribute)))
    }

    private func safeSubrole(_ value: String?) -> String {
        guard let value, value.hasPrefix("AX"), value.count <= 60,
              value.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) else { return "unknown" }
        return value
    }

    private func match(_ banner: AXUIElement, _ expected: NativeBannerMatch) -> MatchResult {
        var sources: [String] = []
        var fields = NativeBannerMatch.Fields()
        for key in ["AXAttributedDescription", kAXDescriptionAttribute, "AXApplicationBundleIdentifier", "AXBundleIdentifier"] {
            if let text = textValue(banner, key) {
                sources.append(text)
                if key == "AXAttributedDescription" || key == kAXDescriptionAttribute {
                    fields.descriptions.append(text)
                }
            }
        }
        let deadline = Date().addingTimeInterval(0.9)
        var pending: [(AXUIElement, Int)] = [(banner, 0)]
        var visited = 0
        while let (element, depth) = pending.popLast() {
            visited += 1
            guard visited <= 100, depth <= 12, Date() < deadline else { return .structure }
            let identifier = string(element, kAXIdentifierAttribute)?.lowercased() ?? ""
            let role = string(element, kAXRoleAttribute) ?? ""
            // Do not use reply buttons, inline text entry or action labels as content evidence.
            if [kAXButtonRole, kAXMenuButtonRole, kAXMenuRole, kAXTextFieldRole, kAXTextAreaRole].contains(role) {
                continue
            }
            let known = ["title", "subtitle", "body", "appname", "applicationname", "app", "application"].contains(identifier)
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
                    case "appname", "applicationname", "app", "application": sources.append(value)
                    default: fields.staticTexts.append(value)
                    }
                }
            }
            let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            pending.append(contentsOf: children.reversed().map { ($0, depth + 1) })
        }
        guard !sources.isEmpty else { return .unknownSource }
        guard sources.contains(where: expected.matchesSource) else { return .wrongSource }
        guard expected.matchesContent(fields: fields) else { return .content(expected.diagnostic(fields)) }
        return .matched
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
