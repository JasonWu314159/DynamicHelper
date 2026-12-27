// Synthetic Bluetooth reports exercise address matching and battery parsing.
import Foundation

let device = HeadphoneDevice(uid: "AA-BB-CC-DD-EE-FF:output", name: "My AirPods", kind: .airPodsPro)
func report(_ connected: [[String: Any]], disconnected: [[String: Any]] = []) -> Data {
    try! JSONSerialization.data(withJSONObject: [
        "SPBluetoothDataType": [[
            "device_connected": connected, "device_not_connected": disconnected
        ]]
    ])
}
let matching = ["My AirPods": ["device_address": "AA:BB:CC:DD:EE:FF", "device_batteryLevelLeft": "88%", "device_batteryLevelRight": "72%", "device_batteryLevelCase": "25%"]]
let other = ["My AirPods": ["device_address": "BB:BB:CC:DD:EE:FF", "device_batteryLevelMain": "12%"]]
precondition(HeadphoneBatteryReader.parse(report([other, matching]), for: device) == 72)
precondition(HeadphoneBatteryReader.parse(report([other]), for: device) == nil)
precondition(HeadphoneBatteryReader.parse(report([], disconnected: [matching]), for: device) == nil)
precondition(HeadphoneBatteryReader.parse(report([["My AirPods": ["device_batteryLevelMain": "0%"]]]), for: device) == 0)
precondition(HeadphoneBatteryReader.parse(report([["My AirPods": ["device_batteryLevelCase": "42%"]]]), for: device) == nil)
precondition(HeadphoneBatteryReader.parse(report([["My AirPods": ["device_batteryLevelLeft": 255, "device_batteryLevelRight": 65]]]), for: device) == 65)
precondition(HeadphoneBatteryReader.parse(report([["My AirPods": ["device_batteryLevelMain": 80]], ["My AirPods": ["device_batteryLevelMain": 20]]]), for: device) == nil)
print("PASS Bluetooth battery address/name matching, lower earbud charge, unknown and disconnected devices")

// Product identity is bound to the matched hardware, not to its chosen name.
let renamed = HeadphoneDevice(uid: "AA-BB-CC-DD-EE-FF:output", name: "AirPods Max 3", kind: .airPodsMax, isBluetooth: true)
let pro = ["AirPods Max 3": ["device_address": "AA:BB:CC:DD:EE:FF", "device_vendorID": "0x004C", "device_productID": "0x2024", "device_batteryLevelLeft": "80%", "device_batteryLevelRight": "73%"]]
let wrongAddress = ["AirPods Max 3": ["device_address": "BB:BB:CC:DD:EE:FF", "device_vendorID": "0x004C", "device_productID": "0x200A"]]
let result = HeadphoneBatteryReader.parseInfo(report([wrongAddress, pro]), for: renamed)
precondition(result?.hardware?.kind == .airPodsPro)
precondition(result?.hardware?.name == "AirPods Pro (2nd generation, USB-C)")
precondition(result?.battery == 73)
let genuineMax = ["AirPods Pro": ["device_address": "AA:BB:CC:DD:EE:FF", "device_vendorID": 76, "device_productID": 8202]]
precondition(HeadphoneBatteryReader.parseInfo(report([genuineMax]), for: renamed)?.hardware?.kind == .airPodsMax)
let otherVendor = ["AirPods Max 3": ["device_address": "AA:BB:CC:DD:EE:FF", "device_vendorID": "0x1234", "device_productID": "0x2024"]]
precondition(HeadphoneBatteryReader.parseInfo(report([otherVendor]), for: renamed)?.hardware == nil)
print("PASS hardware product matching: renamed Pro and Max, hardware address, unrelated vendor")
