// Local-only lookup of iPhone Mirroring placeholder application icons.
// Only already-observed notification bundle IDs are matched. No notification
// messages, app inventory, network requests, or persistent copies are needed.
import Foundation
import AppKit
import Combine
import ImageIO

struct IslandRemoteIconScan {
    let icons: [String: CGImage]
    let caches: Int
    let bundles: Int
    let matched: Int
    let denied: Bool

    var summary: String {
        "快取 \(caches) · 檢查 \(bundles) 個 bundle · 符合 \(matched) · 圖示 \(icons.count)" +
            (denied ? " · 部分或全部目錄無法讀取" : "")
    }
}

enum IslandRemoteIconScanner {
    private static let cacheNames = ["Placeholders-v2.noindex", "Placeholders.noindex"]
    private static let maxEntries = 12_000
    private static let maxDepth = 5
    private static let maxIconBytes = 8_000_000

    // The lookup is intentionally confined to documented/observed placeholder
    // cache names, not a recursive scan of the user's daemon containers.
    static func scan(home: URL, identifiers: Set<String>) -> IslandRemoteIconScan {
        guard !identifiers.isEmpty else {
            return .init(icons: [:], caches: 0, bundles: 0, matched: 0, denied: false)
        }
        let fm = FileManager.default
        let root = home.appendingPathComponent("Library/Daemon Containers", isDirectory: true)
        var denied = false
        var icons: [String: CGImage] = [:]
        var cacheCount = 0
        var bundleCount = 0
        var matches = 0
        var remaining = maxEntries

        func accessDenied(_ error: Error) -> Bool {
            let ns = error as NSError
            return (ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError) ||
                   (ns.domain == NSPOSIXErrorDomain && [1, 13].contains(ns.code)) ||
                   (ns.userInfo[NSUnderlyingErrorKey] as? NSError).map {
                       $0.domain == NSPOSIXErrorDomain && [1, 13].contains($0.code)
                   } == true
        }

        let containers: [URL]
        do {
            containers = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        } catch {
            return .init(icons: [:], caches: 0, bundles: 0, matched: 0, denied: accessDenied(error))
        }
        for container in containers where UUID(uuidString: container.lastPathComponent) != nil {
            guard remaining > 0, icons.count < identifiers.count else { break }
            let base = container.appendingPathComponent("Data/Library/Caches", isDirectory: true)
            for cacheName in cacheNames {
                guard remaining > 0, icons.count < identifiers.count else { break }
                let cache = base.appendingPathComponent(cacheName, isDirectory: true)
                do {
                    // Distinguish a missing cache from a permission failure.
                    _ = try fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil, options: [])
                } catch {
                    if accessDenied(error) { denied = true }
                    continue
                }
                cacheCount += 1
                guard let enumerator = fm.enumerator(at: cache,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsPackageDescendants],
                    errorHandler: { _, error in
                        if accessDenied(error) { denied = true }
                        return true
                    }) else { continue }
                for case let bundle as URL in enumerator {
                    remaining -= 1
                    if remaining <= 0 || icons.count == identifiers.count { break }
                    if enumerator.level > maxDepth {
                        enumerator.skipDescendants()
                        continue
                    }
                    let values = try? bundle.resourceValues(forKeys: [.isSymbolicLinkKey])
                    if values?.isSymbolicLink == true {
                        enumerator.skipDescendants()
                        continue
                    }
                    guard bundle.pathExtension.lowercased() == "app" else { continue }
                    enumerator.skipDescendants()
                    bundleCount += 1
                    guard let info = infoDictionary(bundle),
                          let raw = info["CFBundleIdentifier"] as? String else { continue }
                    let id = IslandNotificationAppIdentity.normalize(raw)
                    guard identifiers.contains(id), icons[id] == nil else { continue }
                    matches += 1
                    if let image = readIcon(bundle: bundle, info: info) { icons[id] = image }
                }
            }
        }
        return .init(icons: icons, caches: cacheCount, bundles: bundleCount, matched: matches, denied: denied)
    }

    // The caller obtained this exact URL from the matching remote LaunchServices
    // record. Still only decode icon resources in the bundle; never execute it.
    static func readRegisteredPlaceholder(_ bundle: URL) -> CGImage? {
        guard bundle.isFileURL, bundle.pathExtension.lowercased() == "app" else { return nil }
        let info = infoDictionary(bundle)
        #if DEBUG
        describeRegisteredPlaceholder(bundle, info: info)
        #endif
        // Some remote placeholders are minimal bundles; their icon resource
        // may exist even if no Info.plist is accessible.
        return readIcon(bundle: bundle, info: info ?? [:])
    }

    #if DEBUG
    private static func describeRegisteredPlaceholder(_ bundle: URL, info: [String: Any]?) {
        let fm = FileManager.default
        // Redact all names except recognized directory names, so device IDs,
        // app names and user account paths are not emitted in diagnostics.
        let known = Set(["Library", "Daemon Containers", "Data", "Caches", "Containers",
                         "Group Containers", "Application Support", "Documents",
                         "System", "private", "var", "folders", "PlaceholderApps",
                         "Placeholders", "Placeholders-v2.noindex", "Placeholders.noindex",
                         "InstalledPlaceholders", "GeneratedPlaceholders", "appplaceholdersyncd", "com.apple.appplaceholdersyncd"])
        let location = bundle.deletingLastPathComponent().pathComponents.map {
            known.contains($0) || $0.range(of: #"^Placeholders(-v[0-9]+)?(\.noindex)?$"#, options: .regularExpression) != nil ? $0 : "…"
        }.joined(separator: "/")
        let iconKeys = ["CFBundleIconFile", "CFBundleIconName", "CFBundleIconFiles",
                        "CFBundleIcons", "CFBundleIcons~ipad"].filter { info?[$0] != nil }
        let folders = ["", "Contents", "Contents/Resources", "Resources"]
        let shapes = folders.map { relative -> String in
            let directory = relative.isEmpty ? bundle : bundle.appendingPathComponent(relative, isDirectory: true)
            let label = relative.isEmpty ? "root" : relative
            do {
                let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [])
                let extensions = files.prefix(128).reduce(into: [String: Int]()) { counts, url in
                    let ext = url.pathExtension.lowercased()
                    if ["car", "png", "icns", "heic", "jpg", "jpeg", "icon", "plist", "pdf", "webp"].contains(ext) {
                        counts[ext, default: 0] += 1
                    }
                }
                let types = extensions.keys.sorted().map { "\($0)=\(extensions[$0, default: 0])" }.joined(separator: ",")
                return "\(label):\(files.count)[\(types)]"
            } catch {
                let ns = error as NSError
                return "\(label):error=\(ns.domain)/\(ns.code)"
            }
        }
        print("[DH-REMOTE-ICON] bundle path=\(location)/<app> · plist=\(info != nil) · icon keys=\(iconKeys.joined(separator: ",")) · \(shapes.joined(separator: " | "))")
    }
    #endif

    private static func infoDictionary(_ bundle: URL) -> [String: Any]? {
        for relative in ["Info.plist", "Contents/Info.plist"] {
            let url = bundle.appendingPathComponent(relative)
            guard url.resolvingSymlinksInPath().path.hasPrefix(bundle.resolvingSymlinksInPath().path + "/"),
                  let count = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  count <= 256_000, let data = try? Data(contentsOf: url),
                  let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                  let info = plist as? [String: Any] else { continue }
            return info
        }
        return nil
    }

    private static func readIcon(bundle: URL, info: [String: Any]) -> CGImage? {
        var names: [String] = []
        for key in ["CFBundleIconFile", "CFBundleIconName"] {
            if let value = info[key] as? String { names.append(value) }
        }
        if let values = info["CFBundleIconFiles"] as? [String] { names += values }
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            if let icons = info[key] as? [String: Any], let primary = icons["CFBundlePrimaryIcon"] as? [String: Any] {
                if let name = primary["CFBundleIconName"] as? String { names.append(name) }
                if let files = primary["CFBundleIconFiles"] as? [String] { names += files }
            }
        }
        names += ["AppIcon.icns", "Icon.icns", "AppIcon.png", "Icon.png", "icon.png", "icon.icns"]
        let folders = [bundle, bundle.appendingPathComponent("Contents/Resources", isDirectory: true), bundle.appendingPathComponent("Resources", isDirectory: true), bundle.appendingPathComponent("Contents", isDirectory: true)]
        let fm = FileManager.default
        var candidates: [URL] = []
        for folder in folders {
            for name in names.prefix(40) where !name.isEmpty && name != "." && name != ".." &&
                !name.contains("/") && !name.contains("\\") {
                let url = folder.appendingPathComponent(name)
                if !url.pathExtension.isEmpty { candidates.append(url) }
                else {
                    for suffix in [".icns", "@3x.png", "@2x.png", ".png"] {
                        candidates.append(folder.appendingPathComponent(name + suffix))
                    }
                }
            }
            // A bundle may use generated icon filenames. Inspect only its
            // immediate resources and only icon-named image files.
            let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            candidates += files.prefix(128).filter {
                let name = $0.deletingPathExtension().lastPathComponent.lowercased()
                return (name.contains("appicon") || name == "icon" || name.hasPrefix("icon@") ||
                        name.hasPrefix("icon-") || name.hasPrefix("icon_")) &&
                    ["png", "icns", "heic", "jpg", "jpeg", "webp"].contains($0.pathExtension.lowercased())
            }
        }
        let path = bundle.resolvingSymlinksInPath().path + "/"
        var seen = Set<URL>()
        for url in candidates where seen.insert(url).inserted {
            guard url.resolvingSymlinksInPath().path.hasPrefix(path),
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true, let size = values.fileSize, size > 0, size <= maxIconBytes,
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  CGImageSourceGetCount(source) > 0 else { continue }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 256,
                kCGImageSourceShouldCacheImmediately: true
            ]
            // Prefer the largest usable representation from an ICNS container.
            var best: CGImage?
            for index in 0..<min(CGImageSourceGetCount(source), 12) {
                if let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary),
                   image.width * image.height > (best.map { $0.width * $0.height } ?? 0) {
                    best = image
                }
            }
            if let best, best.width >= 24, best.height >= 24 { return best }
        }
        // macOS asset catalogs may contain the declared app icon rather than
        // a standalone PNG. Ask the bundle for that named resource only.
        let catalogExists = folders.contains { folder in
            let catalog = folder.appendingPathComponent("Assets.car")
            return catalog.resolvingSymlinksInPath().path.hasPrefix(path) &&
                fm.isReadableFile(atPath: catalog.path)
        }
        if catalogExists, let appBundle = Bundle(url: bundle) {
            for name in names.prefix(40) where !name.isEmpty && name != "." && name != ".." &&
                !name.contains("/") && !name.contains("\\") {
                let key = (name as NSString).deletingPathExtension
                guard let image = appBundle.image(forResource: NSImage.Name(key)) else { continue }
                var rect = CGRect(x: 0, y: 0, width: 128, height: 128)
                if let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
                   cg.width >= 24, cg.height >= 24, cg.width <= 1024, cg.height <= 1024 {
                    return cg
                }
            }
        }
        return nil
    }
}

final class IslandRemoteIconStore: ObservableObject {
    static let shared = IslandRemoteIconStore()
    @Published private(set) var images: [String: NSImage] = [:]
    @Published private(set) var registeredRemoteIDs: Set<String> = []
    @Published private(set) var status = "尚未檢查本機 iPhone 圖示快取"
    @Published private(set) var isScanning = false
    private let queue = DispatchQueue(label: "DynamicHelper.RemoteNotificationIcons", qos: .utility)
    private var attempts: [String: Date] = [:]
    private var pending: Set<String> = []
    private var pendingForce = false
    // Owned only by the serial utility queue; throttle filesystem misses separately.
    private var cacheRetryAfter = Date.distantPast

    func image(for identifiers: [String]) -> NSImage? {
        identifiers.lazy.compactMap { self.images[IslandNotificationAppIdentity.normalize($0)] }.first
    }

    func hasRemoteIdentity(for identifiers: [String]) -> Bool {
        identifiers.contains { registeredRemoteIDs.contains(IslandNotificationAppIdentity.normalize($0)) } || image(for: identifiers) != nil
    }

    // Main-thread caller. No disk/IPC work runs in the notification view or
    // the notification reader's timing-sensitive queue.
    func request(_ identifiers: [String], force: Bool = false) {
        let now = Date()
        let ids = Set(identifiers.map(IslandNotificationAppIdentity.normalize).filter {
            !$0.isEmpty && $0.count <= 250 && UUID(uuidString: $0) == nil
        })
        let candidates = ids.filter {
            images[$0] == nil && (force || now.timeIntervalSince(attempts[$0] ?? .distantPast) >= 300)
        }
        pending.formUnion(candidates)
        if force && !candidates.isEmpty { pendingForce = true }
        if force && candidates.isEmpty && !isScanning {
            status = ids.isEmpty ? "尚無已知通知 App，請先接收一則 iPhone 通知" : "已載入的圖示：\(ids.filter { images[$0] != nil }.count)"
        }
        beginIfNeeded()
    }

    private func beginIfNeeded() {
        guard !isScanning, !pending.isEmpty else { return }
        let ids = pending
        let force = pendingForce
        pendingForce = false
        pending.removeAll()
        isScanning = true
        status = "正在背景檢查本機圖示快取…"
        for id in ids { attempts[id] = Date() }
        queue.async { [weak self] in
            guard let self else { return }
            let result: IslandRemoteIconScan
            if force || Date() >= self.cacheRetryAfter {
                result = IslandRemoteIconScanner.scan(home: FileManager.default.homeDirectoryForCurrentUser, identifiers: ids)
                if result.caches == 0 { self.cacheRetryAfter = Date().addingTimeInterval(300) }
            } else {
                result = .init(icons: [:], caches: 0, bundles: 0, matched: 0, denied: false)
            }
            let missing = ids.subtracting(result.icons.keys)
            let placeholderURLs = DHRemoteNotificationPlaceholderURLs(Array(missing).sorted())
            var icons = result.icons
            for (id, url) in placeholderURLs where missing.contains(id) {
                if let image = IslandRemoteIconScanner.readRegisteredPlaceholder(url) { icons[id] = image }
            }
            let registeredIconCount = icons.count - result.icons.count
            let remaining = missing.subtracting(icons.keys)
            let systemIcons = DHReadSystemNotificationIcons(Array(remaining).sorted(), placeholderURLs)
            for (id, data) in systemIcons where remaining.contains(id) {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
                icons[id] = image
            }
            let resolvedIcons = icons
            let summary = result.summary + " · 遠端 bundle \(registeredIconCount)/\(placeholderURLs.count) · 系統圖示 \(systemIcons.count)/\(remaining.count)"
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                var updated = self.images
                for (id, image) in resolvedIcons {
                    updated[id] = NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width), height: CGFloat(image.height)))
                }
                if !resolvedIcons.isEmpty { self.images = updated }
                self.registeredRemoteIDs.formUnion(placeholderURLs.keys)
                self.status = summary
                print("[DH-REMOTE-ICON] \(summary); targets=\(ids.count)")
                self.isScanning = false
                self.beginIfNeeded()
            }
        }
    }
}
