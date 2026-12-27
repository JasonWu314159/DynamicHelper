// Run: xcrun swiftc DynamicHelper/componet/Headphones/HeadphoneConnection.swift Tests/HeadphoneConnection/main.swift -o /tmp/headphone-check && /tmp/headphone-check
import Foundation

func kind(_ name: String, model: String = "", terminal: Bool = false,
          builtIn: Bool = false, source: Bool = false) -> HeadphoneKind? {
    HeadphoneKind.identify(name: name, model: model, headphoneTerminal: terminal,
                           builtIn: builtIn, headphoneSource: source)
}

precondition(kind("Jason 的 AirPods Pro") == .airPodsPro)
precondition(kind("AirPods Max") == .airPodsMax)
precondition(kind("Air Pods") == .airPods)
precondition(kind("Custom name", model: "AirPods-Pro") == .airPodsPro)
// CoreAudio hardware metadata outranks the freely editable name.
precondition(kind("AirPods Pro", model: "AirPods Max") == .airPodsMax)
precondition(kind("AirPods", model: "AirPods Max") == .airPodsMax)
precondition(kind("AirPods Max 3", model: "AirPods Pro") == .airPodsPro)
precondition(kind("AirPods Max 3", model: "Device1,8212") == .airPodsPro)
precondition(kind("AirPods Max 3", model: "AirPods3,1") == .airPodsPro)
precondition(kind("My AirPods Pro", model: "Device1,8223") == .airPodsMax)
precondition(HeadphoneKind.hardwareIdentity(model: "BluetoothAudioDevice") == nil)
precondition(kind("External Headphones", builtIn: true) == .headphones)
precondition(kind("Unknown headset", terminal: true) == .headphones)
precondition(kind("USB Audio", terminal: true) == .headphones)
precondition(kind("MacBook Air Speakers", terminal: true, builtIn: true) == nil)
precondition(kind("MacBook Audio", builtIn: true, source: true) == .headphones)
precondition(kind("Bluetooth Speaker") == nil)
precondition(kind("HDMI") == nil)

let airpods = HeadphoneDevice(uid: "airpods", name: "AirPods Pro", kind: .airPodsPro)
let wired = HeadphoneDevice(uid: "wired", name: "External Headphones", kind: .headphones)
let now = Date(timeIntervalSince1970: 100)

var tracker = HeadphoneConnectionTracker()
precondition(tracker.update(devices: [wired], activeUID: "wired", now: now).isEmpty) // no startup toast
precondition(tracker.update(devices: [wired, airpods], activeUID: "wired", now: now.addingTimeInterval(1)).map(\.device) == [airpods])
precondition(tracker.update(devices: [wired, airpods], activeUID: "airpods", now: now.addingTimeInterval(1.5)).isEmpty) // separate route event
precondition(tracker.update(devices: [wired, airpods], activeUID: "airpods", now: now.addingTimeInterval(3)).isEmpty)
precondition(tracker.update(devices: [wired, airpods], activeUID: "wired", now: now.addingTimeInterval(4)).map(\.device) == [wired])
precondition(tracker.update(devices: [wired], activeUID: "wired", now: now.addingTimeInterval(5)).isEmpty)
precondition(tracker.update(devices: [wired, airpods], activeUID: "airpods", now: now.addingTimeInterval(5.1)).map(\.device) == [airpods])
var simultaneous = HeadphoneConnectionTracker()
precondition(simultaneous.update(devices: [], activeUID: nil, now: now).isEmpty)
precondition(simultaneous.update(devices: [wired, airpods], activeUID: "airpods", now: now.addingTimeInterval(1)).first?.device == airpods)
print("PASS headphone identification, startup baseline, connect, deduplication, switching, disconnect/reconnect, default priority")
