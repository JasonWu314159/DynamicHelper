// Reads hardware identity and charge from the same connected Bluetooth report.
// Never uses the Mac battery or charging-case percentage.
import Foundation

struct HeadphoneBluetoothInfo: Equatable {
    let battery: Int?
    let hardware: HeadphoneHardwareIdentity?
    let vendorID: UInt16?
    let productID: UInt16?
}

enum HeadphoneBatteryReader {
    static func read(for device: HeadphoneDevice) -> Int? {
        readInfo(for: device)?.battery
    }

    static func readInfo(for device: HeadphoneDevice) -> HeadphoneBluetoothInfo? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["-json", "-timeout", "2", "SPBluetoothDataType"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return parseInfo(data, for: device)
    }

    // Report the lower of the available earbud percentages when both exist,
    // so the compact single value does not exaggerate remaining play time.
    static func parse(_ data: Data, for device: HeadphoneDevice) -> Int? {
        parseInfo(data, for: device)?.battery
    }

    static func parseInfo(_ data: Data, for device: HeadphoneDevice) -> HeadphoneBluetoothInfo? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let controllers = root["SPBluetoothDataType"] as? [[String: Any]] else { return nil }
        let records = controllers.flatMap { controller -> [(String, [String: Any])] in
            let connected = controller["device_connected"] as? [[String: Any]] ?? []
            return connected.flatMap { entry in
                entry.compactMap { name, raw in
                    (raw as? [String: Any]).map { (name, $0) }
                }
            }
        }

        // CoreAudio Bluetooth UIDs often contain the hardware address. If
        // available, prefer it over a potentially non-unique custom name.
        let address = bluetoothAddress(in: device.uid)
        let matchesByAddress = records.filter {
            guard let address, let raw = $0.1["device_address"] as? String else { return false }
            return bluetoothAddress(in: raw) == address
        }
        let matchesByName = records.filter { record in
            guard record.0.compare(device.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame else { return false }
            if let address, let raw = record.1["device_address"] as? String,
               let other = bluetoothAddress(in: raw) { return other == address }
            return true
        }
        let matches = matchesByAddress.isEmpty ? matchesByName : matchesByAddress
        guard matches.count == 1, let properties = matches.first?.1 else { return nil }

        let buds = ["device_batteryLevelLeft", "device_batteryLevelRight"]
            .compactMap { percentage(properties[$0]) }
        let battery = buds.min()
            ?? percentage(properties["device_batteryLevelMain"])
            ?? percentage(properties["device_batteryLevel"])
        let vendor = identifier(properties["device_vendorID"])
        let product = identifier(properties["device_productID"])
        // Apple Bluetooth company ID (0x004C), or Apple USB/PnP vendor
        // ID (0x05AC). Never interpret a different vendor's equal PID.
        let appleVendor = vendor == 0x004C || vendor == 0x05AC
        let hardware = appleVendor ? product.flatMap(HeadphoneHardwareIdentity.appleProduct) : nil
        return HeadphoneBluetoothInfo(battery: battery, hardware: hardware,
                                     vendorID: vendor, productID: product)
    }

    private static func identifier(_ raw: Any?) -> UInt16? {
        if let number = raw as? NSNumber { return UInt16(exactly: number.intValue) }
        guard let raw = raw as? String else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = text.range(of: "(?i)\\b0x[0-9a-f]+\\b", options: .regularExpression) {
            return UInt16(text[range].dropFirst(2), radix: 16)
        }
        return UInt16(text)
    }

    private static func percentage(_ raw: Any?) -> Int? {
        let value: Int?
        if let string = raw as? String {
            value = Int(string.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "%", with: ""))
        } else if let number = raw as? NSNumber {
            value = number.intValue
        } else { value = nil }
        guard let value, (0...100).contains(value) else { return nil }
        return value
    }

    private static func bluetoothAddress(in string: String) -> String? {
        guard let range = string.range(of: "(?i)[0-9a-f]{2}(?:[:-][0-9a-f]{2}){5}", options: .regularExpression) else { return nil }
        return string[range].filter(\.isHexDigit).lowercased()
    }
}
