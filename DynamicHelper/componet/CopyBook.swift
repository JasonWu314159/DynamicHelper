//
//  CopyBook.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/4/30.
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ImageIO
import QuickLookThumbnailing
import CryptoKit

// MARK: - Data Models

enum ClipboardContent: Codable, Equatable {
    case text(String)
    case richText(plain: String, rtfFileName: String?)
    case link(urlString: String, title: String?)
    case color(hex: String, red: Double, green: Double, blue: Double, alpha: Double, rawText: String?)
    case image(fileName: String, pixelWidth: Int, pixelHeight: Int, byteCount: Int)
    case files(paths: [String])

    var kindLabel: String {
        switch self {
        case .text: return "文字"
        case .richText: return "RTF"
        case .link: return "連結"
        case .color: return "色碼"
        case .image: return "圖片"
        case .files(let paths): return paths.count > 1 ? "\(paths.count) 檔案" : "檔案"
        }
    }

    var systemImageName: String {
        switch self {
        case .text: return "text.alignleft"
        case .richText: return "doc.richtext"
        case .link: return "link"
        case .color: return "paintpalette.fill"
        case .image: return "photo.fill"
        case .files(let paths):
            if paths.count == 1, let first = paths.first {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: first, isDirectory: &isDir), isDir.boolValue {
                    return "folder.fill"
                }
            }
            return paths.count > 1 ? "doc.on.doc.fill" : "doc.fill"
        }
    }

    var associatedMediaFileName: String? {
        switch self {
        case .image(let fileName, _, _, _):
            return fileName
        case .richText(_, let rtfFileName):
            return rtfFileName
        default:
            return nil
        }
    }

    var plainTextSummary: String {
        switch self {
        case .text(let str):
            return str
        case .richText(let plain, _):
            return plain
        case .link(let urlString, let title):
            if let title, !title.isEmpty {
                return "\(title)\n\(urlString)"
            }
            return urlString
        case .color(let hex, _, _, _, _, let rawText):
            return rawText ?? hex
        case .image(_, let w, let h, let bytes):
            let sizeText = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            return "圖片 (\(w)×\(h), \(sizeText))"
        case .files(let paths):
            if paths.count == 1, let first = paths.first {
                return URL(fileURLWithPath: first).lastPathComponent
            }
            return paths.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
        }
    }
}

struct ClipboardEntry: Identifiable, Codable, Equatable {
    let id: UUID
    var content: ClipboardContent
    var createdAt: Date
    var isPinned: Bool
    var sourceAppName: String?
    var sourceAppBundleID: String?
    var contentHash: String

    init(
        id: UUID = UUID(),
        content: ClipboardContent,
        createdAt: Date = Date(),
        isPinned: Bool = false,
        sourceAppName: String? = nil,
        sourceAppBundleID: String? = nil,
        contentHash: String
    ) {
        self.id = id
        self.content = content
        self.createdAt = createdAt
        self.isPinned = isPinned
        self.sourceAppName = sourceAppName
        self.sourceAppBundleID = sourceAppBundleID
        self.contentHash = contentHash
    }
}

// MARK: - Clipboard Manager

final class ClipboardManager: ObservableObject {
    static let shared = ClipboardManager()

    @Published private(set) var entries: [ClipboardEntry] = []
    @Published var isAutoRecordEnabled: Bool = true
    @Published var ignoreConcealedItems: Bool = true
    @Published var showCopyToastWhenHidden: Bool = true
    @Published var maxUnpinnedItems: Int = 20
    @Published private(set) var lastCopiedEntryID: UUID? = nil
    @Published private(set) var feedbackMessage: String? = nil
    @Published private(set) var toastEntry: ClipboardEntry? = nil
    @Published private(set) var toastToken: UUID = UUID()

    /// Most recently captured entry regardless of pin order (convenient for future smart card features).
    var latestEntry: ClipboardEntry? {
        entries.max(by: { $0.createdAt < $1.createdAt })
    }

    var pinnedCount: Int {
        entries.reduce(0) { $0 + ($1.isPinned ? 1 : 0) }
    }

    private var monitorTimer: Timer?
    private var sleepObservers: [NSObjectProtocol] = []
    private var isSleeping: Bool = false
    private var suppressRemoteBroadcast: Bool = false
    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private var lastObservedPlainText: SHA256.Digest?
    private let storageQueue = DispatchQueue(label: "com.dynamichelper.copybook.storage", qos: .utility)
    private let thumbnailCache = NSCache<NSString, NSImage>()
    private var pendingSaveWorkItem: DispatchWorkItem?
    private var feedbackResetWorkItem: DispatchWorkItem?

    private static let maxStoredTextLength = 200_000
    private static let maxStoredRTFBytes = 512 * 1024
    private static let maxStoredImageBytes = 32 * 1024 * 1024

    private static let imageFileExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "tiff", "tif", "bmp", "avif"
    ]

    private static let concealedTypes: Set<NSPasteboard.PasteboardType> = [
        NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
        NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
        NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"),
        NSPasteboard.PasteboardType("com.agilebits.onepassword"),
        NSPasteboard.PasteboardType("de.petermaurer.TransientPasteboardType"),
        NSPasteboard.PasteboardType("com.typeit4me.clipping"),
        NSPasteboard.PasteboardType("Pasteboard generator type")
    ]

    private static let jpegType = NSPasteboard.PasteboardType("public.jpeg")
    private static let heicType = NSPasteboard.PasteboardType("public.heic")
    private static let gifType = NSPasteboard.PasteboardType("com.compuserve.gif")
    private static let urlNameType = NSPasteboard.PasteboardType("public.url-name")

    static var baseDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport
            .appendingPathComponent("DynamicHelper", isDirectory: true)
            .appendingPathComponent("CopyBook", isDirectory: true)
    }

    static var mediaDirectory: URL {
        baseDirectory.appendingPathComponent("media", isDirectory: true)
    }

    /// File entries normally reference external paths; remotely received
    /// clipboard files instead need actual owned bytes. Keep them outside
    /// media/ because its existing image/RTF pruner does not track file URLs.
    static var receivedFilesDirectory: URL {
        baseDirectory.appendingPathComponent("ReceivedFiles", isDirectory: true)
    }

    /// Returns recent text/link/color entries suitable for syncing to Windows' Clipboard Shelf.
    func recentSyncableTexts(limit: Int = 20) -> [String] {
        var result: [String] = []
        let maxPerItem = 2000
        for entry in entries {
            guard result.count < limit else { break }
            let raw: String
            switch entry.content {
            case .text(let s): raw = s
            case .richText(let plain, _): raw = plain
            case .link(let urlString, _): raw = urlString
            case .color(let hex, _, _, _, _, let rawText): raw = rawText ?? hex
            case .image, .files: continue
            }
            if !raw.isEmpty {
                result.append(raw.count > maxPerItem ? String(raw.prefix(maxPerItem)) : raw)
            }
        }
        return result
    }

    /// Called on main when Windows pushes a text clipboard update.
    /// Echo-suppressed so Mac never bounces the received text back to Windows.
    func recordReceivedText(_ text: String, sourceName: String, updatePasteboard: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if updatePasteboard {
            let board = NSPasteboard.general
            let incoming = RemoteClipboardEchoPolicy.fingerprint(text)
            // If DeskIn has already delivered this value, never write it
            // again. Leave a pending local change available to the monitor
            // rather than discarding it or stripping its rich representations.
            let current = Self.clipboardTextFingerprint(board)
            guard RemoteClipboardEchoPolicy.needsPasteboardWrite(incoming: incoming, current: current) else { return }
            board.clearContents()
            board.setString(text, forType: .string)
            lastChangeCount = board.changeCount
            lastObservedPlainText = incoming
        }
        guard isAutoRecordEnabled else { return }
        let bounded = text.count > Self.maxStoredTextLength ? String(text.prefix(Self.maxStoredTextLength)) : text
        let hash = Self.sha256Hex("text:" + bounded)
        suppressRemoteBroadcast = true
        insertOrPromote(ClipboardEntry(content: .text(bounded),
                                       sourceAppName: sourceName,
                                       contentHash: hash))
        suppressRemoteBroadcast = false
    }

    /// Called on main when a remotely copied batch completes. Respect the
    /// existing recording settings even if the pasteboard has changed since
    /// the transfer began.
    func recordReceivedFiles(_ urls: [URL], sourceName: String, pasteboardUpdated: Bool) {
        if pasteboardUpdated {
            lastChangeCount = NSPasteboard.general.changeCount
            lastObservedPlainText = nil
            RemoteFileTransfer.shared.noteNonTextClipboard()
        }
        guard isAutoRecordEnabled else { return }
        let paths = urls.map { $0.standardizedFileURL.path }
        guard !paths.isEmpty else { return }
        let hash = Self.sha256Hex("files:" + paths.joined(separator: "\0"))
        insertOrPromote(ClipboardEntry(content: .files(paths: paths),
                                       sourceAppName: sourceName,
                                       contentHash: hash))
    }

    static var historyFileURL: URL {
        baseDirectory.appendingPathComponent("history.json")
    }

    private init() {
        thumbnailCache.countLimit = 80
        lastChangeCount = NSPasteboard.general.changeCount
        installSleepObservers()
    }

    deinit {
        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in sleepObservers {
            wsCenter.removeObserver(obs)
        }
        sleepObservers.removeAll()
        stopMonitoring()
    }

    private func installSleepObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            let obs = wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self, !self.isSleeping else { return }
                self.isSleeping = true
                self.stopMonitoring()
            }
            sleepObservers.append(obs)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            let obs = wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.isSleeping else { return }
                self.isSleeping = false
                self.startMonitoring()
            }
            sleepObservers.append(obs)
        }
    }

    // MARK: - Monitoring Lifecycle

    func startMonitoring() {
        stopMonitoring()
        guard !isSleeping else { return }
        lastChangeCount = NSPasteboard.general.changeCount
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.pollPasteboard()
        }
        timer.tolerance = 0.15
        RunLoop.main.add(timer, forMode: .common)
        monitorTimer = timer
    }

    func stopMonitoring() {
        monitorTimer?.invalidate()
        monitorTimer = nil
    }

    func setAutoRecordEnabled(_ enabled: Bool) {
        isAutoRecordEnabled = enabled
        lastChangeCount = NSPasteboard.general.changeCount
        autoRecordCopyBook = enabled
        saveSettings()
    }

    func updateMaxUnpinnedItems(_ limit: Int) {
        let clamped = max(5, min(100, limit))
        maxUnpinnedItems = clamped
        trimUnpinnedIfNeeded()
        scheduleAutoSaveIfNeeded()
    }

    func handleAppWillTerminate() {
        stopMonitoring()
        pendingSaveWorkItem?.cancel()
        pendingSaveWorkItem = nil
        if shouldSaveCopyBook {
            saveToDiskSync()
        } else {
            clearDiskStorage()
        }
    }

    // MARK: - Capture & Polling

    private static func clipboardTextFingerprint(_ pasteboard: NSPasteboard, plainOnly: Bool = false,
                                                  respectPrivacy: Bool = false) -> SHA256.Digest? {
        let types = Set(pasteboard.types ?? [])
        guard !types.contains(.fileURL),
              !types.contains(NSPasteboard.PasteboardType("NSFilenamesPboardType")) else { return nil }
        if respectPrivacy && !types.isDisjoint(with: concealedTypes) { return nil }
        if plainOnly && !types.isDisjoint(with: [.rtf, .png, .tiff, jpegType, heicType, gifType, .color, .URL]) {
            return nil
        }
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return nil }
        return RemoteClipboardEchoPolicy.fingerprint(text)
    }

    private func pollPasteboard() {
        let pasteboard = NSPasteboard.general
        let currentCount = pasteboard.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount
        if pasteboard.types?.contains(NotificationVerificationCode.pasteboardMarker) == true {
            lastObservedPlainText = nil
            RemoteFileTransfer.shared.noteNonTextClipboard()
            return
        }

        let fingerprint = Self.clipboardTextFingerprint(pasteboard, plainOnly: true, respectPrivacy: ignoreConcealedItems)
        let previous = lastObservedPlainText
        lastObservedPlainText = fingerprint
        // DeskIn may rewrite the identical plain text and advance changeCount.
        // Suppress repeat history/toast/sends only for an already-synced value.
        if let fingerprint, fingerprint == previous,
           RemoteFileTransfer.shared.isSynchronizedClipboardText(fingerprint) { return }
        if fingerprint == nil && Self.clipboardTextFingerprint(pasteboard, respectPrivacy: ignoreConcealedItems) == nil {
            RemoteFileTransfer.shared.noteNonTextClipboard()
        }

        if isAutoRecordEnabled {
            capturePasteboard(pasteboard, ignorePrivacyMarkers: false)
        } else {
            // Even when CopyBook auto-record is paused, still sync newly copied plain text to connected Windows!
            if let types = pasteboard.types,
               (!ignoreConcealedItems || !types.contains(where: { Self.concealedTypes.contains($0) })),
               !types.contains(.fileURL),
               let text = pasteboard.string(forType: .string),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let bounded = text.count > Self.maxStoredTextLength ? String(text.prefix(Self.maxStoredTextLength)) : text
                RemoteFileTransfer.shared.notifyClipboardText(bounded)
            }
        }
    }

    /// Manually capture whatever is currently on the system pasteboard.
    func captureCurrentPasteboardNow() {
        let pasteboard = NSPasteboard.general
        lastChangeCount = pasteboard.changeCount
        capturePasteboard(pasteboard, ignorePrivacyMarkers: true)
    }

    private func capturePasteboard(_ pasteboard: NSPasteboard, ignorePrivacyMarkers: Bool) {
        let types = Set(pasteboard.types ?? [])
        guard !types.isEmpty, !types.contains(NotificationVerificationCode.pasteboardMarker) else { return }

        if !ignorePrivacyMarkers && ignoreConcealedItems {
            if !types.isDisjoint(with: Self.concealedTypes) {
                return
            }
        }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let appName = frontApp?.localizedName
        let appBundleID = frontApp?.bundleIdentifier

        // 1. File URLs MUST be checked first (Finder also places file icon TIFF & filename string on pasteboard)
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            var seen = Set<String>()
            var paths: [String] = []
            for url in urls {
                let path = url.standardizedFileURL.path
                if !path.isEmpty && seen.insert(path).inserted {
                    paths.append(path)
                }
            }
            if !paths.isEmpty {
                let hash = Self.sha256Hex("files:" + paths.joined(separator: "\0"))
                let entry = ClipboardEntry(
                    content: .files(paths: paths),
                    sourceAppName: appName,
                    sourceAppBundleID: appBundleID,
                    contentHash: hash
                )
                insertOrPromote(entry)
                return
            }
        }

        // Gather text/RTF/image type signals FIRST without materializing multi-MB TIFF/PNG blobs unnecessarily
        let rawString = pasteboard.string(forType: .string)
        let trimmedString = rawString?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasNonEmptyString = !trimmedString.isEmpty
        let hasRTFType = types.contains(.rtf)
        let hasAnyImageType = types.contains(.png)
            || types.contains(Self.jpegType)
            || types.contains(Self.heicType)
            || types.contains(Self.gifType)
            || types.contains(.tiff)

        let shouldTreatAsImage: Bool = {
            guard hasAnyImageType else { return false }
            if !hasNonEmptyString && !hasRTFType {
                return true
            }
            // Browser "Copy Image" sometimes puts image bytes + image URL string, without RTF
            if !hasRTFType && Self.looksLikeImageURL(trimmedString) {
                return true
            }
            return false
        }()

        // 2. Images (Screenshots, Preview, Photos, Safari/Chrome Copy Image, Figma, etc.)
        if shouldTreatAsImage {
            let imagePayload: (data: Data, isPNG: Bool)? = {
                if types.contains(.png), let png = pasteboard.data(forType: .png), !png.isEmpty {
                    return (png, true)
                }
                if types.contains(Self.jpegType), let jpeg = pasteboard.data(forType: Self.jpegType), !jpeg.isEmpty {
                    return (jpeg, false)
                }
                if types.contains(Self.heicType), let heic = pasteboard.data(forType: Self.heicType), !heic.isEmpty {
                    return (heic, false)
                }
                if types.contains(Self.gifType), let gif = pasteboard.data(forType: Self.gifType), !gif.isEmpty {
                    return (gif, false)
                }
                if types.contains(.tiff), let tiff = pasteboard.data(forType: .tiff), !tiff.isEmpty {
                    return (tiff, false)
                }
                return nil
            }()

            if let imagePayload {
                guard imagePayload.data.count <= Self.maxStoredImageBytes else { return }
                storageQueue.async { [weak self] in
                    guard let self else { return }
                    let processed: ProcessedImage? = autoreleasepool {
                        self.processAndSaveImageData(imagePayload.data, isAlreadyPNG: imagePayload.isPNG)
                    }
                    guard let processed else { return }
                    let entry = ClipboardEntry(
                        content: .image(
                            fileName: processed.fileName,
                            pixelWidth: processed.width,
                            pixelHeight: processed.height,
                            byteCount: processed.byteCount
                        ),
                        sourceAppName: appName,
                        sourceAppBundleID: appBundleID,
                        contentHash: processed.hash
                    )
                    if let thumb = processed.thumbnail {
                        self.thumbnailCache.setObject(thumb, forKey: processed.fileName as NSString)
                    }
                    DispatchQueue.main.async {
                        self.insertOrPromote(entry)
                    }
                }
                return
            }
        }

        let rtfData: Data? = hasRTFType ? pasteboard.data(forType: .rtf) : nil

        // 3. Native NSColor on pasteboard (when no text is present)
        if !hasNonEmptyString && types.contains(.color),
           let nsColor = NSColor(from: pasteboard),
           let srgb = nsColor.usingColorSpace(.sRGB) {
            let r = Double(srgb.redComponent)
            let g = Double(srgb.greenComponent)
            let b = Double(srgb.blueComponent)
            let a = Double(srgb.alphaComponent)
            let hex = Self.formatHex(r: r, g: g, b: b, a: a)
            let hash = Self.sha256Hex("color:" + hex)
            let entry = ClipboardEntry(
                content: .color(hex: hex, red: r, green: g, blue: b, alpha: a, rawText: nil),
                sourceAppName: appName,
                sourceAppBundleID: appBundleID,
                contentHash: hash
            )
            insertOrPromote(entry)
            return
        }

        // 4. Bare URL pasteboard item without plain text
        if !hasNonEmptyString, let urlStr = pasteboard.string(forType: .URL)?.trimmingCharacters(in: .whitespacesAndNewlines),
           Self.isValidWebURL(urlStr) {
            let title = pasteboard.string(forType: Self.urlNameType)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hash = Self.sha256Hex("link:" + urlStr)
            let entry = ClipboardEntry(
                content: .link(urlString: urlStr, title: title?.isEmpty == true ? nil : title),
                sourceAppName: appName,
                sourceAppBundleID: appBundleID,
                contentHash: hash
            )
            insertOrPromote(entry)
            return
        }

        // 5. Text-based items (Color hex / Web Link / Rich Text / Plain Text)
        guard let originalText = rawString, hasNonEmptyString else { return }
        let boundedText = originalText.count > Self.maxStoredTextLength
            ? String(originalText.prefix(Self.maxStoredTextLength))
            : originalText

        // 5a. Hex color string (#RGB, #RRGGBB, #RRGGBBAA)
        if let parsed = Self.parseHexColor(trimmedString) {
            let hash = Self.sha256Hex("color:" + parsed.hex + ":" + boundedText)
            let entry = ClipboardEntry(
                content: .color(
                    hex: parsed.hex,
                    red: parsed.r,
                    green: parsed.g,
                    blue: parsed.b,
                    alpha: parsed.a,
                    rawText: boundedText
                ),
                sourceAppName: appName,
                sourceAppBundleID: appBundleID,
                contentHash: hash
            )
            insertOrPromote(entry)
            return
        }

        // 5b. Single-line HTTP(S) Web URL
        if Self.isValidWebURL(trimmedString) {
            let title = pasteboard.string(forType: Self.urlNameType)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hash = Self.sha256Hex("link:" + trimmedString)
            let entry = ClipboardEntry(
                content: .link(urlString: trimmedString, title: title?.isEmpty == true ? nil : title),
                sourceAppName: appName,
                sourceAppBundleID: appBundleID,
                contentHash: hash
            )
            insertOrPromote(entry)
            return
        }

        // 5c. Rich Text (RTF preserved cleanly alongside plain text)
        if let rtfData, !rtfData.isEmpty, rtfData.count <= Self.maxStoredRTFBytes {
            let hash = Self.sha256Hex("rtf:" + boundedText)
            storageQueue.async { [weak self] in
                guard let self else { return }
                let fileName = self.saveMediaData(rtfData, ext: "rtf")
                let entry = ClipboardEntry(
                    content: .richText(plain: boundedText, rtfFileName: fileName),
                    sourceAppName: appName,
                    sourceAppBundleID: appBundleID,
                    contentHash: hash
                )
                DispatchQueue.main.async {
                    self.insertOrPromote(entry)
                }
            }
            return
        }

        // 5d. Plain Text
        let hash = Self.sha256Hex("text:" + boundedText)
        let entry = ClipboardEntry(
            content: .text(boundedText),
            sourceAppName: appName,
            sourceAppBundleID: appBundleID,
            contentHash: hash
        )
        insertOrPromote(entry)
    }

    // MARK: - Entry Mutation

    private func insertOrPromote(_ newEntry: ClipboardEntry) {
        let activeEntry: ClipboardEntry
        if let existingIndex = entries.firstIndex(where: { $0.contentHash == newEntry.contentHash }) {
            // Delete any newly written duplicate media file so disk stays clean
            if let dupMedia = newEntry.content.associatedMediaFileName,
               dupMedia != entries[existingIndex].content.associatedMediaFileName {
                deleteMediaFileAsync(dupMedia)
            }
            var existing = entries.remove(at: existingIndex)
            existing.createdAt = Date()
            if let appName = newEntry.sourceAppName {
                existing.sourceAppName = appName
                existing.sourceAppBundleID = newEntry.sourceAppBundleID
            }
            let insertionIndex = existing.isPinned ? 0 : pinnedCount
            withAnimation(.easeOut(duration: 0.2)) {
                entries.insert(existing, at: min(insertionIndex, entries.count))
            }
            activeEntry = existing
        } else {
            let insertionIndex = newEntry.isPinned ? 0 : pinnedCount
            withAnimation(.easeOut(duration: 0.2)) {
                entries.insert(newEntry, at: min(insertionIndex, entries.count))
            }
            trimUnpinnedIfNeeded()
            activeEntry = newEntry
        }
        showCopyToastIfHidden(for: activeEntry)
        scheduleAutoSaveIfNeeded()

        if !suppressRemoteBroadcast {
            switch activeEntry.content {
            case .text(let s):
                RemoteFileTransfer.shared.notifyClipboardText(s)
            case .richText(let plain, _):
                RemoteFileTransfer.shared.notifyClipboardText(plain)
            case .link(let urlString, _):
                RemoteFileTransfer.shared.notifyClipboardText(urlString)
            case .color(let hex, _, _, _, _, let rawText):
                RemoteFileTransfer.shared.notifyClipboardText(rawText ?? hex)
            case .image, .files:
                break
            }
        }
    }

    private func showCopyToastIfHidden(for entry: ClipboardEntry) {
        guard showCopyToastWhenHidden else { return }
        let island = IslandTypeManager.shared
        let nowType = island.getNowIslandType()
        guard nowType.level < IslandTypeManager.StandardSizeLevel else { return }

        toastEntry = entry
        toastToken = UUID()
        island.showCompactHint(.onCopy, duration: 1.8)
    }

    private func trimUnpinnedIfNeeded() {
        var unpinnedIndices = entries.indices.filter { !entries[$0].isPinned }
        guard unpinnedIndices.count > maxUnpinnedItems else { return }
        var removedMedia: [String] = []
        while unpinnedIndices.count > maxUnpinnedItems, let lastIdx = unpinnedIndices.popLast() {
            let removed = entries.remove(at: lastIdx)
            if let fileName = removed.content.associatedMediaFileName {
                removedMedia.append(fileName)
            }
            thumbnailCache.removeObject(forKey: Self.thumbnailKey(for: removed))
        }
        for fileName in removedMedia {
            deleteMediaFileAsync(fileName)
        }
    }

    func togglePin(_ entry: ClipboardEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var updated = entries.remove(at: index)
        updated.isPinned.toggle()
        withAnimation(.easeInOut(duration: 0.2)) {
            if updated.isPinned {
                entries.insert(updated, at: 0)
            } else {
                // Re-insert into unpinned region ordered by createdAt descending
                let start = pinnedCount
                var target = start
                while target < entries.count && entries[target].createdAt > updated.createdAt {
                    target += 1
                }
                entries.insert(updated, at: target)
                trimUnpinnedIfNeeded()
            }
        }
        scheduleAutoSaveIfNeeded()
    }

    // Auto-expiry affects CopyBook history only, not the current system
    // pasteboard, external file references, or pinned records.
    func expireHistory(hours: Int, now: Date = Date()) {
        let expired = entries.filter {
            !$0.isPinned && StorageRetentionPolicy.isExpired($0.createdAt, hours: hours, now: now)
        }
        guard !expired.isEmpty else { return }
        let ids = Set(expired.map(\.id))
        entries.removeAll { ids.contains($0.id) }
        let remainingMedia = Set(entries.compactMap { $0.content.associatedMediaFileName })
        for entry in expired {
            if let fileName = entry.content.associatedMediaFileName, !remainingMedia.contains(fileName) {
                deleteMediaFileAsync(fileName)
            }
            thumbnailCache.removeObject(forKey: Self.thumbnailKey(for: entry))
        }
        if let toastEntry, ids.contains(toastEntry.id) { self.toastEntry = nil }
        if let lastCopiedEntryID, ids.contains(lastCopiedEntryID) { self.lastCopiedEntryID = nil }
        scheduleAutoSaveIfNeeded()
    }

    func remove(_ entry: ClipboardEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        let removed = entries.remove(at: index)
        if let fileName = removed.content.associatedMediaFileName {
            deleteMediaFileAsync(fileName)
        }
        thumbnailCache.removeObject(forKey: Self.thumbnailKey(for: removed))
        scheduleAutoSaveIfNeeded()
    }

    func clearAll(keepPinned: Bool = false) {
        let removedEntries: [ClipboardEntry]
        if keepPinned {
            removedEntries = entries.filter { !$0.isPinned }
            entries.removeAll { !$0.isPinned }
        } else {
            removedEntries = entries
            entries.removeAll()
        }
        for entry in removedEntries {
            if let fileName = entry.content.associatedMediaFileName {
                deleteMediaFileAsync(fileName)
            }
            thumbnailCache.removeObject(forKey: Self.thumbnailKey(for: entry))
        }
        scheduleAutoSaveIfNeeded()
    }

    // MARK: - Copy Back & Quick Actions

    func copyToPasteboard(_ entry: ClipboardEntry, plainTextOnly: Bool = false) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        var didWrite = false

        switch entry.content {
        case .text(let str):
            didWrite = pasteboard.setString(str, forType: .string)

        case .richText(let plain, let rtfFileName):
            if !plainTextOnly, let rtfFileName,
               let rtfData = try? Data(contentsOf: Self.mediaDirectory.appendingPathComponent(rtfFileName)) {
                let item = NSPasteboardItem()
                item.setData(rtfData, forType: .rtf)
                item.setString(plain, forType: .string)
                didWrite = pasteboard.writeObjects([item])
            } else {
                didWrite = pasteboard.setString(plain, forType: .string)
            }

        case .link(let urlString, let title):
            if plainTextOnly {
                didWrite = pasteboard.setString(urlString, forType: .string)
            } else {
                let item = NSPasteboardItem()
                item.setString(urlString, forType: .string)
                item.setString(urlString, forType: .URL)
                if let title, !title.isEmpty {
                    item.setString(title, forType: Self.urlNameType)
                }
                didWrite = pasteboard.writeObjects([item])
            }

        case .color(let hex, let r, let g, let b, let a, let rawText):
            let textValue = rawText ?? hex
            let item = NSPasteboardItem()
            item.setString(textValue, forType: .string)
            let nsColor = NSColor(srgbRed: r, green: g, blue: b, alpha: a)
            didWrite = pasteboard.writeObjects([item])
            if !plainTextOnly {
                // Also attach NSColor data for color-aware macOS apps
                if let archived = try? NSKeyedArchiver.archivedData(withRootObject: nsColor, requiringSecureCoding: true) {
                    pasteboard.setData(archived, forType: .color)
                }
            }

        case .image(let fileName, _, _, _):
            let fileURL = Self.mediaDirectory.appendingPathComponent(fileName)
            autoreleasepool {
                if let pngData = try? Data(contentsOf: fileURL) {
                    let item = NSPasteboardItem()
                    item.setString(fileURL.absoluteString, forType: .fileURL)
                    item.setData(pngData, forType: .png)
                    if let image = NSImage(data: pngData), let tiffData = image.tiffRepresentation {
                        item.setData(tiffData, forType: .tiff)
                    }
                    didWrite = pasteboard.writeObjects([item])
                }
            }

        case .files(let paths):
            if plainTextOnly {
                didWrite = pasteboard.setString(paths.joined(separator: "\n"), forType: .string)
            } else {
                let existingURLs = paths
                    .filter { FileManager.default.fileExists(atPath: $0) }
                    .map { URL(fileURLWithPath: $0) }
                if !existingURLs.isEmpty {
                    didWrite = ClipboardFilePasteboard(existingURLs).write(to: pasteboard)
                } else {
                    didWrite = pasteboard.setString(paths.joined(separator: "\n"), forType: .string)
                }
            }
        }

        // Sync changeCount immediately so our own write does not re-trigger monitoring
        lastChangeCount = pasteboard.changeCount
        lastObservedPlainText = Self.clipboardTextFingerprint(pasteboard, plainOnly: true, respectPrivacy: ignoreConcealedItems)

        if didWrite {
            triggerFeedback(for: entry.id, label: plainTextOnly ? "已複製純文字" : "已複製")
        }
    }

    func copyFileAsImage(_ entry: ClipboardEntry) {
        guard case .files(let paths) = entry.content,
              paths.count == 1,
              let path = paths.first,
              let image = NSImage(contentsOfFile: path) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        if let tiff = image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
            if let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                item.setData(png, forType: .png)
            }
        }
        if pasteboard.writeObjects([item]) {
            lastChangeCount = pasteboard.changeCount
            triggerFeedback(for: entry.id, label: "已複製圖片")
        }
    }

    func openLink(_ entry: ClipboardEntry) {
        guard case .link(let urlString, _) = entry.content,
              let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }

    func revealInFinder(_ entry: ClipboardEntry) {
        switch entry.content {
        case .files(let paths):
            let existing = paths
                .filter { FileManager.default.fileExists(atPath: $0) }
                .map { URL(fileURLWithPath: $0) }
            guard !existing.isEmpty else { return }
            NSWorkspace.shared.activateFileViewerSelecting(existing)
        case .image(let fileName, _, _, _):
            let url = Self.mediaDirectory.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: url.path) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        default:
            break
        }
    }

    func openItem(_ entry: ClipboardEntry) {
        switch entry.content {
        case .files(let paths):
            if let first = paths.first, FileManager.default.fileExists(atPath: first) {
                NSWorkspace.shared.open(URL(fileURLWithPath: first))
            }
        case .image(let fileName, _, _, _):
            let url = Self.mediaDirectory.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: url.path) {
                NSWorkspace.shared.open(url)
            }
        case .link:
            openLink(entry)
        default:
            break
        }
    }

    func saveImageToDesktop(_ entry: ClipboardEntry) {
        guard case .image(let fileName, _, _, _) = entry.content else { return }
        let sourceURL = Self.mediaDirectory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: sourceURL.path),
              let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first else { return }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let baseName = "Clip_\(formatter.string(from: Date()))"
        var destURL = desktop.appendingPathComponent("\(baseName).png")
        var suffix = 1
        while FileManager.default.fileExists(atPath: destURL.path) {
            destURL = desktop.appendingPathComponent("\(baseName)_\(suffix).png")
            suffix += 1
        }
        do {
            try FileManager.default.copyItem(at: sourceURL, to: destURL)
            triggerFeedback(for: entry.id, label: "已存到桌面")
            NSWorkspace.shared.activateFileViewerSelecting([destURL])
        } catch {
            print("⚠️ CopyBook saveImageToDesktop failed: \(error)")
        }
    }

    func isSingleImageFile(_ entry: ClipboardEntry) -> Bool {
        guard case .files(let paths) = entry.content,
              paths.count == 1,
              let first = paths.first else { return false }
        let ext = URL(fileURLWithPath: first).pathExtension.lowercased()
        return Self.imageFileExtensions.contains(ext) && FileManager.default.fileExists(atPath: first)
    }

    private func triggerFeedback(for id: UUID, label: String) {
        feedbackResetWorkItem?.cancel()
        withAnimation(.easeOut(duration: 0.12)) {
            lastCopiedEntryID = id
            feedbackMessage = label
        }
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.2)) {
                if self?.lastCopiedEntryID == id {
                    self?.lastCopiedEntryID = nil
                    self?.feedbackMessage = nil
                }
            }
        }
        feedbackResetWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    // MARK: - Thumbnails

    static func thumbnailKey(for entry: ClipboardEntry) -> NSString {
        switch entry.content {
        case .image(let fileName, _, _, _):
            return fileName as NSString
        case .files(let paths):
            return ("file:" + (paths.first ?? entry.id.uuidString)) as NSString
        default:
            return entry.id.uuidString as NSString
        }
    }

    func cachedThumbnail(for entry: ClipboardEntry) -> NSImage? {
        thumbnailCache.object(forKey: Self.thumbnailKey(for: entry))
    }

    func loadThumbnail(for entry: ClipboardEntry, completion: @escaping (NSImage?) -> Void) {
        let key = Self.thumbnailKey(for: entry)
        if let cached = thumbnailCache.object(forKey: key) {
            completion(cached)
            return
        }

        switch entry.content {
        case .image(let fileName, _, _, _):
            let url = Self.mediaDirectory.appendingPathComponent(fileName)
            storageQueue.async { [weak self] in
                let thumb: NSImage? = autoreleasepool {
                    Self.makeImageThumbnail(fromURL: url, maxPixelSize: 220)
                }
                if let thumb {
                    self?.thumbnailCache.setObject(thumb, forKey: key)
                }
                DispatchQueue.main.async {
                    completion(thumb)
                }
            }

        case .files(let paths):
            guard let firstPath = paths.first else {
                completion(nil)
                return
            }
            let url = URL(fileURLWithPath: firstPath)
            guard FileManager.default.fileExists(atPath: firstPath) else {
                completion(nil)
                return
            }
            let ext = url.pathExtension.lowercased()
            if Self.imageFileExtensions.contains(ext) {
                storageQueue.async { [weak self] in
                    let thumb: NSImage? = autoreleasepool {
                        Self.makeImageThumbnail(fromURL: url, maxPixelSize: 160)
                    }
                    DispatchQueue.main.async {
                        let resolved = thumb ?? NSWorkspace.shared.icon(forFile: firstPath)
                        self?.thumbnailCache.setObject(resolved, forKey: key)
                        completion(resolved)
                    }
                }
            } else {
                let scale = NSScreen.main?.backingScaleFactor ?? 2.0
                let request = QLThumbnailGenerator.Request(
                    fileAt: url,
                    size: CGSize(width: 64, height: 64),
                    scale: scale,
                    representationTypes: .all
                )
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
                    let cgThumb = rep?.cgImage
                    DispatchQueue.main.async {
                        let image: NSImage
                        if let cgThumb {
                            image = NSImage(cgImage: cgThumb, size: NSSize(width: 64, height: 64))
                        } else {
                            image = NSWorkspace.shared.icon(forFile: firstPath)
                        }
                        self?.thumbnailCache.setObject(image, forKey: key)
                        completion(image)
                    }
                }
            }

        default:
            completion(nil)
        }
    }

    // MARK: - Persistence & Media Files

    private func scheduleAutoSaveIfNeeded() {
        guard shouldSaveCopyBook else { return }
        pendingSaveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.saveToDisk()
        }
        pendingSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    func saveToDisk() {
        let shouldSave = shouldSaveCopyBook
        let snapshot = entries
        storageQueue.async { [weak self] in
            self?.writeSnapshot(snapshot, shouldSave: shouldSave)
        }
    }

    private func saveToDiskSync() {
        let shouldSave = shouldSaveCopyBook
        let snapshot = entries
        storageQueue.sync {
            writeSnapshot(snapshot, shouldSave: shouldSave)
        }
    }

    private func writeSnapshot(_ snapshot: [ClipboardEntry], shouldSave: Bool) {
        let fm = FileManager.default
        if !shouldSave {
            try? fm.removeItem(at: Self.historyFileURL)
            UserDefaults.standard.removeObject(forKey: "CopyBook")
            return
        }
        do {
            try fm.createDirectory(at: Self.baseDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(snapshot)
            try data.write(to: Self.historyFileURL, options: .atomic)
            pruneOrphanedMedia(referencedEntries: snapshot)
        } catch {
            print("⚠️ CopyBook saveToDisk failed: \(error)")
        }
    }

    func loadFromDisk() {
        guard shouldSaveCopyBook else {
            entries = []
            clearDiskStorage()
            return
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: Self.historyFileURL.path),
           let data = try? Data(contentsOf: Self.historyFileURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let decoded = try? decoder.decode([ClipboardEntry].self, from: data) {
                let validEntries = decoded.filter { entry in
                    if case .image(let fileName, _, _, _) = entry.content {
                        return fm.fileExists(atPath: Self.mediaDirectory.appendingPathComponent(fileName).path)
                    }
                    return true
                }
                entries = validEntries
                trimUnpinnedIfNeeded()
                let snapshot = entries
                storageQueue.async { [weak self] in
                    self?.pruneOrphanedMedia(referencedEntries: snapshot)
                }
                return
            }
        }

        // Seamless migration from legacy UserDefaults "CopyBook" [String]
        if let legacyTexts = UserDefaults.standard.stringArray(forKey: "CopyBook") {
            var migrated: [ClipboardEntry] = []
            var seenHashes = Set<String>()
            for raw in legacyTexts.reversed() {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let content: ClipboardContent
                let hash: String
                if let parsed = Self.parseHexColor(trimmed) {
                    content = .color(hex: parsed.hex, red: parsed.r, green: parsed.g, blue: parsed.b, alpha: parsed.a, rawText: raw)
                    hash = Self.sha256Hex("color:" + parsed.hex + ":" + raw)
                } else if Self.isValidWebURL(trimmed) {
                    content = .link(urlString: trimmed, title: nil)
                    hash = Self.sha256Hex("link:" + trimmed)
                } else {
                    content = .text(raw)
                    hash = Self.sha256Hex("text:" + raw)
                }
                guard seenHashes.insert(hash).inserted else { continue }
                migrated.append(ClipboardEntry(content: content, contentHash: hash))
            }
            entries = migrated
            trimUnpinnedIfNeeded()
            saveToDisk()
        } else {
            entries = []
        }
    }

    private func clearDiskStorage() {
        storageQueue.async {
            let fm = FileManager.default
            try? fm.removeItem(at: Self.historyFileURL)
            try? fm.removeItem(at: Self.mediaDirectory)
        }
    }

    private func pruneOrphanedMedia(referencedEntries: [ClipboardEntry]) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: Self.mediaDirectory.path) else { return }
        let referenced = Set(referencedEntries.compactMap { $0.content.associatedMediaFileName })
        for file in files where !referenced.contains(file) {
            try? fm.removeItem(at: Self.mediaDirectory.appendingPathComponent(file))
        }
    }

    private func deleteMediaFileAsync(_ fileName: String) {
        storageQueue.async {
            let url = Self.mediaDirectory.appendingPathComponent(fileName).standardizedFileURL
            guard StorageRetentionPolicy.owns(url, within: Self.mediaDirectory) else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func saveMediaData(_ data: Data, ext: String) -> String? {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: Self.mediaDirectory, withIntermediateDirectories: true)
            let fileName = "\(UUID().uuidString).\(ext)"
            let dest = Self.mediaDirectory.appendingPathComponent(fileName)
            try data.write(to: dest, options: .atomic)
            return fileName
        } catch {
            print("⚠️ CopyBook saveMediaData failed: \(error)")
            return nil
        }
    }

    private struct ProcessedImage {
        let fileName: String
        let width: Int
        let height: Int
        let byteCount: Int
        let hash: String
        let thumbnail: NSImage?
    }

    private func processAndSaveImageData(_ data: Data, isAlreadyPNG: Bool) -> ProcessedImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0 && height > 0 else { return nil }

        let pngData: Data
        if isAlreadyPNG {
            pngData = data
        } else {
            let mutableData = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                mutableData,
                UTType.png.identifier as CFString,
                1,
                nil
            ) else { return nil }
            CGImageDestinationAddImage(destination, cgImage, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            pngData = mutableData as Data
        }

        guard let fileName = saveMediaData(pngData, ext: "png") else { return nil }
        let hash = Self.sha256Hex(data: pngData, prefix: "img:")
        let thumbnail = Self.makeImageThumbnail(fromData: pngData, maxPixelSize: 220)
        return ProcessedImage(
            fileName: fileName,
            width: width,
            height: height,
            byteCount: pngData.count,
            hash: hash,
            thumbnail: thumbnail
        )
    }

    private static func makeImageThumbnail(fromURL url: URL, maxPixelSize: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return createThumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    private static func makeImageThumbnail(fromData data: Data, maxPixelSize: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return createThumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    private static func createThumbnail(from source: CGImageSource, maxPixelSize: Int) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgThumb, size: NSSize(width: cgThumb.width, height: cgThumb.height))
    }

    // MARK: - Parsing & Hashing Helpers

    private static func sha256Hex(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func sha256Hex(data: Data, prefix: String) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(prefix.utf8))
        hasher.update(data: data)
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func isValidWebURL(_ text: String) -> Bool {
        guard text.count <= 2048,
              !text.contains("\n"),
              !text.contains("\r"),
              !text.contains(" "),
              !text.contains("\t") else { return false }
        let lower = text.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return false }
        guard let url = URL(string: text),
              let host = url.host,
              !host.isEmpty,
              (host.contains(".") || host.lowercased() == "localhost") else { return false }
        return true
    }

    private static func looksLikeImageURL(_ text: String) -> Bool {
        guard isValidWebURL(text), let url = URL(string: text) else { return false }
        return imageFileExtensions.contains(url.pathExtension.lowercased())
    }

    private static func formatHex(r: Double, g: Double, b: Double, a: Double) -> String {
        let ri = max(0, min(255, Int((r * 255).rounded())))
        let gi = max(0, min(255, Int((g * 255).rounded())))
        let bi = max(0, min(255, Int((b * 255).rounded())))
        let ai = max(0, min(255, Int((a * 255).rounded())))
        if ai < 255 {
            return String(format: "#%02X%02X%02X%02X", ri, gi, bi, ai)
        }
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    private static func parseHexColor(_ text: String) -> (hex: String, r: Double, g: Double, b: Double, a: Double)? {
        guard text.hasPrefix("#") else { return nil }
        let hexDigits = String(text.dropFirst())
        guard hexDigits.count == 3 || hexDigits.count == 6 || hexDigits.count == 8 else { return nil }
        guard hexDigits.allSatisfy({ $0.isHexDigit }) else { return nil }

        let expanded: String
        if hexDigits.count == 3 {
            expanded = hexDigits.map { "\($0)\($0)" }.joined() + "FF"
        } else if hexDigits.count == 6 {
            expanded = hexDigits + "FF"
        } else {
            expanded = hexDigits
        }

        guard let value = UInt32(expanded, radix: 16) else { return nil }
        let r = Double((value >> 24) & 0xFF) / 255.0
        let g = Double((value >> 16) & 0xFF) / 255.0
        let b = Double((value >> 8) & 0xFF) / 255.0
        let a = Double(value & 0xFF) / 255.0
        let normalized = hexDigits.count == 8 ? "#\(hexDigits.uppercased())" : formatHex(r: r, g: g, b: b, a: 1.0)
        return (normalized, r, g, b, a)
    }
}

// MARK: - CopyBook Views

struct CopyBookScroller: View {
    var body: some View {
        CopyBook()
            .frame(height: 52)
            .frame(maxWidth: .infinity)
    }
}

struct CopyBook: View {
    @ObservedObject private var manager = ClipboardManager.shared

    var body: some View {
        cardStrip
            .padding(.horizontal, 2)
            .contextMenu {
                Button {
                    manager.captureCurrentPasteboardNow()
                } label: {
                    Label("抓取目前剪貼簿", systemImage: "plus.circle")
                }
                Button {
                    manager.setAutoRecordEnabled(!manager.isAutoRecordEnabled)
                } label: {
                    Label(
                        manager.isAutoRecordEnabled ? "暫停自動記錄" : "開啟自動記錄",
                        systemImage: manager.isAutoRecordEnabled ? "pause.circle" : "record.circle"
                    )
                }
                if !manager.entries.isEmpty {
                    Divider()
                    if manager.pinnedCount > 0 && manager.pinnedCount < manager.entries.count {
                        Button {
                            manager.clearAll(keepPinned: true)
                        } label: {
                            Label("清除未釘選項目", systemImage: "eraser")
                        }
                    }
                    Button(role: .destructive) {
                        manager.clearAll(keepPinned: false)
                    } label: {
                        Label("清除全部紀錄", systemImage: "trash")
                    }
                }
            }
    }

    @ViewBuilder
    private var cardStrip: some View {
        if manager.entries.isEmpty {
            Button {
                manager.captureCurrentPasteboardNow()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "clipboard")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.35))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("尚無剪貼簿紀錄")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                        Text(manager.isAutoRecordEnabled ? "複製文字、圖片或檔案將自動保存" : "點擊抓取目前剪貼簿")
                            .font(.system(size: 8))
                            .foregroundStyle(.white.opacity(0.35))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.1), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
                )
            }
            .buttonStyle(.plain)
            .help("點擊抓取目前系統剪貼簿內容")
        } else {
            HStack(spacing: 6) {
                if !manager.isAutoRecordEnabled {
                    ManualCaptureTile {
                        manager.captureCurrentPasteboardNow()
                    }
                }

                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 6) {
                            ForEach(manager.entries) { entry in
                                ClipboardEntryCard(entry: entry)
                                    .id(entry.id)
                            }
                        }
                        .padding(.vertical, 1)
                    }
                    .scrollIndicators(.hidden)
                    .frame(height: 51)
                    .onChange(of: manager.latestEntry?.id) { _, newID in
                        if let targetID = newID {
                            withAnimation(.easeOut(duration: 0.25)) {
                                proxy.scrollTo(targetID, anchor: .leading)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct ManualCaptureTile: View {
    let action: () -> Void
    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(isHovered ? 0.95 : 0.65))
                .frame(width: 30, height: 49)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.white.opacity(isHovered ? 0.14 : 0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            Color.white.opacity(isHovered ? 0.32 : 0.16),
                            style: StrokeStyle(lineWidth: 0.9, dash: [3, 2.5])
                        )
                )
                .scaleEffect(isHovered ? 1.03 : 1.0)
                .animation(.easeOut(duration: 0.14), value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help("加入目前剪貼簿內容")
    }
}

// MARK: - Individual Entry Card

private struct ClipboardEntryCard: View {
    let entry: ClipboardEntry
    @ObservedObject private var manager = ClipboardManager.shared
    @State private var isHovered: Bool = false
    @State private var thumbnail: NSImage? = nil

    private let cardWidth: CGFloat = 94
    private let cardHeight: CGFloat = 49

    private var isShowingFeedback: Bool {
        manager.lastCopiedEntryID == entry.id
    }

    var body: some View {
        ZStack {
            cardContent
                .frame(width: cardWidth, height: cardHeight)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.white.opacity(isHovered ? 0.14 : 0.08))
                )
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: entry.isPinned ? 1.0 : 0.8)
                )

            // Persistent subtle pin indicator when not hovering
            if entry.isPinned && !isHovered && !isShowingFeedback {
                VStack {
                    HStack {
                        Spacer()
                        Image(systemName: "pin.fill")
                            .font(.system(size: 7.5, weight: .bold))
                            .foregroundStyle(.orange)
                            .padding(3)
                            .background(Color.black.opacity(0.65), in: Circle())
                            .padding(3)
                    }
                    Spacer()
                }
            }

            // Hover quick controls (Pin + Delete)
            if isHovered && !isShowingFeedback {
                VStack {
                    HStack(spacing: 3) {
                        Spacer()
                        Button {
                            manager.togglePin(entry)
                        } label: {
                            Image(systemName: entry.isPinned ? "pin.fill" : "pin")
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundStyle(entry.isPinned ? .orange : .white.opacity(0.85))
                                .frame(width: 15, height: 15)
                                .background(Color.black.opacity(0.75), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help(entry.isPinned ? "取消釘選" : "釘選項目")

                        Button {
                            withAnimation(.easeOut(duration: 0.15)) {
                                manager.remove(entry)
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundStyle(.white.opacity(0.85))
                                .frame(width: 15, height: 15)
                                .background(Color.black.opacity(0.75), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("刪除此筆紀錄")
                    }
                    .padding(3)
                    Spacer()
                }
                .transition(.opacity)
            }

            // Copy confirmation overlay
            if isShowingFeedback {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.black.opacity(0.82))
                    .overlay {
                        VStack(spacing: 2) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(.green)
                            Text(manager.feedbackMessage ?? "已複製")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                    }
                    .transition(.opacity)
            }
        }
        .frame(width: cardWidth, height: cardHeight)
        .scaleEffect(isHovered ? 1.02 : 1.0)
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture {
            handlePrimaryTap()
        }
        .contextMenu {
            contextMenuItems
        }
        .help(tooltipText)
        .onAppear {
            loadThumbnailIfNeeded()
        }
        .onChange(of: entry.id) { _, _ in
            thumbnail = nil
            loadThumbnailIfNeeded()
        }
    }

    private var borderColor: Color {
        if isShowingFeedback {
            return Color.green.opacity(0.8)
        }
        if entry.isPinned {
            return Color.orange.opacity(isHovered ? 0.85 : 0.55)
        }
        return Color.white.opacity(isHovered ? 0.28 : 0.12)
    }

    // MARK: - Type-Specific Card Bodies

    @ViewBuilder
    private var cardContent: some View {
        switch entry.content {
        case .image(_, let width, let height, _):
            imageCardBody(width: width, height: height)

        case .files(let paths):
            filesCardBody(paths: paths)

        case .link(let urlString, let title):
            linkCardBody(urlString: urlString, title: title)

        case .color(let hex, let r, let g, let b, let a, _):
            colorCardBody(hex: hex, r: r, g: g, b: b, a: a)

        case .richText(let plain, _):
            textCardBody(text: plain, isRich: true)

        case .text(let str):
            textCardBody(text: str, isRich: false)
        }
    }

    private func imageCardBody(width: Int, height: Int) -> some View {
        ZStack(alignment: .bottomLeading) {
            if let img = thumbnail {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: cardWidth, height: cardHeight)
                    .clipped()
            } else {
                Rectangle()
                    .fill(Color.white.opacity(0.06))
                    .overlay {
                        Image(systemName: "photo")
                            .font(.system(size: 16))
                            .foregroundStyle(.white.opacity(0.4))
                    }
            }

            LinearGradient(
                colors: [.clear, .black.opacity(0.75)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 20)

            HStack(spacing: 3) {
                Image(systemName: "photo.fill")
                    .font(.system(size: 7.5))
                    .foregroundStyle(.cyan)
                Text("\(width)×\(height)")
                    .font(.system(size: 8, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
            }
            .padding(.horizontal, 5)
            .padding(.bottom, 3)
        }
    }

    private func filesCardBody(paths: [String]) -> some View {
        let firstPath = paths.first ?? ""
        let fileURL = URL(fileURLWithPath: firstPath)
        let fileName = fileURL.lastPathComponent
        let exists = FileManager.default.fileExists(atPath: firstPath)
        let extLower = fileURL.pathExtension.lowercased()
        let extLabel = extLower.uppercased()
        let isImageFile = ["png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "tiff", "tif", "bmp", "avif"].contains(extLower)

        return HStack(spacing: 6) {
            Group {
                if let img = thumbnail {
                    if isImageFile {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 28, height: 28)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    } else {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 28, height: 28)
                    }
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: firstPath))
                        .resizable()
                        .scaledToFit()
                        .frame(width: 28, height: 28)
                }
            }
            .opacity(exists ? 1.0 : 0.45)

            VStack(alignment: .leading, spacing: 2) {
                MarqueeText(text: fileName.isEmpty ? "檔案" : fileName,
                            speed: 30, TextColor: .white.opacity(exists ? 0.92 : 0.5),
                            font: .system(size: 9.5), fontWeight: .semibold,
                            alignment: .leading, mode: .continuous)

                if paths.count > 1 {
                    Text("+\(paths.count - 1) 個檔案")
                        .font(.system(size: 7.5, weight: .semibold))
                        .foregroundStyle(.cyan)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.cyan.opacity(0.18), in: Capsule())
                } else if !exists {
                    Text("找不到檔案")
                        .font(.system(size: 7.5, weight: .medium))
                        .foregroundStyle(.orange)
                } else {
                    let typeLabel = extLabel.isEmpty
                        ? (entry.content.systemImageName == "folder.fill" ? "資料夾" : "檔案")
                        : extLabel
                    MarqueeText(text: typeLabel, speed: 30, TextColor: .white.opacity(0.45),
                                font: .system(size: 7.5, design: .monospaced), fontWeight: .medium,
                                alignment: .leading, mode: .continuous)
                }
            }
        }
        .padding(.horizontal, 6)
    }

    private func linkCardBody(urlString: String, title: String?) -> some View {
        let url = URL(string: urlString)
        let host = (url?.host ?? urlString).replacingOccurrences(of: "www.", with: "")
        let subtitle: String = {
            if let title, !title.isEmpty { return title }
            let path = url?.path ?? ""
            return path.isEmpty || path == "/" ? urlString : path
        }()

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                Image(systemName: "link")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.cyan)
                MarqueeText(text: host, speed: 30, TextColor: .white.opacity(0.95),
                            font: .system(size: 9.5), fontWeight: .semibold,
                            alignment: .leading, mode: .continuous)
            }
            MarqueeText(text: subtitle, speed: 30, TextColor: .white.opacity(0.55),
                        font: .system(size: 8), alignment: .leading, mode: .continuous)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func colorCardBody(hex: String, r: Double, g: Double, b: Double, a: Double) -> some View {
        HStack(spacing: 7) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(0.15))
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(red: r, green: g, blue: b, opacity: a))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.3), lineWidth: 0.8)
                    )
            }
            .frame(width: 24, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(hex)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text("色碼")
                    .font(.system(size: 7.5))
                    .foregroundStyle(.white.opacity(0.5))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
    }

    private func textCardBody(text: String, isRich: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            MarqueeText(text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                        speed: 30, TextColor: .white.opacity(0.92),
                        font: .system(size: 9.5), fontWeight: .medium,
                        alignment: .leading, mode: .continuous)

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                if isRich {
                    Text("RTF")
                        .font(.system(size: 7, weight: .bold, design: .monospaced))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 3)
                        .padding(.vertical, 0.5)
                        .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 3))
                }
                if let source = entry.sourceAppName, !source.isEmpty {
                    MarqueeText(text: source, speed: 30, TextColor: .white.opacity(0.4),
                                font: .system(size: 7.5), alignment: .leading, mode: .continuous)
                } else {
                    Text("\(text.count) 字")
                        .font(.system(size: 7.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Actions & Context Menu

    private func handlePrimaryTap() {
        if NSEvent.modifierFlags.contains(.command) {
            switch entry.content {
            case .link:
                manager.openLink(entry)
                return
            case .files:
                manager.revealInFinder(entry)
                return
            case .image:
                manager.openItem(entry)
                return
            default:
                break
            }
        }
        manager.copyToPasteboard(entry)
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        Button {
            manager.copyToPasteboard(entry)
        } label: {
            Label("複製", systemImage: "doc.on.doc")
        }

        switch entry.content {
        case .richText:
            Button {
                manager.copyToPasteboard(entry, plainTextOnly: true)
            } label: {
                Label("僅複製純文字", systemImage: "doc.plaintext")
            }

        case .link:
            Button {
                manager.openLink(entry)
            } label: {
                Label("在瀏覽器開啟", systemImage: "safari")
            }

        case .files:
            Button {
                manager.revealInFinder(entry)
            } label: {
                Label("在 Finder 中顯示", systemImage: "folder")
            }
            Button {
                manager.openItem(entry)
            } label: {
                Label("開啟檔案", systemImage: "arrow.up.forward.app")
            }
            if manager.isSingleImageFile(entry) {
                Button {
                    manager.copyFileAsImage(entry)
                } label: {
                    Label("以圖片格式複製", systemImage: "photo")
                }
            }
            Button {
                manager.copyToPasteboard(entry, plainTextOnly: true)
            } label: {
                Label("複製檔案路徑", systemImage: "text.quote")
            }

        case .image:
            Button {
                manager.openItem(entry)
            } label: {
                Label("以預覽程式檢視", systemImage: "eye")
            }
            Button {
                manager.saveImageToDesktop(entry)
            } label: {
                Label("儲存圖片到桌面", systemImage: "square.and.arrow.down")
            }

        default:
            EmptyView()
        }

        Divider()

        Button {
            manager.togglePin(entry)
        } label: {
            Label(entry.isPinned ? "取消釘選" : "釘選到最前", systemImage: entry.isPinned ? "pin.slash" : "pin")
        }

        Button(role: .destructive) {
            manager.remove(entry)
        } label: {
            Label("刪除", systemImage: "trash")
        }
    }

    private func loadThumbnailIfNeeded() {
        switch entry.content {
        case .image, .files:
            if let cached = manager.cachedThumbnail(for: entry) {
                thumbnail = cached
                return
            }
            let expectedID = entry.id
            manager.loadThumbnail(for: entry) { img in
                if entry.id == expectedID {
                    thumbnail = img
                }
            }
        default:
            break
        }
    }

    private var tooltipText: String {
        let timeStr = Self.tooltipTimeFormatter.string(from: entry.createdAt)
        var header = "[\(entry.content.kindLabel)] \(timeStr)"
        if let app = entry.sourceAppName, !app.isEmpty {
            header += " · \(app)"
        }

        let detail: String
        switch entry.content {
        case .text(let s), .richText(let s, _):
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            detail = trimmed.count > 260 ? String(trimmed.prefix(260)) + "…" : trimmed
        case .link(let urlString, let title):
            detail = (title.map { "\($0)\n" } ?? "") + urlString + "\n(⌘+點擊 直接開啟)"
        case .color(let hex, _, _, _, _, let raw):
            detail = raw ?? hex
        case .image(_, let w, let h, let bytes):
            let sizeText = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            detail = "\(w) × \(h) px (\(sizeText))\n點擊複製 · ⌘+點擊 預覽原圖"
        case .files(let paths):
            let shown = paths.prefix(5).joined(separator: "\n")
            let extra = paths.count > 5 ? "\n…等共 \(paths.count) 個項目" : ""
            detail = shown + extra + "\n點擊複製 · ⌘+點擊 在 Finder 顯示"
        }
        return "\(header)\n\(detail)"
    }

    private static let tooltipTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

// MARK: - Hidden-State Copy Toast Pill

struct CopyToastView: View {
    static let previewWidth: CGFloat = 80
    static let compactWidth: CGFloat = 158

    @ObservedObject private var manager = ClipboardManager.shared
    @State private var thumbnail: NSImage? = nil

    private var entry: ClipboardEntry? {
        manager.toastEntry ?? manager.latestEntry
    }

    var body: some View {
        Group {
            if IslandTypeManager.hasObstructedCenter {
                NotchCenteredLayout {
                    confirmation
                    PhysicalNotchSpacer(width: PhysicalNotchSpacer.reservedWidth(on: ScreenMonitor.getNowScreen()))
                    preview
                }
            } else {
                HStack(spacing: 8) {
                    confirmation
                    preview
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            loadThumbnail()
        }
        .onChange(of: manager.toastToken) { _, _ in
            thumbnail = nil
            loadThumbnail()
        }
    }

    private var confirmation: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.green)
                .symbolEffect(.bounce, value: manager.toastToken)
            Text("已複製")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var preview: some View {
        HStack(spacing: 0) {
            if let entry {
                rightPreview(for: entry)
                    .id(manager.toastToken)
            }
        }
        .frame(maxWidth: Self.previewWidth, alignment: .leading)
    }

    @ViewBuilder
    private func rightPreview(for entry: ClipboardEntry) -> some View {
        switch entry.content {
        case .image:
            HStack(spacing: 4) {
                if let img = thumbnail {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 18, height: 18)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                } else {
                    Image(systemName: "photo.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.cyan)
                }
                Text("圖片")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }

        case .files(let paths):
            let firstPath = paths.first ?? ""
            let label = paths.count > 1
                ? "\(paths.count) 個檔案"
                : URL(fileURLWithPath: firstPath).lastPathComponent
            HStack(spacing: 4) {
                if let img = thumbnail {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 17, height: 17)
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: firstPath))
                        .resizable()
                        .scaledToFit()
                        .frame(width: 17, height: 17)
                }
                scrollingPreview(label)
            }
            .frame(width: Self.previewWidth)

        case .link(let urlString, _):
            let host = (URL(string: urlString)?.host ?? urlString)
                .replacingOccurrences(of: "www.", with: "")
            HStack(spacing: 4) {
                Image(systemName: "link")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.cyan)
                scrollingPreview(host)
            }
            .frame(width: Self.previewWidth)

        case .color(let hex, let r, let g, let b, let a, _):
            HStack(spacing: 4) {
                Circle()
                    .fill(Color(red: r, green: g, blue: b, opacity: a))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 0.8))
                    .frame(width: 12, height: 12)
                Text(hex)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
            }

        case .richText(let plain, _), .text(let plain):
            scrollingPreview(plain.trimmingCharacters(in: .whitespacesAndNewlines), opacity: 0.78)
                .frame(width: Self.previewWidth)
        }
    }

    private func scrollingPreview(_ text: String, opacity: Double = 0.85) -> some View {
        MarqueeText(text: text, speed: 40, delay: 0.25, TextColor: .white.opacity(opacity),
                    font: .system(size: 10.5), fontWeight: .medium,
                    alignment: .leading, mode: .continuous)
    }

    private func loadThumbnail() {
        guard let entry else { return }
        switch entry.content {
        case .image, .files:
            if let cached = manager.cachedThumbnail(for: entry) {
                thumbnail = cached
                return
            }
            let expectedToken = manager.toastToken
            manager.loadThumbnail(for: entry) { img in
                if manager.toastToken == expectedToken {
                    thumbnail = img
                }
            }
        default:
            break
        }
    }
}
