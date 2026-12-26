//
//  readers.swift
//  Net
//
//  Created by Serhiy Mytrovtsiy on 24/05/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import SystemConfiguration
import CoreWLAN
import WidgetKit

public enum Network_t: String, Codable {
    case wifi
    case ethernet
    case bluetooth
    case other
}

public struct Network_interface: Codable {
    var displayName: String = ""
    var BSDName: String = ""
    var address: String = ""
}

public struct Network_addr: Codable {
    var v4: String? = nil
    var v6: String? = nil
    var countryCode: String? = nil
}

public struct Network_wifi: Codable {
    var countryCode: String? = nil
    var ssid: String? = nil
    var bssid: String? = nil
    var RSSI: Int? = nil
    var noise: Int? = nil
    var transmitRate: Double? = nil
    
    var standard: String? = nil
    var mode: String? = nil
    var security: String? = nil
    var channel: String? = nil
    
    var channelBand: String? = nil
    var channelWidth: String? = nil
    var channelNumber: String? = nil
    
    mutating func reset() {
        self.countryCode = nil
        self.ssid = nil
        self.RSSI = nil
        self.noise = nil
        self.transmitRate = nil
        self.standard = nil
        self.mode = nil
        self.security = nil
        self.channel = nil
    }
}

public struct Bandwidth: Codable {
    var upload: Int64 = 0
    var download: Int64 = 0
}

public struct Network_Usage: Codable {
    var bandwidth: Bandwidth = Bandwidth()
    var total: Bandwidth = Bandwidth()
    
    var laddr: Network_addr = Network_addr() // local ip
    var raddr: Network_addr = Network_addr() // remote ip
    
    var interface: Network_interface? = nil
    var connectionType: Network_t? = nil
    var status: Bool = false
    
    var wifiDetails: Network_wifi = Network_wifi()
    
    mutating func reset() {
        self.bandwidth = Bandwidth()
        
        self.laddr = Network_addr()
        self.raddr = Network_addr()
        
        self.interface = nil
        self.connectionType = nil
        
        self.wifiDetails.reset()
    }
    
    public func remote() -> Data? {
        let addr = "\(self.laddr.v4 ?? ""),\(self.laddr.v6 ?? ""),\(self.raddr.v4 ?? ""),\(self.raddr.v6 ?? "")"
        let string = "1,\(self.interface?.BSDName ?? ""),1,\(self.bandwidth.download),\(self.bandwidth.upload),\(addr)$"
        return string.data(using: .utf8)
    }
}

public struct Network_Connectivity: Codable {
    var status: Bool = false
    var latency: Double = 0
}

public struct Network_Process: Codable, Process_p {
    public var pid: Int
    public var name: String
    public var time: Date
    public var download: Int
    public var upload: Int
    public var icon: NSImage {
        get {
            if let app = NSRunningApplication(processIdentifier: pid_t(self.pid)), let icon = app.icon {
                return icon
            }
            return Constants.defaultProcessIcon
        }
    }
    
    public init(pid: Int = 0, name: String = "", time: Date = Date(), download: Int = 0, upload: Int = 0) {
        self.pid = pid
        self.name = name
        self.time = time
        self.download = download
        self.upload = upload
    }
}


struct ipResponse: Decodable {
    var ip: String
    var country: String
    var cc: String
}

// swiftlint:disable control_statement
extension CWPHYMode: @retroactive CustomStringConvertible {
    public var description: String {
        switch(self) {
        case .mode11a:  return "802.11a"
        case .mode11ac: return "802.11ac"
        case .mode11b:  return "802.11b"
        case .mode11g:  return "802.11g"
        case .mode11n:  return "802.11n"
        case .mode11ax: return "802.11ax"
        case .modeNone: return "none"
        @unknown default: return "unknown"
        }
    }
}

extension CWInterfaceMode: @retroactive CustomStringConvertible {
    public var description: String {
        switch(self) {
        case .hostAP:       return "AP"
        case .IBSS:         return "Adhoc"
        case .station:      return "Station"
        case .none:         return "none"
        @unknown default:   return "unknown"
        }
    }
}

extension CWSecurity: @retroactive CustomStringConvertible {
    public var description: String {
        switch(self) {
        case .none:               return "none"
        case .WEP:                return "WEP"
        case .wpaPersonal:        return "WPA Personal"
        case .wpaPersonalMixed:   return "WPA Personal Mixed"
        case .wpa2Personal:       return "WPA2 Personal"
        case .personal:           return "Personal"
        case .dynamicWEP:         return "Dynamic WEP"
        case .wpaEnterprise:      return "WPA Enterprise"
        case .wpaEnterpriseMixed: return "WPA Enterprise Mixed"
        case .wpa2Enterprise:     return "WPA2 Enterprise"
        case .enterprise:         return "Enterprise"
        case .unknown:            return "unknown"
        case .wpa3Personal:       return "WPA3 Personal"
        case .wpa3Enterprise:     return "WPA3 Enterprise"
        case .wpa3Transition:     return "WPA3 Transition"
        @unknown default:         return "unknown"
        }
    }
}

extension CWChannelBand: @retroactive CustomStringConvertible {
    public var description: String {
        switch(self) {
        case .band2GHz:     return "2 GHz"
        case .band5GHz:     return "5 GHz"
        case .band6GHz:     return "6 GHz"
        case .bandUnknown:  return "unknown"
        @unknown default:   return "unknown"
        }
    }
}

extension CWChannelWidth: @retroactive CustomStringConvertible {
    public var description: String {
        switch(self) {
        case .width20MHz:   return "20 MHz"
        case .width40MHz:   return "40 MHz"
        case .width80MHz:   return "80 MHz"
        case .width160MHz:  return "160 MHz"
        case .widthUnknown: return "unknown"
        @unknown default:   return "unknown"
        }
    }
}
// swiftlint:enable control_statement

extension CWChannel {
    override public var description: String {
        return "\(channelNumber) (\(channelBand), \(channelWidth))"
    }
}

class NetStateMonitor: CWEventDelegate {
    static let shared: NetStateMonitor = NetStateMonitor()
    
    private var reachability: Reachability = Reachability(start: true)
    private let variablesQueue = DispatchQueue(label: "eu.exelban.NetworkUsageReader")
    private var _usage: Network_Usage = Network_Usage()
    public var usage: Network_Usage {
        get { self.variablesQueue.sync { self._usage } }
        set { self.variablesQueue.sync { self._usage = newValue } }
    }
    
    private var primaryInterface: String {
        get {
            if let global = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString), let name = global["PrimaryInterface"] as? String {
                return name
            }
            return ""
        }
    }
    
    private var interfaceID: String {
        get { self.primaryInterface }
//        set { Store.shared.set(key: "Network_interface", value: newValue) }
    }
    
    private var reader: String {
        get { "interface" }
    }
    
    public var isVPNConnected: Bool {
        vpnConnection
    }
    
    private var vpnConnection: Bool {
        if let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any], let scopes = settings["__SCOPED__"] as? [String: Any] {
            return !scopes.filter({ $0.key.contains("tap") || $0.key.contains("tun") || $0.key.contains("ppp") || $0.key.contains("ipsec") || $0.key.contains("ipsec0")}).isEmpty
        }
        return false
    }
    
    private var VPNMode: Bool {
//        get { Store.shared.bool(key: "Network_VPNMode", defaultValue: false) }
        get { false }
    }
    private var publicIPState: Bool {
        get { true }
//        get { Store.shared.bool(key: "Network_publicIP", defaultValue: true) }
    }
    
    private let wifiClient = CWWiFiClient.shared()
    private var lastDetailInterfaceID: String = ""
    private var lastWiFiDetailInterfaceID: String = ""
    private var didSetup: Bool = false
    
    public func ensureSetup() {
        var shouldRun = false
        self.variablesQueue.sync {
            if !self.didSetup {
                self.didSetup = true
                shouldRun = true
            }
        }
        if shouldRun {
            self.setup()
        }
    }
    
    /// Lightweight refresh of live Wi-Fi signal metrics (RSSI, noise, link rate, channel) without spawning subprocesses.
    public func refreshLiveWiFiStats() {
        let ifaceName = self.interfaceID
        guard !ifaceName.isEmpty, let iface = CWWiFiClient.shared().interface(withName: ifaceName) else { return }
        let rssi = iface.rssiValue()
        let noise = iface.noiseMeasurement()
        let rate = iface.transmitRate()
        let phy = iface.activePHYMode().description
        let ch = iface.wlanChannel()
        let ssid = iface.ssid()
        self.variablesQueue.sync {
            if let ssid, !ssid.isEmpty { self._usage.wifiDetails.ssid = ssid }
            self._usage.wifiDetails.RSSI = rssi
            self._usage.wifiDetails.noise = noise
            self._usage.wifiDetails.transmitRate = rate
            if phy != "none" && phy != "unknown" {
                self._usage.wifiDetails.standard = phy
            }
            if let ch {
                self._usage.wifiDetails.channel = ch.description
                self._usage.wifiDetails.channelBand = ch.channelBand.description
                self._usage.wifiDetails.channelWidth = ch.channelWidth.description
                self._usage.wifiDetails.channelNumber = ch.channelNumber.description
            }
        }
    }
    
    public func setup() {
        self.reachability.reachable = {
//            if self.active {
                self.getPublicIP()
                self.getDetails()
                self.getWiFiDetails()
//            }
        }
        self.reachability.unreachable = {
//            if self.active {
                self.getWiFiDetails()
                self.usage.reset()
//                self.callback(self.usage)
//            }
        }
        
//        NotificationCenter.default.addObserver(self, selector: #selector(refreshPublicIP), name: .refreshPublicIP, object: nil)
//        NotificationCenter.default.addObserver(self, selector: #selector(resetTotalNetworkUsage), name: .resetTotalNetworkUsage, object: nil)
        
        DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + 1) {
//            if self.active {
                self.getPublicIP()
                self.getDetails()
//            }
        }
        
//        if let usage = self.value {
//            self.usage = usage
//            self.usage.bandwidth = Bandwidth()
//        }
        
        self.wifiClient.delegate = self
        self.startListeningForWifiEvents()
    }
    
    public func terminate() {
        self.reachability.stop()
        self.stopListeningForWifiEvents()
    }
    
    public func read() {
        let targetInterface = self.interfaceID
        if targetInterface != self.lastDetailInterfaceID {
            self.getDetails(for: targetInterface)
        }
        
        let current: Bandwidth = self.reader == "interface"
            ? self.readInterfaceBandwidth(for: targetInterface)
            : self.readProcessBandwidth()
        
        var updatedUsage = self.usage
        
        // allows to reset the value to 0 when first read
        var deltaUpload: Int64 = 0
        var deltaDownload: Int64 = 0
        if updatedUsage.bandwidth.upload != 0 {
            deltaUpload = max(current.upload - updatedUsage.bandwidth.upload, 0)
        }
        if updatedUsage.bandwidth.download != 0 {
            deltaDownload = max(current.download - updatedUsage.bandwidth.download, 0)
        }
        
        updatedUsage.total.upload += deltaUpload
        updatedUsage.total.download += deltaDownload
        updatedUsage.status = self.reachability.isReachable
        
        updatedUsage.bandwidth.upload = current.upload
        updatedUsage.bandwidth.download = current.download
        
        self.usage = updatedUsage
    }
    
    /// Fast path for bandwidth-only consumers (e.g. HardwareInfoView) without spawning system_profiler
    public func readBandwidth() -> Bandwidth {
        let targetInterface = self.interfaceID
        let current = self.readInterfaceBandwidth(for: targetInterface)
        self.variablesQueue.sync {
            self._usage.bandwidth = current
        }
        return current
    }
    
    private func readInterfaceBandwidth(for targetInterface: String) -> Bandwidth {//這兩個數值是自 macOS 開機以來的累積位元組數（bytes）
        guard !targetInterface.isEmpty else { return Bandwidth() }
        var interfaceAddresses: UnsafeMutablePointer<ifaddrs>? = nil
        var totalUpload: Int64 = 0
        var totalDownload: Int64 = 0
        guard getifaddrs(&interfaceAddresses) == 0 else {
            return Bandwidth()
        }
        defer { freeifaddrs(interfaceAddresses) }
        
        var localV4: String?
        var localV6: String?
        var pointer = interfaceAddresses
        while let current = pointer {
            pointer = current.pointee.ifa_next
            
            guard String(cString: current.pointee.ifa_name) == targetInterface else {
                continue
            }
            if let (family, ipStr) = self.extractLocalIP(current) {
                if family == UInt8(AF_INET) { localV4 = ipStr }
                else if family == UInt8(AF_INET6) { localV6 = ipStr }
            }
            
            if let info = self.getBytesInfo(current) {
                totalUpload += info.upload
                totalDownload += info.download
            }
        }
        
        if localV4 != nil || localV6 != nil {
            self.variablesQueue.sync {
                if let v4 = localV4 { self._usage.laddr.v4 = v4 }
                if let v6 = localV6 { self._usage.laddr.v6 = v6 }
            }
        }
        
        return Bandwidth(upload: totalUpload, download: totalDownload)
    }
    
    private func readProcessBandwidth() -> Bandwidth {
        let task = Process()
        task.launchPath = "/usr/bin/nettop"
        task.arguments = ["-P", "-L", "1", "-n", "-k", "time,interface,state,rx_dupe,rx_ooo,re-tx,rtt_avg,rcvsize,tx_win,tc_class,tc_mgt,cc_algo,P,C,R,W,arch"]
        task.environment = [
            "NSUnbufferedIO": "YES",
            "LC_ALL": "en_US.UTF-8"
        ]
        
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        
        defer {
            inputPipe.fileHandleForWriting.closeFile()
            outputPipe.fileHandleForReading.closeFile()
            errorPipe.fileHandleForReading.closeFile()
        }
        
        task.standardInput = inputPipe
        task.standardOutput = outputPipe
        task.standardError = errorPipe
        
        do {
            try task.run()
        } catch let err {
            error("read bandwidth from processes: \(err)")
            return Bandwidth()
        }
        
        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let output = String(data: outputData, encoding: .utf8)
        _ = String(data: errorData, encoding: .utf8)
        guard let output, !output.isEmpty else { return Bandwidth() }

        var totalUpload: Int64 = 0
        var totalDownload: Int64 = 0
        var firstLine = false
        output.enumerateLines { (line, _) in
            if !firstLine {
                firstLine = true
                return
            }
            
            let parsedLine = line.split(separator: ",")
            guard parsedLine.count >= 3 else {
                return
            }
            
            if let download = Int64(parsedLine[1]) {
                totalDownload += download
            }
            if let upload = Int64(parsedLine[2]) {
                totalUpload += upload
            }
        }
        
        return Bandwidth(upload: totalUpload, download: totalDownload)
    }
    
    public func getDetails(for overrideInterfaceID: String? = nil) {
        let targetInterface = overrideInterfaceID ?? self.interfaceID
        guard !targetInterface.isEmpty else { return }
        self.lastDetailInterfaceID = targetInterface
        
        var matchedInterface: Network_interface?
        var matchedType: Network_t?
        for interface in SCNetworkInterfaceCopyAll() as NSArray {
            let scInterface = interface as! SCNetworkInterface
            if let bsdName = SCNetworkInterfaceGetBSDName(scInterface), bsdName as String == targetInterface,
               let type = SCNetworkInterfaceGetInterfaceType(scInterface),
               let displayName = SCNetworkInterfaceGetLocalizedDisplayName(scInterface),
               let address = SCNetworkInterfaceGetHardwareAddressString(scInterface) {
                matchedInterface = Network_interface(displayName: displayName as String, BSDName: bsdName as String, address: address as String)
                
                switch type {
                case kSCNetworkInterfaceTypeEthernet:
                    matchedType = .ethernet
                case kSCNetworkInterfaceTypeIEEE80211, kSCNetworkInterfaceTypeWWAN:
                    matchedType = .wifi
                case kSCNetworkInterfaceTypeBluetooth:
                    matchedType = .bluetooth
                default:
                    matchedType = .other
                }
                break
            }
        }
        
        guard let matchedInterface else { return }
        self.variablesQueue.sync {
            self._usage.interface = matchedInterface
            self._usage.connectionType = matchedType
        }
        
        if matchedType == .wifi && self.lastWiFiDetailInterfaceID != targetInterface {
            self.lastWiFiDetailInterfaceID = targetInterface
            self.getWiFiDetails()
        }
    }
    
    private func getWiFiDetails() {
        if let interface = CWWiFiClient.shared().interface(withName: self.interfaceID) {
            if let ssid = interface.ssid() {
                self.usage.wifiDetails.ssid = ssid
            }
            if let bssid = interface.bssid() {
                self.usage.wifiDetails.bssid = bssid
            }
            if let cc = interface.countryCode() {
                self.usage.wifiDetails.countryCode = cc
            }
            
            self.usage.wifiDetails.RSSI = interface.rssiValue()
            self.usage.wifiDetails.noise = interface.noiseMeasurement()
            self.usage.wifiDetails.transmitRate = interface.transmitRate()
            
            self.usage.wifiDetails.standard = interface.activePHYMode().description
            self.usage.wifiDetails.mode = interface.interfaceMode().description
            self.usage.wifiDetails.security = interface.security().description
            
            if let ch = interface.wlanChannel() {
                self.usage.wifiDetails.channel = ch.description
                
                self.usage.wifiDetails.channelBand = ch.channelBand.description
                self.usage.wifiDetails.channelWidth = ch.channelWidth.description
                self.usage.wifiDetails.channelNumber = ch.channelNumber.description
            }
        }
        
        if self.usage.wifiDetails.ssid == nil || self.usage.wifiDetails.ssid == "" {
            if #available(macOS 15, *) {
                guard let res = process(path: "/usr/sbin/system_profiler", arguments: ["SPAirPortDataType", "-json"]) else {
                    return
                }
                do {
                    if let json = try JSONSerialization.jsonObject(with: Data(res.utf8), options: []) as? [String: Any] {
                        if let arr = json["SPAirPortDataType"] as? [[String: Any]],
                           let airport = arr.first(where: { $0["spairport_airport_interfaces"] != nil }),
                           let interfaces = airport["spairport_airport_interfaces"] as? [[String: Any]],
                           let interface = interfaces.first(where: { $0["_name"] as? String == self.interfaceID }),
                           let obj = interface["spairport_current_network_information"] as? [String: Any] {
                            
                            self.usage.wifiDetails.ssid = obj["_name"] as? String
                            self.usage.wifiDetails.countryCode = obj["spairport_network_country_code"] as? String
                            self.usage.wifiDetails.standard = obj["spairport_network_phymode"] as? String
                        }
                    }
                } catch let err as NSError {
                    error("error to parse system_profiler SPAirPortDataType: \(err.localizedDescription)")
                    return
                }
            } else {
                let networksetupResponse = syncShell("networksetup -getairportnetwork \(self.interfaceID)")
                if networksetupResponse.split(separator: "\n").count == 1 {
                    let arr = networksetupResponse.split(separator: ":")
                    if let ssid = arr.last {
                        self.usage.wifiDetails.ssid = ssid.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
                    }
                }
            }
        }
    }
    
    private func extractLocalIP(_ pointer: UnsafeMutablePointer<ifaddrs>) -> (UInt8, String)? {
        guard let ifaAddr = pointer.pointee.ifa_addr else { return nil }
        var addr = ifaAddr.pointee
        guard addr.sa_family == UInt8(AF_INET) || addr.sa_family == UInt8(AF_INET6) else { return nil }
        
        var ip = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(&addr, socklen_t(addr.sa_len), &ip, socklen_t(ip.count), nil, socklen_t(0), NI_NUMERICHOST) == 0 else {
            return nil
        }
        
        let ipStr = String(cString: ip)
        guard !ipStr.isEmpty else { return nil }
        return (addr.sa_family, ipStr)
    }
    
    private func getPublicIP() {
        guard self.publicIPState else { return }
        
        struct MacStatsAddr: Decodable {
            let ipv4: String?
            let ipv6: String?
            let country: String?
        }
        struct IpifyAddr: Decodable {
            let ip: String?
        }
        
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 6
        let session = URLSession(configuration: config)
        
        if let url = URL(string: "https://api.mac-stats.com/ip") {
            session.dataTask(with: url) { [weak self] data, _, _ in
                guard let self else { return }
                if let data, let addr = try? JSONDecoder().decode(MacStatsAddr.self, from: data) {
                    self.variablesQueue.sync {
                        if let ip = addr.ipv4, self.isIPv4(ip) {
                            self._usage.raddr.v4 = ip
                        }
                        if let ip6 = addr.ipv6, !self.isIPv4(ip6) {
                            self._usage.raddr.v6 = ip6
                        }
                        if let cc = addr.country, !cc.isEmpty {
                            self._usage.raddr.countryCode = cc
                        }
                    }
                    if addr.ipv4 != nil { return }
                }
                // Fallback to ipify IPv4 endpoint
                if let fallbackURL = URL(string: "https://api.ipify.org?format=json") {
                    session.dataTask(with: fallbackURL) { [weak self] fData, _, _ in
                        guard let self, let fData,
                              let res = try? JSONDecoder().decode(IpifyAddr.self, from: fData),
                              let ip = res.ip, self.isIPv4(ip) else { return }
                        self.variablesQueue.sync {
                            self._usage.raddr.v4 = ip
                        }
                    }.resume()
                }
            }.resume()
        }
    }
    
    private func getBytesInfo(_ pointer: UnsafeMutablePointer<ifaddrs>) -> (upload: Int64, download: Int64)? {
        guard let ifaAddr = pointer.pointee.ifa_addr else { return nil }
        let addr = ifaAddr.pointee
        
        guard addr.sa_family == UInt8(AF_LINK) else {
            return nil
        }
        
        let data: UnsafeMutablePointer<if_data>? = unsafeBitCast(pointer.pointee.ifa_data, to: UnsafeMutablePointer<if_data>.self)
        return (upload: Int64(data?.pointee.ifi_obytes ?? 0), download: Int64(data?.pointee.ifi_ibytes ?? 0))
    }
    
    private func isIPv4(_ ip: String) -> Bool {
        let arr = ip.split(separator: ".").compactMap{ Int($0) }
        return arr.count == 4 && arr.filter{ $0 >= 0 && $0 < 256}.count == 4
    }
    
    @objc func refreshPublicIP() {
        self.usage.raddr.v4 = nil
        self.usage.raddr.v6 = nil
        
        DispatchQueue.global(qos: .background).async {
            self.getPublicIP()
        }
    }
    
    @objc func resetTotalNetworkUsage() {
        self.usage.total = Bandwidth()
//        self.save(self.usage)
    }
    
    private func startListeningForWifiEvents() {
        do {
            try self.wifiClient.startMonitoringEvent(with: .ssidDidChange)
        } catch let err as NSError {
            error("failed to start monitoring Wi-Fi events: \(err.localizedDescription)")
        }
    }
    
    private func stopListeningForWifiEvents() {
        do {
            try self.wifiClient.stopMonitoringEvent(with: .ssidDidChange)
        } catch let err as NSError {
            error("failed to stop monitoring Wi-Fi events: \(err.localizedDescription)")
        }
    }
    
    func ssidDidChangeForWiFiInterface(withName interfaceName: String) {
        self.getWiFiDetails()
    }
}

public class NetWorkProcessReader {
    static let shared = NetWorkProcessReader()
    
    private let title: String = "Network"
    private let lock = NSLock()
    private var previous: [Network_Process] = []
    private var previousTimestamp: TimeInterval = 0
    
    private var numberOfProcesses: Int {
        get {
            return 8
        }
    }
    
    public func read() -> [Network_Process] {
        lock.lock()
        defer { lock.unlock() }
        if self.numberOfProcesses == 0 {
            return []
        }
        
        let task = Process()
        task.launchPath = "/usr/bin/nettop"
        task.arguments = ["-P", "-L", "1", "-n", "-k", "time,interface,state,rx_dupe,rx_ooo,re-tx,rtt_avg,rcvsize,tx_win,tc_class,tc_mgt,cc_algo,P,C,R,W,arch"]
        task.environment = [
            "NSUnbufferedIO": "YES",
            "LC_ALL": "en_US.UTF-8"
        ]
        
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        
        defer {
            inputPipe.fileHandleForWriting.closeFile()
            outputPipe.fileHandleForReading.closeFile()
            errorPipe.fileHandleForReading.closeFile()
        }
        
        task.standardInput = inputPipe
        task.standardOutput = outputPipe
        task.standardError = errorPipe
        
        do {
            try task.run()
        } catch let error {
            print(error)
            return []
        }
        
        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let output = String(data: outputData, encoding: .utf8)
        _ = String(data: errorData, encoding: .utf8)
        guard let output, !output.isEmpty else { return [] }
        
        var list: [Network_Process] = []
        var firstLine = false
        output.enumerateLines { (line, _) in
            if !firstLine {
                firstLine = true
                return
            }
            
            let parsedLine = line.split(separator: ",")
            guard parsedLine.count >= 3 else {
                return
            }
            
            var process = Network_Process()
            process.time = Date()
            
            let nameArray = parsedLine[0].split(separator: ".")
            if let pid = nameArray.last {
                process.pid = Int(pid) ?? 0
            }
            if let app = NSRunningApplication(processIdentifier: pid_t(process.pid) ) {
                process.name = app.localizedName ?? nameArray.dropLast().joined(separator: ".")
            } else {
                process.name = nameArray.dropLast().joined(separator: ".")
            }
            
            if process.name == "" {
                process.name = "\(process.pid)"
            }
            
            if let download = Int(parsedLine[1]) {
                process.download = download
            }
            if let upload = Int(parsedLine[2]) {
                process.upload = upload
            }
            
            list.append(process)
        }
        
        var processes: [Network_Process] = []
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let elapsed = max(0.25, nowUptime - self.previousTimestamp)
        let hasValidPrev = !self.previous.isEmpty && self.previousTimestamp > 0 && (nowUptime - self.previousTimestamp) < 15.0
        
        if !hasValidPrev {
            self.previous = list
            self.previousTimestamp = nowUptime
            // First snapshot only has cumulative bytes since launch; report 0 B/s until next delta tick
            processes = list.map { Network_Process(pid: $0.pid, name: $0.name, time: $0.time, download: 0, upload: 0) }
        } else {
            var indexByPID: [Int: Int] = Dictionary(minimumCapacity: list.count)
            for (idx, item) in list.enumerated() where indexByPID[item.pid] == nil {
                indexByPID[item.pid] = idx
            }
            let now = Date()
            for pp in self.previous {
                if let i = indexByPID[pp.pid] {
                    let p = list[i]
                    
                    let deltaDown = max(0, p.download - pp.download)
                    let deltaUp = max(0, p.upload - pp.upload)
                    let downPerSec = Int((Double(deltaDown) / elapsed).rounded())
                    let upPerSec = Int((Double(deltaUp) / elapsed).rounded())
                    let time = deltaDown == 0 && deltaUp == 0 ? pp.time : now
                    list[i].time = time
                    
                    processes.append(Network_Process(pid: p.pid, name: p.name, time: time, download: downPerSec, upload: upPerSec))
                }
            }
            self.previous = list
            self.previousTimestamp = nowUptime
        }
        
        processes.sort {
            let firstMax = max($0.download, $0.upload)
            let secondMax = max($1.download, $1.upload)
            let firstMin = min($0.download, $0.upload)
            let secondMin = min($1.download, $1.upload)
            
            if firstMax == secondMax && firstMin == secondMin { // download and upload values are the same, sort by time
                return $0.time < $1.time
            } else if firstMax == secondMax && firstMin != secondMin { // max values are the same, min not. Sort by min values
                return firstMin < secondMin
            }
            return firstMax < secondMax // max values are not the same, sort by max value
        }
        
//        print(processes.suffix(self.numberOfProcesses).reversed())
        
        return processes.suffix(self.numberOfProcesses).reversed()
    }
}
