// Synced Dynamic Island File Shelf (files & folders) + CopyBook + File Clipboard over a separate TCP 59620 channel.
// File bytes never share the input event queue; only connected LAN peers receive a session token.
import AppKit
import SwiftUI
import Darwin
import CryptoKit

final class RemoteFileTransfer: ObservableObject {
    static let shared = RemoteFileTransfer()
    static let preferenceKey = "RemoteControl.fileTransferEnabled"
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: preferenceKey) as? Bool ?? true
    }
    static let maxCount = 1024
    static let maxDepth = 32
    static let maxBytes: Int64 = 2 * 1024 * 1024 * 1024

    struct Item: Codable, Equatable {
        let name: String
        let size: Int64
        let isDir: Bool?

        init(name: String, size: Int64, isDir: Bool = false) {
            self.name = name
            self.size = size
            self.isDir = isDir ? true : nil
        }

        var isDirectory: Bool { isDir == true }
    }
    struct Request: Decodable {
        let token: String
        let id: UUID
        let mode: String
        let action: String?
        let files: [Item]?
    }
    private struct Offer {
        let id: UUID
        let target: String // "shelf" or "clipboard"
        let files: [Item]
        let urls: [URL]
        let rootCount: Int
    }
    private struct Session {
        let token: String
        let version: Int
        let peer: SocketServer.ClientInfo
        weak var socket: SocketServer?
        var pendingOffers: [UUID: Offer] = [:]
        var acceptedUploads: Set<UUID> = []
        var clipboardEcho = RemoteClipboardEchoPolicy()
    }

    private let lock = NSLock()
    private var session: Session?
    private var busy = false
    // Read-only status for local shelf retention; no protocol changes.
    var isTransferInProgress: Bool {
        lock.lock()
        defer { lock.unlock() }
        return busy
    }
    // UI and pasteboard are main-thread only.
    @Published private(set) var status = "尚未傳輸檔案"
    @Published private(set) var received: [URL] = []

    static var shelfDestination: URL { FileStorage.storageFolder }
    static var clipboardDestination: URL { ClipboardManager.receivedFilesDirectory }

    /// Called on main queue right after a Windows client completes its handshake.
    /// For V2 (`supportsShelfSync`), issues a connection-scoped token and pushes the current
    /// Dynamic Island File Shelf + CopyBook text history immediately.
    func attachPeer(_ peer: SocketServer.ClientInfo, socket: SocketServer) {
        guard Self.isEnabled, peer.supportsShelfSync else { return }
        let token = UUID().uuidString
        lock.lock()
        session = Session(token: token, version: 2, peer: peer, socket: socket)
        lock.unlock()

        guard sendControl("fileSession:", ["version": 2, "token": token], peer: peer, socket: socket) else {
            detachPeer(peer)
            return
        }

        // 1. Push existing Dynamic Island shelf files/folders to Windows
        let existingShelfURLs = fileStorage.Files.map { $0.storageURL }
        if !existingShelfURLs.isEmpty {
            offerShelfFiles(existingShelfURLs)
        }

        // 2. Push recent CopyBook text entries to Windows Clipboard Shelf
        let recentTexts = ClipboardManager.shared.recentSyncableTexts(limit: 20)
        if !recentTexts.isEmpty {
            _ = sendControl("clipboardHistory:", ["items": recentTexts], peer: peer, socket: socket)
        }
    }

    func detachPeer(_ peer: SocketServer.ClientInfo) {
        lock.lock()
        if session?.peer.connectionID == peer.connectionID {
            session = nil
        }
        lock.unlock()
    }

    /// Called when starting an active remote control session.
    /// Reuses an existing V2 connection-scoped session if present, and offers Finder clipboard files/folders.
    @discardableResult
    func begin(peer: SocketServer.ClientInfo, socket: SocketServer) -> Bool {
        guard Self.isEnabled, peer.supportsFileTransfer else { return false }

        let token: String
        lock.lock()
        if let existing = session, existing.peer.connectionID == peer.connectionID, existing.version >= 2 {
            token = existing.token
            session?.socket = socket
            lock.unlock()
        } else {
            let version = peer.supportsShelfSync ? 2 : 1
            let newToken = UUID().uuidString
            session = Session(token: newToken, version: version, peer: peer, socket: socket)
            token = newToken
            lock.unlock()
            guard sendControl("fileSession:", ["version": version, "token": newToken], peer: peer, socket: socket) else {
                end(peer: peer)
                return false
            }
        }

        let urls = (NSPasteboard.general.readObjects(forClasses: [NSURL.self],
                        options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { return false }
        noteNonTextClipboard()
        enqueueOffer(urls: urls, target: "clipboard", expectedToken: token, peer: peer, socket: socket)
        return true
    }

    /// Called on stopControl(). V1 sessions expire on release; V2 shelf-sync sessions persist until disconnect.
    func end(peer: SocketServer.ClientInfo?) {
        lock.lock()
        if let current = session {
            if peer == nil || (current.peer.connectionID == peer?.connectionID && current.version < 2) {
                session = nil
            }
        }
        lock.unlock()
    }

    /// Pushes newly added Mac Dynamic Island shelf files/folders to the connected Windows client.
    func offerShelfFiles(_ urls: [URL]) {
        guard Self.isEnabled, !urls.isEmpty else { return }
        lock.lock()
        guard let current = session, current.version >= 2, let socket = current.socket else {
            lock.unlock()
            return
        }
        let token = current.token
        let peer = current.peer
        lock.unlock()
        enqueueOffer(urls: urls, target: "shelf", expectedToken: token, peer: peer, socket: socket)
    }

    func notifyShelfRemove(fileName: String) {
        guard !fileName.isEmpty else { return }
        lock.lock()
        guard let current = session, current.version >= 2, let socket = current.socket else {
            lock.unlock()
            return
        }
        let peer = current.peer
        lock.unlock()
        _ = sendControl("shelfRemove:", ["name": fileName], peer: peer, socket: socket)
    }

    func notifyShelfClear() {
        lock.lock()
        guard let current = session, current.version >= 2, let socket = current.socket else {
            lock.unlock()
            return
        }
        let peer = current.peer
        lock.unlock()
        _ = sendControl("shelfClear:", [:], peer: peer, socket: socket)
    }

    // All clipboard callers are on main. Synchronization metadata is scoped
    // to the existing connection; no new wire fields or content logs.
    func noteSynchronizedClipboardText(_ text: String, from peer: SocketServer.ClientInfo) {
        let fingerprint = RemoteClipboardEchoPolicy.fingerprint(text)
        lock.lock()
        if session?.peer.connectionID == peer.connectionID {
            session?.clipboardEcho.noteSynchronized(fingerprint)
        }
        lock.unlock()
    }

    func isSynchronizedClipboardText(_ fingerprint: SHA256.Digest) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return session?.clipboardEcho.synchronizedFingerprint == fingerprint
    }

    func noteNonTextClipboard() {
        lock.lock()
        session?.clipboardEcho.reset()
        lock.unlock()
    }

    func notifyClipboardText(_ text: String) {
        guard !text.isEmpty else { return }
        let fingerprint = RemoteClipboardEchoPolicy.fingerprint(text)
        lock.lock()
        guard let current = session, current.version >= 2, let socket = current.socket,
              session?.clipboardEcho.shouldSend(fingerprint) == true else {
            lock.unlock()
            return
        }
        let peer = current.peer
        lock.unlock()
        if !sendControl("clipboardSync:", ["text": text], peer: peer, socket: socket) {
            lock.lock()
            if session?.token == current.token && session?.clipboardEcho.synchronizedFingerprint == fingerprint {
                session?.clipboardEcho.reset()
            }
            lock.unlock()
        }
    }

    private static func collectEntries(from rootURLs: [URL]) throws -> (items: [Item], urls: [URL], rootCount: Int) {
        var items: [Item] = []
        var cleanURLs: [URL] = []
        var seenRoots = Set<String>()
        var totalBytes: Int64 = 0
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]

        func walkDirectory(_ dirURL: URL, relPrefix: String, depth: Int) throws {
            guard depth <= maxDepth else { throw TransferError.invalid }
            let children = try fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: keys, options: [])
            var hadValidChild = false
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let vals = try child.resourceValues(forKeys: Set(keys))
                if vals.isSymbolicLink == true { throw TransferError.invalid }
                let seg = child.lastPathComponent
                let childRel = relPrefix + "/" + seg
                guard validRelativePath(childRel) else { throw TransferError.invalid }

                if vals.isDirectory == true {
                    hadValidChild = true
                    try walkDirectory(child, relPrefix: childRel, depth: depth + 1)
                } else if vals.isRegularFile == true, let sz = vals.fileSize {
                    let size64 = Int64(sz)
                    guard items.count < maxCount, size64 >= 0, size64 <= maxBytes - totalBytes else {
                        throw TransferError.invalid
                    }
                    hadValidChild = true
                    totalBytes += size64
                    items.append(Item(name: childRel, size: size64, isDir: false))
                    cleanURLs.append(child)
                } else {
                    throw TransferError.invalid
                }
            }
            if !hadValidChild {
                // Preserve empty directory explicitly
                guard items.count < maxCount else { throw TransferError.invalid }
                items.append(Item(name: relPrefix, size: 0, isDir: true))
                cleanURLs.append(dirURL)
            }
        }

        var rootCount = 0
        for url in rootURLs {
            guard url.isFileURL else { continue }
            let vals = try url.resourceValues(forKeys: Set(keys))
            guard vals.isSymbolicLink != true else { throw TransferError.invalid }
            let rootName = url.lastPathComponent
            guard validSegment(rootName) else { throw TransferError.invalid }
            let key = rootName.precomposedStringWithCanonicalMapping.lowercased()
            guard seenRoots.insert(key).inserted else { continue }

            if vals.isDirectory == true {
                try walkDirectory(url, relPrefix: rootName, depth: 1)
                rootCount += 1
            } else if vals.isRegularFile == true, let sz = vals.fileSize {
                let size64 = Int64(sz)
                guard items.count < maxCount, size64 >= 0, size64 <= maxBytes - totalBytes else {
                    throw TransferError.invalid
                }
                totalBytes += size64
                items.append(Item(name: rootName, size: size64, isDir: false))
                cleanURLs.append(url)
                rootCount += 1
            } else {
                throw TransferError.invalid
            }
        }
        return (items, cleanURLs, rootCount)
    }

    private func enqueueOffer(urls: [URL], target: String, expectedToken: String,
                              peer: SocketServer.ClientInfo, socket: SocketServer) {
        DispatchQueue.global(qos: .utility).async { [weak self, weak socket] in
            guard let self, let socket else { return }
            do {
                let collected = try Self.collectEntries(from: urls)
                guard !collected.items.isEmpty, Self.valid(collected.items) else {
                    if target == "shelf" { return }
                    throw TransferError.invalid
                }

                let offer = Offer(id: UUID(), target: target, files: collected.items,
                                  urls: collected.urls, rootCount: collected.rootCount)
                self.lock.lock()
                let stillCurrent = (self.session?.token == expectedToken)
                if stillCurrent {
                    if (self.session?.pendingOffers.count ?? 0) > 64 {
                        self.session?.pendingOffers.removeAll()
                    }
                    self.session?.pendingOffers[offer.id] = offer
                }
                self.lock.unlock()
                guard stillCurrent else { return }

                let files: [[String: Any]] = collected.items.map { item in
                    var obj: [String: Any] = ["name": item.name, "size": item.size]
                    if item.isDirectory { obj["isDir"] = true }
                    return obj
                }
                if !self.sendControl("fileOffer:", ["id": offer.id.uuidString, "target": target, "files": files],
                                     peer: peer, socket: socket) {
                    self.report("無法送出檔案清單")
                }
            } catch {
                self.report("不支援此項目（支援檔案與資料夾，單批最多 1024 檔／2 GB，不含符號連結）")
            }
        }
    }

    private func sendControl(_ prefix: String, _ body: [String: Any],
                             peer: SocketServer.ClientInfo, socket: SocketServer) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: body),
              let line = String(data: data, encoding: .utf8) else { return false }
        return socket.sendResponseAsync(prefix + line, to: peer)
    }

    static func validSegment(_ seg: String) -> Bool {
        guard !seg.isEmpty, seg != ".", seg != "..",
              seg.utf8.count <= 240,
              seg.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:\0").union(.controlCharacters)) == nil else {
            return false
        }
        return true
    }

    static func validRelativePath(_ relPath: String) -> Bool {
        guard !relPath.isEmpty, relPath.utf8.count <= 512,
              !relPath.hasPrefix("/"), !relPath.hasSuffix("/") else { return false }
        let segments = relPath.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.isEmpty, segments.count <= maxDepth else { return false }
        return segments.allSatisfy { validSegment(String($0)) }
    }

    static func valid(_ files: [Item]) -> Bool {
        guard !files.isEmpty, files.count <= maxCount else { return false }
        var total: Int64 = 0
        var seenPaths = Set<String>()
        var filePaths = Set<String>()
        for item in files {
            guard validRelativePath(item.name) else { return false }
            if item.isDirectory && item.size != 0 { return false }
            guard item.size >= 0, item.size <= maxBytes - total else { return false }
            let key = item.name.precomposedStringWithCanonicalMapping.lowercased()
            guard seenPaths.insert(key).inserted else { return false }
            if !item.isDirectory { filePaths.insert(key) }
            total += item.size
        }
        // Reject ancestor collisions where a file path is also used as a directory prefix
        for path in seenPaths {
            var idx = path.firstIndex(of: "/")
            while let slash = idx {
                let parent = String(path[..<slash])
                if filePaths.contains(parent) { return false }
                idx = path[path.index(after: slash)...].firstIndex(of: "/")
            }
        }
        return true
    }

    enum TransferError: Error { case invalid, unavailable, io, rejected }

    // Called on the separate accepted socket's worker. One batch at a time.
    func handle(fd: Int32, ip: String, request: Request, buffered: Data) {
        let wire = FileWire(fd: fd, pending: buffered)
        var timeout = timeval(tv_sec: 20, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        lock.lock()
        guard let current = session, current.token == request.token,
              current.peer.ip == ip, !busy, Self.isEnabled else {
            lock.unlock()
            try? wire.line("fileError:", ["message": "session unavailable"])
            return
        }
        busy = true
        lock.unlock()
        defer { lock.lock(); busy = false; lock.unlock() }

        do {
            switch request.mode {
            case "download":
                var claimedOffer: Offer?
                lock.lock()
                if session?.token == current.token {
                    claimedOffer = session?.pendingOffers.removeValue(forKey: request.id)
                }
                lock.unlock()
                guard let offer = claimedOffer else { throw TransferError.rejected }
                report("正在同步 \(offer.rootCount) 個項目至 Windows…")
                try send(offer, wire: wire)
                report(offer.target == "shelf"
                       ? "已同步 \(offer.rootCount) 個動態島項目至 Windows"
                       : "已傳送 \(offer.rootCount) 個項目至 Windows")

            case "upload":
                guard let items = request.files, Self.valid(items),
                      request.action == "clipboard" || request.action == "shelf" else {
                    throw TransferError.invalid
                }
                let isShelf = (request.action == "shelf")
                let clipboardVersion: Int? = DispatchQueue.main.sync {
                    self.lock.lock()
                    let fresh = self.session?.token == current.token &&
                        self.session?.acceptedUploads.contains(request.id) == false
                    if fresh {
                        if (self.session?.acceptedUploads.count ?? 0) >= 256 {
                            self.session?.acceptedUploads.removeAll()
                        }
                        self.session?.acceptedUploads.insert(request.id)
                    }
                    self.lock.unlock()
                    guard fresh else { return nil }
                    if !isShelf && current.version < 2 {
                        let interceptor = RemoteInputInterceptor.shared
                        guard interceptor.isControling,
                              interceptor.clientInfo.connectionID == current.peer.connectionID else { return nil }
                    }
                    return NSPasteboard.general.changeCount
                }
                guard let clipboardVersion else { throw TransferError.rejected }

                report("正在從 Windows 接收檔案／資料夾…")
                let root = isShelf ? Self.shelfDestination : Self.clipboardDestination
                let urls = try receive(items, wire: wire, root: root)
                let clipboardFiles = isShelf ? nil : ClipboardFilePasteboard(urls)

                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.received = urls
                    if isShelf {
                        fileStorage.appendReceivedFiles(urls)
                        self.status = "已同步 \(urls.count) 個項目至 Mac 動態島檔案區"
                    } else {
                        let board = NSPasteboard.general
                        var updated = false
                        if board.changeCount == clipboardVersion, let clipboardFiles {
                            board.clearContents()
                            updated = clipboardFiles.write(to: board)
                        }
                        ClipboardManager.shared.recordReceivedFiles(
                            urls,
                            sourceName: current.peer.name + " (Windows)",
                            pasteboardUpdated: updated)
                        self.status = "已接收 \(urls.count) 個剪貼簿項目"
                    }
                }

            default:
                throw TransferError.invalid
            }
        } catch {
            if !wire.ready { try? wire.line("fileError:", ["message": "transfer rejected"]) }
            report("檔案傳輸失敗：\(error.localizedDescription)")
        }
    }

    private func send(_ offer: Offer, wire: FileWire) throws {
        var handles: [FileHandle?] = []
        handles.reserveCapacity(offer.files.count)
        defer { for handle in handles { try? handle?.close() } }
        for (url, item) in zip(offer.urls, offer.files) {
            if item.isDirectory {
                handles.append(nil)
                continue
            }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  values.fileSize.map(Int64.init) == item.size else { throw TransferError.invalid }
            let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
            guard descriptor >= 0 else { throw TransferError.io }
            var statInfo = stat()
            guard fstat(descriptor, &statInfo) == 0,
                  statInfo.st_mode & S_IFMT == S_IFREG,
                  statInfo.st_size == item.size else {
                Darwin.close(descriptor)
                throw TransferError.invalid
            }
            handles.append(FileHandle(fileDescriptor: descriptor, closeOnDealloc: true))
        }
        try wire.line("fileReady:", ["id": offer.id.uuidString])
        for (handle, item) in zip(handles, offer.files) {
            if item.isDirectory || item.size == 0 { continue }
            guard let handle else { throw TransferError.io }
            var left = item.size
            while left > 0 {
                let size = Int(min(left, 64 * 1024))
                guard let bytes = try handle.read(upToCount: size), !bytes.isEmpty else { throw TransferError.io }
                try wire.write(bytes)
                left -= Int64(bytes.count)
            }
        }
        try wire.line("fileDone:", ["id": offer.id.uuidString])
    }

    private func receive(_ items: [Item], wire: FileWire, root: URL) throws -> [URL] {
        let manager = FileManager.default
        let id = UUID().uuidString
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let partial = root.appendingPathComponent(".partial-" + id, isDirectory: true)
        let final = root.appendingPathComponent(id, isDirectory: true)
        try manager.createDirectory(at: partial, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var completed = false
        defer { if !completed { try? manager.removeItem(at: partial) } }
        try wire.line("fileReady:", [:])

        var topLevelNames: [String] = []
        var seenRoots = Set<String>()

        for item in items {
            let segments = item.name.split(separator: "/").map(String.init)
            guard let first = segments.first else { throw TransferError.invalid }
            var targetURL = partial
            for (idx, seg) in segments.enumerated() {
                let isLast = (idx == segments.count - 1)
                targetURL = targetURL.appendingPathComponent(seg, isDirectory: !isLast || item.isDirectory)
            }

            if item.isDirectory {
                try manager.createDirectory(at: targetURL, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
            } else {
                try manager.createDirectory(at: targetURL.deletingLastPathComponent(),
                                            withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
                guard manager.createFile(atPath: targetURL.path, contents: nil,
                                         attributes: [.posixPermissions: 0o600]) else { throw TransferError.io }
                let handle = try FileHandle(forWritingTo: targetURL)
                defer { try? handle.close() }
                var left = item.size
                while left > 0 {
                    let bytes = try wire.read(Int(min(left, 64 * 1024)))
                    try handle.write(contentsOf: bytes)
                    left -= Int64(bytes.count)
                }
                try handle.synchronize()
            }

            let rootKey = first.precomposedStringWithCanonicalMapping.lowercased()
            if seenRoots.insert(rootKey).inserted {
                topLevelNames.append(first)
            }
        }
        try manager.moveItem(at: partial, to: final)
        completed = true
        try? wire.line("fileDone:", [:])
        return topLevelNames.map { final.appendingPathComponent($0) }
    }

    private func report(_ text: String) {
        DispatchQueue.main.async { [weak self] in self?.status = text }
    }
}

private final class FileWire {
    let fd: Int32
    var pending: Data
    private(set) var ready = false
    init(fd: Int32, pending: Data) { self.fd = fd; self.pending = pending }
    func read(_ length: Int) throws -> Data {
        var result = Data()
        let buffered = min(length, pending.count)
        if buffered > 0 { result.append(pending.prefix(buffered)); pending.removeFirst(buffered) }
        var bytes = [UInt8](repeating: 0, count: min(length, 64 * 1024))
        while result.count < length {
            let expected = min(bytes.count, length - result.count)
            let n = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, expected) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw RemoteFileTransfer.TransferError.io }
            result.append(contentsOf: bytes.prefix(n))
        }
        return result
    }
    func write(_ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.send(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset, 0)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw RemoteFileTransfer.TransferError.io }
                offset += n
            }
        }
    }
    func line(_ prefix: String, _ body: [String: Any]) throws {
        let json = try JSONSerialization.data(withJSONObject: body)
        var data = Data(prefix.utf8)
        data.append(json)
        data.append(10)
        try write(data)
        if prefix == "fileReady:" { ready = true }
    }
}

struct RemoteFileTransferView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var transfer = RemoteFileTransfer.shared
    @AppStorage(RemoteFileTransfer.preferenceKey) private var enabled = true
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Toggle("啟用動態島檔案區與剪貼簿同步", isOn: $enabled)
            Text(transfer.status).foregroundStyle(.secondary)
            if !transfer.received.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(transfer.received, id: \.self) { url in
                            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                            Label(url.lastPathComponent, systemImage: isDir ? "folder" : "doc")
                                .onDrag { NSItemProvider(object: url as NSURL) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 150)
                Button("複製最近收到的項目") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects(transfer.received.map { $0 as NSURL })
                }
            }
            HStack {
                Button("開啟動態島檔案區") {
                    let folder = RemoteFileTransfer.shelfDestination
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(folder)
                }
                Button("開啟剪貼簿檔案") {
                    let folder = RemoteFileTransfer.clipboardDestination
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(folder)
                }
            }
            Text("拖入動態島的檔案／資料夾與 CopyBook 剪貼簿會自動雙向同步至 Windows 畫面中上的膠囊檔案區，可直接從 Windows 拖曳出來（單批 ≤ 1024 檔／2 GB）。")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            HStack {
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 410)
        .onExitCommand { dismiss() }
    }
}
