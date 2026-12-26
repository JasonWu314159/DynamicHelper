//
//  UDPBroadcaster.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/8/4.
//

import Foundation
import SystemConfiguration
import AppKit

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
        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else {
            return
        }
        defer { close(sock) }

        var opt: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_BROADCAST, &opt, socklen_t(MemoryLayout.size(ofValue: opt)))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("255.255.255.255")

        data.withUnsafeBytes { rawBufferPointer in
            guard let baseAddress = rawBufferPointer.baseAddress else { return }
            withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                    _ = sendto(sock, baseAddress, data.count, 0, sockaddrPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }
}


class SocketServer {
    
    struct ClientInfo: Hashable {
        let ip: String
        let port: Int
        var name: String = ""
        var os: String = ""
        let fd: Int32
        
        init(ip: String, port: Int, fd: Int32) {
            self.ip = ip
            self.port = port
            self.name = ""
            self.os = ""
            self.fd = fd
        }
        
        mutating func setName(_ name: String) {
            self.name = name
        }
        
        mutating func setOS(_ os: String) {
            self.os = os
        }
    }
    
    private let port: UInt16
    private var socketFD: Int32 = -1
    private var isRunning = false

    public private(set) var connectedClients: [Int32 : ClientInfo] = [:]
    private let lock = NSLock()

    init(port: UInt16 = 59620) {
        self.port = port
    }
    
    deinit {
        stop()
    }

    func start() {
        DispatchQueue.global(qos: .background).async {
            self.run()
        }
    }
    
    func getConnectedClientsAmout() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return connectedClients.count
    }
    
    func isAlive(info: ClientInfo) -> Bool {
        guard info.fd >= 0 else { return false }
        var buf = [UInt8](repeating: 0, count: 1)
        let result = recv(info.fd, &buf, 1, MSG_PEEK | MSG_DONTWAIT)

        if result == 0 {
            return false
        } else if result < 0 {
            return errno == EWOULDBLOCK || errno == EAGAIN
        }

        return true
    }

    private func run() {
        lock.lock()
        if isRunning {
            lock.unlock()
            return
        }
        let serverFD = socket(AF_INET, SOCK_STREAM, 0)
        guard serverFD >= 0 else {
            lock.unlock()
            perror("socket")
            return
        }

        var opt: Int32 = 1
        setsockopt(serverFD, SOL_SOCKET, SO_REUSEADDR, &opt, socklen_t(MemoryLayout.size(ofValue: opt)))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = self.port.bigEndian
        addr.sin_addr.s_addr = inet_addr("0.0.0.0")

        let bindResult: Int32 = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { ptr in
                bind(serverFD, ptr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if bindResult < 0 {
            close(serverFD)
            lock.unlock()
            perror("bind")
            return
        }

        if listen(serverFD, 5) < 0 {
            close(serverFD)
            lock.unlock()
            perror("listen")
            return
        }

        self.socketFD = serverFD
        self.isRunning = true
        lock.unlock()

        while true {
            lock.lock()
            let running = self.isRunning
            let listenFD = self.socketFD
            lock.unlock()
            guard running, listenFD >= 0 else { break }
            
            var clientAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)

            let clientFD = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    accept(listenFD, $0, &len)
                }
            }

            if clientFD >= 0 {
                var noSigPipe: Int32 = 1
                setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
                
                let ip = String(cString: inet_ntoa(clientAddr.sin_addr))
                let port = Int(UInt16(bigEndian: clientAddr.sin_port))
                let client = ClientInfo(ip: ip, port: port, fd: clientFD)

                lock.lock()
                let stillRunning = self.isRunning
                if stillRunning {
                    connectedClients[clientFD] = client
                }
                lock.unlock()

                if stillRunning {
                    DispatchQueue.global(qos: .utility).async { [weak self] in
                        self?.handleClient(fd: clientFD, info: client)
                    }
                } else {
                    shutdown(clientFD, SHUT_RDWR)
                    close(clientFD)
                    break
                }
            } else {
                let err = errno
                lock.lock()
                let stillRunning = self.isRunning
                lock.unlock()
                if !stillRunning || err == EBADF || err == EINVAL || err == ENOTSOCK {
                    break
                }
                if err == EINTR {
                    continue
                }
                // Brief backoff prevents 100% CPU spin on transient accept() errors (e.g. EMFILE/ENOBUFS)
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
    }

    private func handleClient(fd: Int32, info: ClientInfo) {
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                guard var msg = String(bytes: buffer[0..<count], encoding: .utf8) else { continue }
                if msg.starts(with: "computerInfo:") {
                    msg.replace("computerInfo:", with: "")
                    if let jsonData = msg.data(using: .utf8),
                       let dict = (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any],
                       let name = dict["name"] as? String,
                       let os = dict["os"] as? String {
                        lock.lock()
                        connectedClients[fd]?.setName(name)
                        connectedClients[fd]?.setOS(os)
                        lock.unlock()
                    }
                } else if msg.starts(with: "clipboard:") {
                    msg.replace("clipboard:", with: "")
                    let clipboardText = msg
                    DispatchQueue.main.async {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(clipboardText, forType: .string)
                    }
                }
            } else {
                break
            }
        }

        lock.lock()
        let removed = connectedClients.removeValue(forKey: fd)
        lock.unlock()

        if removed != nil {
            close(fd)
        }
    }

    @discardableResult
    func sendResponse(_ message: String, to info: ClientInfo) -> Bool {
        guard info.fd >= 0 else { return false }
        let msg = message + "\n"
        return msg.withCString { cstr in
            let len = strlen(cstr)
            return write(info.fd, cstr, len) >= 0
        }
    }
    
    func broadcast(_ message: String) {
        lock.lock()
        let fds = Array(connectedClients.keys)
        lock.unlock()
        message.withCString { cstr in
            let len = strlen(cstr)
            for fd in fds {
                _ = write(fd, cstr, len)
            }
        }
    }
    
    func getConnectedClients() -> [Int32 : ClientInfo] {
        lock.lock()
        let clients = connectedClients
        lock.unlock()
        return clients
    }

    func stop() {
        lock.lock()
        isRunning = false
        let serverFD = socketFD
        socketFD = -1
        let clients = connectedClients
        connectedClients.removeAll()
        lock.unlock()
        
        if serverFD >= 0 {
            shutdown(serverFD, SHUT_RDWR)
            close(serverFD)
        }
        for (fd, _) in clients {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
    }
}


private func getLocalIPv4Address() -> String? {
    var address: String?

    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    if getifaddrs(&ifaddr) == 0 {
        var ptr = ifaddr
        while ptr != nil {
            let interface = ptr!.pointee
            guard let ifaAddr = interface.ifa_addr else {
                ptr = interface.ifa_next
                continue
            }

            let addrFamily = ifaAddr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) { // 只找 IPv4
                let name = String(cString: interface.ifa_name)
                
                // 忽略 lo0（loopback）、awdl（AirDrop/Watch）、utun（VPN）
                if name != "lo0" && !name.hasPrefix("awdl") && !name.hasPrefix("utun") {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let result = getnameinfo(
                        ifaAddr,
                        socklen_t(ifaAddr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    if result == 0 {
                        address = String(cString: hostname)
                        break
                    }
                }
            }

            ptr = interface.ifa_next
        }
        freeifaddrs(ifaddr)
    }

    return address
}
