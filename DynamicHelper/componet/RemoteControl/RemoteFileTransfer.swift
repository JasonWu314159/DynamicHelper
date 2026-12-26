// File clipboard and staged edge drag. File bytes use a separate TCP connection,
// never the input event queue. Only an actively selected peer gets a session token.
import AppKit
import SwiftUI
import Darwin

final class RemoteFileTransfer: ObservableObject {
    static let shared = RemoteFileTransfer()
    static let preferenceKey = "RemoteControl.fileTransferEnabled"
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: preferenceKey) as? Bool ?? true
    }
    static let maxCount = 64
    static let maxBytes: Int64 = 2 * 1024 * 1024 * 1024

    struct Item: Codable, Equatable {
        let name: String
        let size: Int64
    }
    struct Request: Decodable {
        let token: String
        let id: UUID
        let mode: String
        let action: String?
        let files: [Item]?
        let edge: String?
        let pos: Double?
    }
    private struct Session {
        let token: String
        let peer: SocketServer.ClientInfo
        var offer: Offer?
        var acceptedUploads: Set<UUID> = []
    }
    private struct Offer {
        let id: UUID
        let files: [Item]
        let urls: [URL]
    }
    private let lock = NSLock()
    private var session: Session?
    private var busy = false
    // UI and pasteboard are main-thread only.
    @Published private(set) var status = "尚未傳輸檔案"
    @Published private(set) var received: [URL] = []
    private var dropPanel: NSPanel?

    static var dragDestination: URL { FileStorage.storageFolder }
    static var clipboardDestination: URL { ClipboardManager.receivedFilesDirectory }

    // Returns whether the clipboard held files (so text fallback does not
    // accidentally transmit a local path string). Runs on the main queue.
    @discardableResult
    func begin(peer: SocketServer.ClientInfo, socket: SocketServer) -> Bool {
        end(peer: nil)
        guard Self.isEnabled, peer.supportsFileTransfer else { return false }
        let token = UUID().uuidString
        lock.lock()
        session = Session(token: token, peer: peer)
        lock.unlock()
        guard sendControl("fileSession:", ["version": 1, "token": token], peer: peer, socket: socket) else {
            end(peer: peer)
            return false
        }
        let urls = (NSPasteboard.general.readObjects(forClasses: [NSURL.self],
                        options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { return false }
        DispatchQueue.global(qos: .utility).async { [weak self, weak socket] in
            guard let self, let socket else { return }
            do {
                let items = try urls.map { url -> Item in
                    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                    guard url.isFileURL, values.isRegularFile == true, values.isSymbolicLink != true,
                          let size = values.fileSize else { throw TransferError.invalid }
                    return Item(name: url.lastPathComponent, size: Int64(size))
                }
                guard Self.valid(items) else { throw TransferError.invalid }
                let offer = Offer(id: UUID(), files: items, urls: urls)
                self.lock.lock()
                let current = self.session?.token == token
                if current { self.session?.offer = offer }
                self.lock.unlock()
                guard current else { return }
                let files = items.map { ["name": $0.name, "size": $0.size] as [String: Any] }
                if !self.sendControl("fileOffer:", ["id": offer.id.uuidString, "files": files],
                                     peer: peer, socket: socket) {
                    self.report("無法送出檔案清單")
                }
            } catch {
                self.report("不支援此檔案（第一版僅一般檔案，單批最多 64 個／2 GB）")
            }
        }
        return true
    }

    func end(peer: SocketServer.ClientInfo?) {
        lock.lock()
        if peer == nil || session?.peer.connectionID == peer?.connectionID { session = nil }
        lock.unlock()
    }

    private func sendControl(_ prefix: String, _ body: [String: Any],
                             peer: SocketServer.ClientInfo, socket: SocketServer) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: body),
              let line = String(data: data, encoding: .utf8) else { return false }
        return socket.sendResponseAsync(prefix + line, to: peer)
    }

    static func valid(_ files: [Item]) -> Bool {
        guard !files.isEmpty, files.count <= maxCount else { return false }
        var total: Int64 = 0
        var names = Set<String>()
        for item in files {
            let name = item.name
            guard !name.isEmpty, name != ".", name != "..",
                  name.utf8.count <= 240,
                  name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:\0").union(.controlCharacters)) == nil,
                  names.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted,
                  item.size >= 0, item.size <= maxBytes - total else { return false }
            total += item.size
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
        let offer = current.offer
        busy = true
        lock.unlock()
        defer { lock.lock(); busy = false; lock.unlock() }

        do {
            switch request.mode {
            case "download":
                guard let offer, offer.id == request.id else { throw TransferError.rejected }
                // Claim the offer once. The Windows side must pull it before returning.
                lock.lock()
                let claimed = session?.token == current.token && session?.offer?.id == offer.id
                if claimed { session?.offer = nil }
                lock.unlock()
                guard claimed else { throw TransferError.rejected }
                report("正在傳送 \(offer.files.count) 個檔案至 Windows…")
                try send(offer, wire: wire)
                report("已傳送 \(offer.files.count) 個檔案至 Windows")
            case "upload":
                guard let items = request.files, Self.valid(items),
                      request.action == "clipboard" || request.action == "drag" else { throw TransferError.invalid }
                // Revalidate active control on main; drag returns the cursor before
                // bulk data is copied. Already accepted data can finish after exit.
                let clipboardVersion: Int? = DispatchQueue.main.sync {
                    self.lock.lock()
                    let fresh = self.session?.token == current.token &&
                        self.session?.acceptedUploads.contains(request.id) == false &&
                        (self.session?.acceptedUploads.count ?? 0) < 128
                    if fresh { self.session?.acceptedUploads.insert(request.id) }
                    self.lock.unlock()
                    guard fresh else { return nil }
                    let interceptor = RemoteInputInterceptor.shared
                    guard interceptor.isControling, interceptor.clientInfo.connectionID == current.peer.connectionID else { return nil }
                    if request.action == "drag" {
                        guard let edge = request.edge, let pos = request.pos,
                              RemoteBoundaryController.shared.handleRemoteEdgeReturn(edge: edge, pos: pos) else { return nil }
                        self.received = []
                        self.status = "正在接收 \(items.count) 個檔案…"
                        self.showDropPanel()
                    }
                    return NSPasteboard.general.changeCount
                }
                guard let clipboardVersion else { throw TransferError.rejected }
                report("正在接收 \(items.count) 個檔案…")
                let isDrag = request.action == "drag"
                let root = isDrag ? Self.dragDestination : Self.clipboardDestination
                let urls = try receive(items, wire: wire, root: root)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if isDrag { fileStorage.appendReceivedFiles(urls) }
                    self.received = urls
                    // Never overwrite a newer clipboard if user copied something
                    // during a long download. Completed files remain in the app's
                    // own storage; CopyBook records clipboard batches directly.
                    let board = NSPasteboard.general
                    var updated = false
                    if board.changeCount == clipboardVersion {
                        board.clearContents()
                        updated = board.writeObjects(urls.map { $0 as NSURL })
                    }
                    if !isDrag {
                        ClipboardManager.shared.recordReceivedFiles(urls,
                            sourceName: current.peer.name + " (Windows)", pasteboardUpdated: updated)
                    }
                    self.status = isDrag ? "已加入檔案拖曳區（\(urls.count) 個）" :
                        "已接收 \(urls.count) 個剪貼簿檔案"
                }
            default: throw TransferError.invalid
            }
        } catch {
            // On a partially written binary stream, EOF indicates failure;
            // fileError is only meaningful before fileReady.
            if !wire.ready { try? wire.line("fileError:", ["message": "transfer rejected"]) }
            report("檔案傳輸失敗：\(error.localizedDescription)")
        }
    }

    private func send(_ offer: Offer, wire: FileWire) throws {
        // Validate all paths again before acknowledging the download.
        var handles: [FileHandle] = []
        defer { for handle in handles { try? handle.close() } }
        for (url, item) in zip(offer.urls, offer.files) {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  values.fileSize.map(Int64.init) == item.size else { throw TransferError.invalid }
            // Do not follow a symlink substituted between metadata check and open.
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
        for item in items {
            let url = partial.appendingPathComponent(item.name, isDirectory: false)
            guard manager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw TransferError.io }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            var left = item.size
            while left > 0 {
                let bytes = try wire.read(Int(min(left, 64 * 1024)))
                try handle.write(contentsOf: bytes)
                left -= Int64(bytes.count)
            }
            try handle.synchronize()
        }
        try manager.moveItem(at: partial, to: final)
        completed = true
        try? wire.line("fileDone:", [:])
        return items.map { final.appendingPathComponent($0.name) }
    }

    private func showDropPanel() {
        let panel = dropPanel ?? NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 240),
            styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Windows 傳來的檔案"
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: RemoteFileDropView(transfer: self))
        let mouse = NSEvent.mouseLocation
        let frame = NSScreen.screens.first(where: { $0.frame.contains(mouse) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame ?? .zero
        let size = panel.frame.size
        panel.setFrameOrigin(CGPoint(x: max(frame.minX, min(frame.maxX - size.width, mouse.x + 12)),
                                    y: max(frame.minY, min(frame.maxY - size.height, mouse.y - size.height - 12))))
        dropPanel = panel
        panel.orderFrontRegardless()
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

private struct RemoteFileDropView: View {
    @ObservedObject var transfer: RemoteFileTransfer
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(transfer.status).font(.subheadline.weight(.medium))
            if transfer.received.isEmpty {
                if transfer.status.hasPrefix("正在") { ProgressView().controlSize(.small) }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(transfer.received, id: \.self) { url in
                            Label(url.lastPathComponent, systemImage: "doc")
                                .onDrag { NSItemProvider(object: url as NSURL) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button("全部複製") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects(transfer.received.map { $0 as NSURL })
                    }
                    Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting(transfer.received) }
                }
            }
            Spacer(minLength: 0)
        }.padding(14).frame(width: 300, height: 200, alignment: .topLeading)
    }
}

struct RemoteFileTransferView: View {
    @ObservedObject private var transfer = RemoteFileTransfer.shared
    @AppStorage(RemoteFileTransfer.preferenceKey) private var enabled = true
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Toggle("啟用遠端檔案傳輸", isOn: $enabled)
            Text(transfer.status).foregroundStyle(.secondary)
            if !transfer.received.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(transfer.received, id: \.self) { url in
                            Label(url.lastPathComponent, systemImage: "doc")
                                .onDrag { NSItemProvider(object: url as NSURL) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 150)
                Button("複製收到的檔案") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects(transfer.received.map { $0 as NSURL })
                }
            }
            HStack {
                Button("開啟拖曳區") {
                    let folder = RemoteFileTransfer.dragDestination
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(folder)
                }
                Button("開啟剪貼簿檔案") {
                    let folder = RemoteFileTransfer.clipboardDestination
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(folder)
                }
            }
            Text("拖曳檔案加入動態瀏海的檔案區；複製檔案存入 CopyBook 的接收資料夾。需要支援 File Transfer V1 的 Windows 用戶端。")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(20).frame(width: 400)
    }
}
