//
//  UDPBroadcaster.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/8/4.
//

import Foundation
import Darwin

/// Best effort: a driver/AP may ignore or remap these markings. Failure must
/// not prevent a valid LAN connection or fall back to another interface.
enum RemoteInputQoS {
    static func configure(_ fd: Int32, interactive: Bool = true) {
        var service = Int32(interactive ? NET_SERVICE_TYPE_VO : NET_SERVICE_TYPE_BE)
        var tos: Int32 = interactive ? 0xB8 : 0
        let length = socklen_t(MemoryLayout<Int32>.size)
        let serviceResult = setsockopt(fd, SOL_SOCKET, SO_NET_SERVICE_TYPE, &service, length)
        let serviceError = serviceResult < 0 ? errno : 0
        let tosResult = setsockopt(fd, IPPROTO_IP, IP_TOS, &tos, length)
        let tosError = tosResult < 0 ? errno : 0
        #if DEBUG
        if serviceError != 0 || tosError != 0 {
            print("遠端控制：socket QoS 設定未完全成功（service errno=\(serviceError), TOS errno=\(tosError)）")
        }
        #endif
    }
}

/// A usable IPv4 endpoint on a physical LAN interface. Keep the address in
/// network byte order so bind(), getsockname(), and broadcast arithmetic agree.
struct RemoteLANInterface: Hashable {
    let name: String
    let index: UInt32
    let address: UInt32
    let netmask: UInt32

    var ip: String { Self.string(for: address) }
    var directedBroadcast: UInt32 { (address & netmask) | ~netmask }

    static func string(for address: UInt32) -> String {
        var value = in_addr(s_addr: address)
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &value, &buffer, socklen_t(buffer.count)) != nil else { return "" }
        return String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func active() -> [Self] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(first) }
        var results = Set<Self>()
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            let value = entry.pointee
            cursor = value.ifa_next
            guard let addr = value.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  let mask = value.ifa_netmask, mask.pointee.sa_family == UInt8(AF_INET),
                  let ifName = value.ifa_name else { continue }
            let flags = value.ifa_flags
            let required = UInt32(IFF_UP | IFF_RUNNING | IFF_BROADCAST)
            guard flags & required == required,
                  flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0 else { continue }
            let name = String(cString: ifName)
            // Mac Wi-Fi/Ethernet and LAN bridges/bonds/VLANs. Exclude
            // utun, awdl, llw, ipsec, ppp, tap/tun and other virtual transports.
            guard ["en", "bridge", "bond", "vlan"].contains(where: {
                name.hasPrefix($0)
            }) else { continue }
            let index = if_nametoindex(ifName)
            guard index > 0 else { continue }
            let address = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                $0.pointee.sin_addr.s_addr
            }
            let netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                $0.pointee.sin_addr.s_addr
            }
            let host = UInt32(bigEndian: address)
            guard host != 0, host >> 24 != 127, host >> 16 != 0xA9FE, host >> 28 < 14,
                  netmask != 0 else { continue }
            results.insert(Self(name: name, index: index, address: address, netmask: netmask))
        }
        // Prefer en0/en1 for display, without omitting additional valid IPs.
        return results.sorted {
            let left = $0.name.hasPrefix("en") ? 0 : 1
            let right = $1.name.hasPrefix("en") ? 0 : 1
            if left != right { return left < right }
            if $0.name != $1.name { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return UInt32(bigEndian: $0.address) < UInt32(bigEndian: $1.address)
        }
    }

    static func endpoint(of fd: Int32) -> Self? {
        var addr = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard result == 0, addr.sin_family == UInt8(AF_INET) else { return nil }
        return active().first { $0.address == addr.sin_addr.s_addr }
    }

    /// Bind BOTH interface and exact source IPv4 (an interface may own several
    /// addresses). Windows accepts UDP only from the address used by its TCP peer.
    func makeUDPSocket(broadcast: Bool = false) -> Int32 {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return -1 }
        var keep = false
        defer { if !keep { close(fd) } }
        var interfaceIndex = index
        guard setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &interfaceIndex,
                         socklen_t(MemoryLayout<UInt32>.size)) == 0 else { return -1 }
        var source = sockaddr_in()
        source.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        source.sin_family = UInt8(AF_INET)
        source.sin_addr.s_addr = address
        let result = withUnsafePointer(to: &source) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else { return -1 }
        if broadcast {
            var one: Int32 = 1
            guard setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one,
                             socklen_t(MemoryLayout<Int32>.size)) == 0 else { return -1 }
        }
        if !broadcast { RemoteInputQoS.configure(fd) }
        let flags = fcntl(fd, F_GETFL, 0)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return -1 }
        keep = true
        return fd
    }
}

class UDPBroadcaster: NSObject {
    private var timer: Timer?
    private let port: UInt16 = 53863
    private var message: String = ""
    private let sendQueue = DispatchQueue(label: "com.jason.DynamicHelper.UDPBroadcaster", qos: .utility)
    
    init(message m: String){
        message = m
    }
    
    deinit {
        stopBroadcasting()
    }

    func startBroadcasting(interval: TimeInterval = RemoteInputInterceptor.DetectionInterval) {
        stopBroadcasting()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            let msg = self.message
            let port = self.port
            self.sendQueue.async {
                self.sendBroadcast(message: msg, port: port)
            }
        }
    }

    func stopBroadcasting() {
        timer?.invalidate()
        timer = nil
    }

    func sendBroadcast(message: String, port: UInt16) {
        guard let data = message.data(using: .utf8) else { return }
        for iface in RemoteLANInterface.active() {
            let sock = iface.makeUDPSocket(broadcast: true)
            guard sock >= 0 else { continue }
            defer { close(sock) }
            // /31 and /32 have no useful directed broadcast. Still send the
            // limited broadcast, bound to this interface.
            let hostMask = ~UInt32(bigEndian: iface.netmask)
            let limited = UInt32.max
            let destinations = hostMask > 1 && iface.directedBroadcast != limited
                ? [iface.directedBroadcast, limited] : [limited]
            for destination in destinations {
                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr.sin_family = UInt8(AF_INET)
                addr.sin_port = port.bigEndian
                addr.sin_addr.s_addr = destination
                data.withUnsafeBytes { raw in
                    withUnsafePointer(to: &addr) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            _ = sendto(sock, raw.baseAddress, raw.count, MSG_DONTWAIT,
                                       $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
            }
        }
    }
}


/// One pipe per listener generation. The queue retains this object until its
/// blocking poll exits; stop() never closes a descriptor being polled.
private final class ListenerWakeup {
    let readFD: Int32
    private let writeFD: Int32

    init?() {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { return nil }
        let flags = fcntl(fds[1], F_GETFL, 0)
        guard flags >= 0, fcntl(fds[1], F_SETFL, flags | O_NONBLOCK) == 0 else {
            close(fds[0])
            close(fds[1])
            return nil
        }
        readFD = fds[0]
        writeFD = fds[1]
    }

    func signal() {
        var byte: UInt8 = 1
        while write(writeFD, &byte, 1) < 0 && errno == EINTR {}
    }

    deinit {
        close(readFD)
        close(writeFD)
    }
}

/// Newline-framed control commands from Windows (edgeReturn, shelfRemove, shelfClear).
/// Drain complete commands before waiting for a legacy unframed clipboard burst.
enum RemoteEdgeStream {
    struct Return: Decodable, Equatable {
        let edge: String
        let pos: Double

        var isValid: Bool {
            ["left", "right", "top", "bottom"].contains(edge) && pos.isFinite && (0...1).contains(pos)
        }
    }

    struct ShelfRemovePayload: Decodable {
        let name: String
    }

    struct ClipboardSyncPayload: Decodable {
        let text: String
    }

    enum Command {
        case edgeReturn(Return)
        case shelfRemove(String)
        case shelfClear
        case clipboardSync(String)
    }

    private static let edgePrefix = Data("edgeReturn:".utf8)
    private static let shelfRemovePrefix = Data("shelfRemove:".utf8)
    private static let shelfClearPrefix = Data("shelfClear:".utf8)
    private static let clipboardSyncPrefix = Data("clipboardSync:".utf8)
    private static let allPrefixes = [edgePrefix, shelfRemovePrefix, shelfClearPrefix, clipboardSyncPrefix]
    private static let clipboardPrefix = Data("clipboard:".utf8)
    private static let maxLineBytes = 512 * 1024

    static func drain(_ pending: inout Data, onClipboard: (Data) -> Void,
                      onCommand: (Command) -> Void) -> Bool {
        while !pending.isEmpty {
            while pending.first == 10 || pending.first == 13 { pending.removeFirst() }
            guard !pending.isEmpty else { return false }
            if allPrefixes.contains(where: { $0.starts(with: pending) && pending.count < $0.count }) {
                return true
            }
            if allPrefixes.contains(where: { pending.starts(with: $0) }) {
                guard let newline = pending.firstIndex(of: 10) else {
                    if pending.count <= maxLineBytes { return true }
                    pending.removeAll()
                    return false
                }
                let line = pending.subdata(in: pending.startIndex..<newline)
                pending.removeSubrange(pending.startIndex...newline)
                if let cmd = parse(line) { onCommand(cmd) }
                continue
            }
            guard pending.starts(with: clipboardPrefix) else { return false }
            let search = pending.index(pending.startIndex, offsetBy: clipboardPrefix.count)
            var foundCommand = false
            for cmdPrefix in allPrefixes {
                var pos = search
                while pos < pending.endIndex,
                      let marker = pending.range(of: cmdPrefix, in: pos..<pending.endIndex) {
                    let body = marker.upperBound
                    if let newline = pending[body...].firstIndex(of: 10) {
                        let line = pending.subdata(in: marker.lowerBound..<newline)
                        if let cmd = parse(line) {
                            onClipboard(pending.subdata(in: pending.startIndex..<marker.lowerBound))
                            pending.removeSubrange(pending.startIndex...newline)
                            onCommand(cmd)
                            foundCommand = true
                            break
                        }
                    } else if pending.distance(from: marker.lowerBound, to: pending.endIndex) <= maxLineBytes {
                        return true
                    }
                    pos = body
                }
                if foundCommand { break }
            }
            if !foundCommand { return false }
        }
        return false
    }

    private static func parse(_ line: Data) -> Command? {
        guard line.count <= maxLineBytes else { return nil }
        if line.starts(with: edgePrefix),
           let value = try? JSONDecoder().decode(Return.self, from: Data(line.dropFirst(edgePrefix.count))),
           value.isValid {
            return .edgeReturn(value)
        }
        if line.starts(with: shelfRemovePrefix),
           let payload = try? JSONDecoder().decode(ShelfRemovePayload.self, from: Data(line.dropFirst(shelfRemovePrefix.count))),
           !payload.name.isEmpty {
            return .shelfRemove(payload.name)
        }
        if line.starts(with: shelfClearPrefix) {
            return .shelfClear
        }
        if line.starts(with: clipboardSyncPrefix),
           let payload = try? JSONDecoder().decode(ClipboardSyncPayload.self, from: Data(line.dropFirst(clipboardSyncPrefix.count))),
           !payload.text.isEmpty {
            return .clipboardSync(payload.text)
        }
        return nil
    }
}

class SocketServer {
    struct ClientInfo: Hashable {
        let ip: String
        let port: Int
        var name: String = ""
        var os: String = ""
        var udpPort: UInt16 = 0
        var supportsEdgeReturn = false
        var supportsFileTransfer = false
        var supportsShelfSync = false
        // The peer may advertise UDP even when no safe local source bind exists.
        var fastInputAvailable = false
        let fd: Int32
        let localInterface: RemoteLANInterface?
        var localInterfaceIndex: UInt32 { localInterface?.index ?? 0 }
        // File descriptors may be reused after disconnect. Identify the session too.
        let connectionID = UUID()

        init(ip: String, port: Int, fd: Int32, localInterface: RemoteLANInterface? = nil) {
            self.ip = ip
            self.port = port
            self.fd = fd
            self.localInterface = localInterface
        }

        var handshakeComplete: Bool { !name.isEmpty && !os.isEmpty }
    }

    private let port: UInt16
    private var generation: UUID?
    private var listenerCompletion: DispatchGroup?
    private var listenerWakeup: ListenerWakeup?
    private let listenerQueueKey = DispatchSpecificKey<UInt8>()
    private var connectedClients: [Int32: ClientInfo] = [:]
    private var closingClients: Set<UUID> = []
    private let lock = NSLock()
    private let listenerQueue = DispatchQueue(label: "com.jason.DynamicHelper.remote.listener", qos: .utility)
    private let sendQueue = DispatchQueue(label: "com.jason.DynamicHelper.remote.tcp", qos: .userInteractive)
    // Socket ownership and sequence numbers are independent of the TCP lock.
    // Lifecycle operations acquire lock -> udpLock; UDP sends never acquire lock.
    private struct UDPPeer {
        let fd: Int32
        let address: sockaddr_in
    }
    private let udpLock = NSLock()
    private var udpPeers: [UUID: UDPPeer] = [:]
    private var udpSequence: UInt32 = 0
    private var pendingWrites: [UUID: Int] = [:]
    private let maxPendingWrites = 2048

    // Installed before start(); callbacks always execute on the main queue.
    var onConnect: ((ClientInfo) -> Void)?
    var onDisconnect: ((ClientInfo) -> Void)?
    var onClipboard: ((ClientInfo, String) -> Void)?
    var onEdgeReturn: ((ClientInfo, String, Double) -> Void)?
    var onShelfRemove: ((ClientInfo, String) -> Void)?
    var onShelfClear: ((ClientInfo) -> Void)?

    init(port: UInt16 = 59620) {
        self.port = port
        listenerQueue.setSpecific(key: listenerQueueKey, value: 1)
    }

    deinit {
        stop()
    }

    func start() {
        lock.lock()
        guard generation == nil else { lock.unlock(); return }
        guard let wakeup = ListenerWakeup() else {
            lock.unlock()
            print("❌ 遠端控制：無法建立 listener wakeup pipe")
            return
        }
        let token = UUID()
        let completion = DispatchGroup()
        completion.enter()
        generation = token
        listenerCompletion = completion
        listenerWakeup = wakeup
        lock.unlock()
        listenerQueue.async { [weak self] in
            defer { completion.leave() }
            guard let self else { return }
            self.run(token: token, wakeup: wakeup)
            self.lock.lock()
            if self.generation == token {
                self.generation = nil
                self.listenerWakeup = nil
                self.listenerCompletion = nil
            }
            self.lock.unlock()
        }
    }

    func getConnectedClientsAmout() -> Int { getConnectedClients().count }

    func isAlive(info: ClientInfo) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard connectedClients[info.fd]?.connectionID == info.connectionID else { return false }
        var byte: UInt8 = 0
        let result = recv(info.fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
        if result > 0 { return true }
        if result == 0 { return false }
        return errno == EWOULDBLOCK || errno == EAGAIN || errno == EINTR
    }

    private func run(token: UUID, wakeup: ListenerWakeup) {
        lock.lock()
        guard generation == token else { lock.unlock(); return }
        let serverFD = socket(AF_INET, SOCK_STREAM, 0)
        guard serverFD >= 0 else {
            let error = errno
            lock.unlock()
            print("❌ 遠端控制：TCP socket 建立失敗 (errno \(error))")
            return
        }
        var opt: Int32 = 1
        setsockopt(serverFD, SOL_SOCKET, SO_REUSEADDR, &opt, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("0.0.0.0")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(serverFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(serverFD, 5) == 0 else {
            let error = errno
            close(serverFD)
            lock.unlock()
            print("❌ 遠端控制：TCP \(port) 監聽失敗 (errno \(error))")
            return
        }
        let listenerFlags = fcntl(serverFD, F_GETFL, 0)
        guard listenerFlags >= 0, fcntl(serverFD, F_SETFL, listenerFlags | O_NONBLOCK) == 0 else {
            close(serverFD)
            lock.unlock()
            return
        }
        lock.unlock()

        // Wait indefinitely for a connection or an explicit stop signal.
        // No periodic wakeups when the background listener is idle.
        defer { close(serverFD) }
        var descriptors = [
            pollfd(fd: serverFD, events: Int16(POLLIN), revents: 0),
            pollfd(fd: wakeup.readFD, events: Int16(POLLIN), revents: 0)
        ]
        let descriptorCount = nfds_t(descriptors.count)
        while true {
            lock.lock()
            let running = generation == token
            lock.unlock()
            guard running else { break }
            let ready = poll(&descriptors, descriptorCount, -1)
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0, descriptors[1].revents == 0,
                  (descriptors[0].revents & Int16(POLLIN)) != 0 else { break }

            var clientAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(serverFD, $0, &len) }
            }
            guard clientFD >= 0 else {
                let err = errno
                lock.lock()
                let stillRunning = generation == token
                lock.unlock()
                if !stillRunning || err == EBADF || err == EINVAL || err == ENOTSOCK { break }
                if err != EINTR && err != EAGAIN && err != EWOULDBLOCK { Thread.sleep(forTimeInterval: 0.05) }
                continue
            }

            // Keep the per-client reader blocking and writes bounded by SO_SNDTIMEO.
            let clientFlags = fcntl(clientFD, F_GETFL, 0)
            guard clientFlags >= 0, fcntl(clientFD, F_SETFL, clientFlags & ~O_NONBLOCK) == 0 else {
                close(clientFD)
                continue
            }
            var one: Int32 = 1
            let intSize = socklen_t(MemoryLayout<Int32>.size)
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &one, intSize)
            setsockopt(clientFD, IPPROTO_TCP, TCP_NODELAY, &one, intSize)
            RemoteInputQoS.configure(clientFD)
            setsockopt(clientFD, SOL_SOCKET, SO_KEEPALIVE, &one, intSize)
            var idle: Int32 = 5
            var interval: Int32 = 1
            var count: Int32 = 3
            setsockopt(clientFD, IPPROTO_TCP, TCP_KEEPALIVE, &idle, intSize)
            setsockopt(clientFD, IPPROTO_TCP, TCP_KEEPINTVL, &interval, intSize)
            setsockopt(clientFD, IPPROTO_TCP, TCP_KEEPCNT, &count, intSize)
            var timeout = timeval(tv_sec: 1, tv_usec: 0)
            setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

            var ip = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let address = withUnsafePointer(to: &clientAddr.sin_addr) { inet_ntop(AF_INET, $0, &ip, socklen_t(ip.count)) }
            guard address != nil else { close(clientFD); continue }
            let endpoint = RemoteLANInterface.endpoint(of: clientFD)
            let client = ClientInfo(ip: String(cString: ip), port: Int(UInt16(bigEndian: clientAddr.sin_port)),
                                    fd: clientFD, localInterface: endpoint)
            lock.lock()
            let stillRunning = generation == token
            if stillRunning { connectedClients[clientFD] = client }
            lock.unlock()
            if stillRunning {
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    guard let self else { close(clientFD); return }
                    self.handleClient(info: client)
                }
            } else {
                close(clientFD)
                break
            }
        }
    }

    /// A handshake is a JSON object, optionally followed by a newline (older peers
    /// omit it). Scan the actual object boundary rather than assuming one TCP read.
    static func handshakeBoundary(_ data: Data) -> Int? {
        let prefix = Array("computerInfo:".utf8)
        let bytes = Array(data)
        guard bytes.count > prefix.count, bytes.starts(with: prefix) else { return nil }
        var depth = 0
        var quoted = false
        var escaped = false
        var started = false
        for index in prefix.count..<bytes.count {
            let byte = bytes[index]
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
                continue
            }
            if byte == 34 { quoted = true }
            else if byte == 123 { depth += 1; started = true }
            else if byte == 125 {
                depth -= 1
                if started && depth == 0 { return index + 1 }
            }
        }
        return nil
    }

    private func handleClient(info: ClientInfo) {
        let fd = info.fd
        var buffer = [UInt8](repeating: 0, count: 4096)
        var pending = Data()
        var client = info
        var hasHandshake = false
        let handshakePrefix = Data("computerInfo:".utf8)
        let filePrefix = Data("fileChannel:".utf8)
        let clipboardPrefix = Data("clipboard:".utf8)

        func deliverClipboard(_ data: Data) {
            guard hasHandshake, let msg = String(data: data, encoding: .utf8),
                  msg.hasPrefix("clipboard:") else { return }
            let clipboardText = String(msg.dropFirst("clipboard:".count))
            let sender = client
            DispatchQueue.main.async { [weak self] in self?.onClipboard?(sender, clipboardText) }
        }

        defer {
            lock.lock()
            let removed = connectedClients[fd]?.connectionID == info.connectionID
                ? connectedClients.removeValue(forKey: fd) : nil
            removeUDPPeer(info.connectionID)
            closingClients.remove(info.connectionID)
            close(fd) // read loop owns this descriptor
            lock.unlock()
            if let removed {
                DispatchQueue.main.async { [weak self] in self?.onDisconnect?(removed) }
            }
        }

        while true {
            let n = read(fd, &buffer, buffer.count)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else {
                if n == 0 { deliverClipboard(pending) }
                break
            }
            pending.append(contentsOf: buffer.prefix(n))
            // Prevent a malformed or unframed peer from accumulating unlimited data.
            if pending.count > 4 * 1024 * 1024 { break }

            if !hasHandshake {
                // A file channel is a second TCP connection, not a computer.
                // The first line is bounded JSON; the rest is binary file data.
                let fileMatch = min(pending.count, filePrefix.count)
                if pending.prefix(fileMatch) == filePrefix.prefix(fileMatch) {
                    guard pending.count <= 512 * 1024 else { break }
                    guard let newline = pending.firstIndex(of: 10) else { continue }
                    guard pending.starts(with: filePrefix),
                          let request = try? JSONDecoder().decode(RemoteFileTransfer.Request.self,
                              from: Data(pending.dropFirst(filePrefix.count).prefix(newline - pending.startIndex - filePrefix.count))) else { break }
                    pending.removeSubrange(pending.startIndex...newline)
                    // Bulk transfers must not contend in the voice queue.
                    RemoteInputQoS.configure(fd, interactive: false)
                    RemoteFileTransfer.shared.handle(fd: fd, ip: info.ip, request: request, buffered: pending)
                    break
                }
                let matchCount = min(pending.count, handshakePrefix.count)
                guard pending.prefix(matchCount) == handshakePrefix.prefix(matchCount),
                      pending.count <= 65536 else { break }
                guard let end = Self.handshakeBoundary(pending) else { continue }
                let prefixCount = handshakePrefix.count
                guard let dict = (try? JSONSerialization.jsonObject(with: pending.subdata(in: prefixCount..<end))) as? [String: Any],
                      let name = dict["name"] as? String, !name.isEmpty,
                      let os = dict["os"] as? String, !os.isEmpty,
                      !RemotePairingPolicy.isBlocked(name: name, os: os) else { break }
                client.name = name
                client.os = os
                client.supportsEdgeReturn = dict["edgeReturn"] as? Bool ?? false
                let ftVer = dict["fileTransfer"] as? Int ?? 0
                client.supportsFileTransfer = ftVer >= 1
                client.supportsShelfSync = ftVer >= 2
                if let value = dict["udpPort"] as? Int, (1...65535).contains(value) {
                    client.udpPort = UInt16(value)
                }
                // Set up once, off the input callback thread. No matching physical
                // interface or failed bind means TCP fallback, not unbound UDP.
                var address = sockaddr_in()
                address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                address.sin_family = UInt8(AF_INET)
                address.sin_port = client.udpPort.bigEndian
                let hasAddress = client.udpPort > 0 && inet_pton(AF_INET, client.ip, &address.sin_addr) == 1
                let udpFD = hasAddress ? (client.localInterface?.makeUDPSocket() ?? -1) : -1
                client.fastInputAvailable = udpFD >= 0
                lock.lock()
                let current = connectedClients[fd]?.connectionID == info.connectionID &&
                    !closingClients.contains(info.connectionID) &&
                    !RemotePairingPolicy.isBlocked(name: name, os: os)
                if current {
                    connectedClients[fd] = client
                    if udpFD >= 0 {
                        udpLock.lock()
                        udpPeers[client.connectionID] = UDPPeer(fd: udpFD, address: address)
                        udpLock.unlock()
                    }
                } else if udpFD >= 0 {
                    close(udpFD)
                }
                lock.unlock()
                guard current else { break }
                pending.removeFirst(end)
                hasHandshake = true
                let connectedClient = client
                DispatchQueue.main.async { [weak self] in self?.onConnect?(connectedClient) }
            }

            if client.supportsEdgeReturn || client.supportsShelfSync {
                let sender = client
                let fragmentedControl = RemoteEdgeStream.drain(&pending, onClipboard: deliverClipboard) { cmd in
                    DispatchQueue.main.async { [weak self] in
                        switch cmd {
                        case .edgeReturn(let value):
                            self?.onEdgeReturn?(sender, value.edge, value.pos)
                        case .shelfRemove(let name):
                            self?.onShelfRemove?(sender, name)
                        case .shelfClear:
                            self?.onShelfClear?(sender)
                        case .clipboardSync(let text):
                            self?.onClipboard?(sender, text)
                        }
                    }
                }
                if fragmentedControl || pending.isEmpty { continue }
            }

            // The Windows-to-Mac clipboard protocol has no delimiter or length.
            // Collect a short receive burst so fragmented UTF-8 and multi-line
            // clipboard content retain the legacy behavior as closely as possible.
            while pending.first == 10 || pending.first == 13 { pending.removeFirst() }
            guard !pending.isEmpty else { continue }
            if pending.count < clipboardPrefix.count && clipboardPrefix.starts(with: pending) { continue }
            var pollInfo = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let available = poll(&pollInfo, 1, 20)
            if available > 0 && (pollInfo.revents & Int16(POLLIN)) != 0 { continue }
            deliverClipboard(pending)
            pending.removeAll(keepingCapacity: true)
        }
    }

    /// Enqueue complete TCP lines in order; never block the HID callback in write().
    /// A full queue or failed/partial send shuts down the connection instead of
    /// silently dropping a key-up event. The receiver releases keys on disconnect.
    @discardableResult
    func sendResponseAsync(_ message: String, to info: ClientInfo) -> Bool {
        let bytes = Data((message + "\n").utf8)
        lock.lock()
        guard connectedClients[info.fd]?.connectionID == info.connectionID,
              !closingClients.contains(info.connectionID) else {
            lock.unlock()
            return false
        }
        let pending = pendingWrites[info.connectionID, default: 0]
        guard pending < maxPendingWrites else {
            closingClients.insert(info.connectionID)
            removeUDPPeer(info.connectionID)
            shutdown(info.fd, SHUT_RDWR)
            lock.unlock()
            return false
        }
        pendingWrites[info.connectionID] = pending + 1
        sendQueue.async { [weak self] in
            guard let self else { return }
            defer { self.finishWrite(info) }
            // Duplicate only a currently-owned FD; stop/read-close can never
            // redirect a queued write to a later connection with a reused FD.
            self.lock.lock()
            let writeFD = self.connectedClients[info.fd]?.connectionID == info.connectionID ? dup(info.fd) : -1
            self.lock.unlock()
            guard writeFD >= 0 else { self.disconnect(info); return }
            defer { close(writeFD) }
            let success = bytes.withUnsafeBytes { raw -> Bool in
                guard let base = raw.baseAddress else { return true }
                var offset = 0
                while offset < raw.count {
                    let sent = write(writeFD, base.advanced(by: offset), raw.count - offset)
                    if sent < 0 && errno == EINTR { continue }
                    guard sent > 0 else { return false }
                    offset += sent
                }
                return true
            }
            if !success { self.disconnect(info) }
        }
        lock.unlock()
        return true
    }

    private func finishWrite(_ info: ClientInfo) {
        lock.lock()
        let remaining = pendingWrites[info.connectionID, default: 1] - 1
        if remaining > 0 { pendingWrites[info.connectionID] = remaining }
        else { pendingWrites.removeValue(forKey: info.connectionID) }
        lock.unlock()
    }

    func disconnect(_ info: ClientInfo) {
        lock.lock()
        if connectedClients[info.fd]?.connectionID == info.connectionID {
            closingClients.insert(info.connectionID)
            removeUDPPeer(info.connectionID)
            shutdown(info.fd, SHUT_RDWR)
        }
        lock.unlock()
    }

    // Safe to call while holding the TCP lock; never acquires it itself.
    private func removeUDPPeer(_ id: UUID) {
        udpLock.lock()
        if let peer = udpPeers.removeValue(forKey: id) { close(peer.fd) }
        udpLock.unlock()
    }

    /// Return false only when UDP is unavailable, allowing TCP fallback.
    /// Congestion may drop movement; don't enqueue stale deltas in TCP.
    @discardableResult
    func sendFastInput(_ packet: RemoteUDPInputPacket, to info: ClientInfo) -> Bool {
        udpLock.lock()
        defer { udpLock.unlock() }
        guard let peer = udpPeers[info.connectionID] else { return false }
        udpSequence &+= 1
        var address = peer.address
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: RemoteUDPInputPacket.byteCount) { bytes in
            packet.encode(sequence: udpSequence, into: bytes)
            let sent = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(peer.fd, bytes.baseAddress, bytes.count, MSG_DONTWAIT, $0,
                           socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            let error = errno
            return sent == bytes.count || (sent < 0 && (error == EWOULDBLOCK || error == EAGAIN || error == ENOBUFS))
        }
    }

    func getConnectedClients() -> [Int32: ClientInfo] {
        lock.lock()
        defer { lock.unlock() }
        return connectedClients.filter { $0.value.handshakeComplete }
    }

    func stop() {
        lock.lock()
        generation = nil
        let completion = listenerCompletion
        listenerCompletion = nil
        listenerWakeup?.signal()
        listenerWakeup = nil
        udpLock.lock()
        for peer in udpPeers.values { close(peer.fd) }
        udpPeers.removeAll()
        udpLock.unlock()
        // Each reader closes its own FD after shutdown wakes read().
        for fd in connectedClients.keys { shutdown(fd, SHUT_RDWR) }
        connectedClients.removeAll()
        closingClients.removeAll()
        lock.unlock()
        // Explicit stop/refresh must not return while the old listener is still
        // accepting connections. Avoid waiting on the listener from itself.
        if DispatchQueue.getSpecific(key: listenerQueueKey) == nil {
            _ = completion?.wait(timeout: .now() + 1)
        }
    }
}
