import AppKit

struct AgentActivityPresentation {
    let event: AgentActivityEvent
    let status: String
    let summary: String

    init?(events: [AgentActivityEvent]) {
        guard let event = events.first(where: { $0.state == .waiting })
            ?? events.first(where: { $0.state.isTerminal })
            ?? events.first else { return nil }
        let waiting = events.count(where: { $0.state == .waiting })
        let running = events.count(where: { $0.state == .running })
        self.event = event
        if event.state == .waiting && waiting > 1 {
            status = "\(waiting) 項待核准"
        } else if event.state == .running && running > 1 {
            status = "\(running) 項執行中"
        } else {
            status = event.state.title
        }
        summary = event.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var inlineTitle: String { "\(event.task.source) · \(status)" }
}

struct AgentActivityGeometry: Equatable {
    static let sourceFontSize: CGFloat = 15
    static let statusFontSize: CGFloat = 11
    static let summaryFontSize: CGFloat = 10
    static let sourceIconWidth: CGFloat = 20
    static let inlineIconWidth: CGFloat = 18
    static let iconSpacing: CGFloat = 5

    let leading: CGFloat
    let trailing: CGFloat
    let inline: CGFloat
    let minimal: CGFloat
    let balanced: CGFloat

    init(presentation: AgentActivityPresentation?) {
        guard let presentation else {
            leading = 0
            trailing = 0
            inline = 0
            minimal = 0
            balanced = 0
            return
        }
        let sourceWidth = Self.textWidth(presentation.event.task.source, size: Self.sourceFontSize, weight: .semibold)
        let statusWidth = Self.textWidth(presentation.status, size: Self.statusFontSize, weight: .medium)
        let summaryWidth = Self.textWidth(presentation.summary, size: Self.summaryFontSize, weight: .regular)
        let inlineTitleWidth = Self.textWidth(presentation.inlineTitle, size: Self.statusFontSize, weight: .medium)
        leading = min(128, sourceWidth + Self.sourceIconWidth + Self.iconSpacing)
        trailing = min(140, max(statusWidth, summaryWidth))
        inline = min(214, max(inlineTitleWidth, summaryWidth) + Self.inlineIconWidth + Self.iconSpacing)
        balanced = min(156, inline)
        minimal = min(100, max(statusWidth, summaryWidth) + Self.inlineIconWidth + Self.iconSpacing)
    }

    func width(notchGap: CGFloat) -> CGFloat {
        let contentWidth = notchGap > 0 ? leading + notchGap + trailing : inline
        return contentWidth + 2 * CompactActivityLayout.outerPadding
    }

    func slotWidth(for detail: CompactActivityDetail) -> CGFloat {
        switch detail {
        case .iconOnly: return CompactActivityKind.agent.width(for: .iconOnly)
        case .minimal: return minimal > 0 ? minimal : CompactActivityKind.agent.width(for: .minimal)
        case .balanced: return balanced > 0 ? balanced : CompactActivityKind.agent.width(for: .balanced)
        case .full: return inline > 0 ? inline : CompactActivityKind.agent.width(for: .full)
        }
    }

    func centerOffset(notchGap: CGFloat) -> CGFloat {
        notchGap > 0 ? (trailing - leading) / 2 : 0
    }

    private static func textWidth(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width) + 1
    }
}

enum AgentActivityIconResolver {
    private struct CacheKey: Hashable {
        let source: String
        let explicitIcon: String
    }

    private struct AliasSpec {
        let bundleIDs: [String]
        let appNames: [String]
    }

    private static let lock = NSLock()
    private static var cache: [CacheKey: NSImage] = [:]

    private static let knownAliases: [String: AliasSpec] = [
        "codex": .init(bundleIDs: ["com.openai.codex", "com.openai.chat"], appNames: ["Codex", "ChatGPT"]),
        "chatgpt": .init(bundleIDs: ["com.openai.chat"], appNames: ["ChatGPT"]),
        "antigravity": .init(bundleIDs: ["com.google.antigravity", "com.google.antigravity.ide"],
                             appNames: ["Antigravity", "Antigravity IDE"]),
        "claude": .init(bundleIDs: ["com.anthropic.claudefordesktop"], appNames: ["Claude"]),
        "claudecode": .init(bundleIDs: ["com.anthropic.claudefordesktop"], appNames: ["Claude"]),
        "gemini": .init(bundleIDs: ["com.google.gemini"], appNames: ["Gemini"]),
        "geminicli": .init(bundleIDs: ["com.google.gemini"], appNames: ["Gemini"]),
        "cursor": .init(bundleIDs: ["com.todesktop.230313mzl4w4u92"], appNames: ["Cursor"]),
        "vscode": .init(bundleIDs: ["com.microsoft.VSCode"], appNames: ["Visual Studio Code"]),
        "visualstudiocode": .init(bundleIDs: ["com.microsoft.VSCode"], appNames: ["Visual Studio Code"]),
        "copilot": .init(bundleIDs: ["com.microsoft.VSCode"], appNames: ["Visual Studio Code"]),
        "windsurf": .init(bundleIDs: ["com.exafunction.windsurf"], appNames: ["Windsurf"]),
        "xcode": .init(bundleIDs: ["com.apple.dt.Xcode"], appNames: ["Xcode"]),
        "zed": .init(bundleIDs: ["dev.zed.Zed"], appNames: ["Zed"]),
        "warp": .init(bundleIDs: ["dev.warp.Warp-Stable"], appNames: ["Warp"]),
        "iterm": .init(bundleIDs: ["com.googlecode.iterm2"], appNames: ["iTerm"]),
        "iterm2": .init(bundleIDs: ["com.googlecode.iterm2"], appNames: ["iTerm"]),
        "terminal": .init(bundleIDs: ["com.apple.Terminal"], appNames: ["Terminal"]),
        "ghostty": .init(bundleIDs: ["com.mitchellh.ghostty"], appNames: ["Ghostty"]),
    ]

    static func icon(for source: String, explicitIcon: String? = nil) -> NSImage? {
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedExplicit = explicitIcon?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedSource.isEmpty || !trimmedExplicit.isEmpty else { return nil }

        let key = CacheKey(source: trimmedSource.lowercased(), explicitIcon: trimmedExplicit)
        lock.lock()
        if let cached = cache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let resolved = resolveUncached(source: trimmedSource, explicitIcon: trimmedExplicit)
        if let resolved {
            lock.lock()
            if cache.count > 64 { cache.removeAll() }
            cache[key] = resolved
            lock.unlock()
        }
        return resolved
    }

    private static func resolveUncached(source: String, explicitIcon: String) -> NSImage? {
        if !explicitIcon.isEmpty, let image = loadExplicitIcon(explicitIcon) {
            return image
        }
        if source.isEmpty { return nil }

        let normalized = normalize(source)
        let firstToken = source.split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "_" }).first.map(String.init) ?? source
        let normalizedFirst = normalize(firstToken)

        // 1. Exact match against running applications
        let running = NSWorkspace.shared.runningApplications
        for candidate in [normalized, normalizedFirst] where !candidate.isEmpty {
            if let app = running.first(where: { appMatches($0, normalized: candidate, exactOnly: true) }),
               let image = iconFromRunningApp(app) {
                return image
            }
        }

        // 2. Known Agent aliases (bundle IDs & installed app names) — must run before fuzzy matching
        //    so e.g. "Codex" resolves to Codex/ChatGPT rather than running VS Code ("Code").
        if let alias = knownAliases[normalized] ?? knownAliases[normalizedFirst] {
            for bundleID in alias.bundleIDs {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                    return NSWorkspace.shared.icon(forFile: url.path)
                }
            }
            for appName in alias.appNames {
                if let image = iconForInstalledApp(named: appName) {
                    return image
                }
            }
        }

        // 3. Installed applications by source name directly
        for candidate in [source, firstToken] where !candidate.isEmpty {
            if let image = iconForInstalledApp(named: candidate) {
                return image
            }
        }

        // 4. Fuzzy prefix match against running applications (only app-name starts with source, never reverse)
        for candidate in [normalized, normalizedFirst] where candidate.count >= 3 {
            if let app = running.first(where: { appMatches($0, normalized: candidate, exactOnly: false) }),
               let image = iconFromRunningApp(app) {
                return image
            }
        }

        // 5. Case-insensitive / normalized scan of standard Applications folders
        if let image = scanApplicationsFolders(normalized: normalized, fallbackToken: normalizedFirst) {
            return image
        }
        return nil
    }

    private static func loadExplicitIcon(_ value: String) -> NSImage? {
        if value.hasPrefix("/") {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: value, isDirectory: &isDir) else { return nil }
            if isDir.boolValue || value.lowercased().hasSuffix(".app") {
                return NSWorkspace.shared.icon(forFile: value)
            }
            return NSImage(contentsOfFile: value)
        }
        if value.contains("."),
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: value) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return iconForInstalledApp(named: value)
    }

    private static func iconFromRunningApp(_ app: NSRunningApplication) -> NSImage? {
        if let url = app.bundleURL {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return app.icon
    }

    static func appNameMatches(_ appName: String, normalized: String, exactOnly: Bool) -> Bool {
        let normApp = normalize(appName)
        if exactOnly {
            return normApp == normalized
        }
        // Only allow the app name to start with the source (e.g. "Antigravity IDE" matches "antigravity"),
        // never let a shorter unrelated app name (e.g. VS Code's "Code") match a longer source ("codex").
        return normApp.hasPrefix(normalized)
    }

    private static func appMatches(_ app: NSRunningApplication, normalized: String, exactOnly: Bool) -> Bool {
        let names = [
            app.localizedName,
            app.bundleURL?.deletingPathExtension().lastPathComponent
        ].compactMap { $0 }
        return names.contains { appNameMatches($0, normalized: normalized, exactOnly: exactOnly) }
    }

    private static func iconForInstalledApp(named name: String) -> NSImage? {
        let fm = FileManager.default
        let appDirs = [
            "/Applications",
            (NSHomeDirectory() as NSString).appendingPathComponent("Applications"),
            "/System/Applications",
            "/System/Applications/Utilities"
        ]
        let fileName = name.lowercased().hasSuffix(".app") ? name : "\(name).app"
        for dir in appDirs {
            let path = (dir as NSString).appendingPathComponent(fileName)
            if fm.fileExists(atPath: path) {
                return NSWorkspace.shared.icon(forFile: path)
            }
        }
        return nil
    }

    private static func scanApplicationsFolders(normalized: String, fallbackToken: String) -> NSImage? {
        guard !normalized.isEmpty else { return nil }
        let fm = FileManager.default
        let appDirs = [
            "/Applications",
            (NSHomeDirectory() as NSString).appendingPathComponent("Applications"),
            "/System/Applications"
        ]
        var prefixMatchPath: String?
        for dir in appDirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.lowercased().hasSuffix(".app") {
                let base = String(item.dropLast(4))
                let normBase = normalize(base)
                let path = (dir as NSString).appendingPathComponent(item)
                if normBase == normalized || (!fallbackToken.isEmpty && normBase == fallbackToken) {
                    return NSWorkspace.shared.icon(forFile: path)
                }
                if prefixMatchPath == nil, normalized.count >= 3,
                   (normBase.hasPrefix(normalized) || (!fallbackToken.isEmpty && fallbackToken.count >= 3 && normBase.hasPrefix(fallbackToken))) {
                    prefixMatchPath = path
                }
            }
        }
        return prefixMatchPath.map { NSWorkspace.shared.icon(forFile: $0) }
    }

    private static func normalize(_ raw: String) -> String {
        raw.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }
}
