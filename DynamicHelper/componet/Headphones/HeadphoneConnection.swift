// Pure headphone identification and connection-event deduplication.
import Foundation

enum HeadphoneKind: Equatable {
    case headphones, airPods, airPodsPro, airPodsMax

    var isAirPods: Bool { self != .headphones }

    private static func compactIdentity(_ value: String) -> String {
        value.lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
    }

    // Hardware model strings and product IDs are independent of the user's alias.
    static func hardwareIdentity(model: String) -> HeadphoneHardwareIdentity? {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        // macOS device model codes, not marketing generation numbers.
        switch lower {
        case "airpods1,1": return HeadphoneHardwareIdentity.appleProduct(0x2002)
        case "airpods1,2", "airpods1,3": return HeadphoneHardwareIdentity.appleProduct(0x200F)
        case "airpodspro1,1": return HeadphoneHardwareIdentity.appleProduct(0x200E)
        case "airpodsmax1,1": return HeadphoneHardwareIdentity.appleProduct(0x200A)
        case "airpods3,1": return .init(kind: .airPodsPro, name: "AirPods Pro (2nd generation)")
        case "airpods3,4": return .init(kind: .airPodsPro, name: "AirPods Pro (3rd generation)")
        case "airpods3,2", "airpods3,3": return .init(kind: .airPods, name: "AirPods 4")
        default: break
        }
        if lower.hasPrefix("device1,"), let id = UInt16(lower.dropFirst("device1,".count)) {
            return HeadphoneHardwareIdentity.appleProduct(id)
        }
        let compact = compactIdentity(trimmed)
        if compact.contains("airpodspro") { return .init(kind: .airPodsPro, name: "AirPods Pro") }
        if compact.contains("airpodsmax") { return .init(kind: .airPodsMax, name: "AirPods Max") }
        if compact.contains("airpods") && !trimmed.contains(",") {
            return .init(kind: .airPods, name: "AirPods")
        }
        return nil
    }

    static func identify(name: String, model: String, headphoneTerminal: Bool,
                         builtIn: Bool, headphoneSource: Bool) -> Self? {
        let identity = (name + " " + model).lowercased()
        if let hardware = hardwareIdentity(model: model) { return hardware.kind }
        let namedModel = compactIdentity(name)
        if namedModel.contains("airpodspro") { return .airPodsPro }
        if namedModel.contains("airpodsmax") { return .airPodsMax }
        if namedModel.contains("airpods") { return .airPods }

        let names = ["headphone", "headset", "earphone", "earbud", "earpod",
                     "galaxy buds", "pixel buds", "freebuds", "quietcomfort",
                     "wh-1000", "wf-1000", "耳機", "耳机", "イヤホン", "ヘッドホン"]
        let namedHeadphones = names.contains { identity.contains($0) }
        if namedHeadphones || headphoneSource || (!builtIn && headphoneTerminal) {
            return .headphones
        }
        // Built-in speaker devices can advertise a headphone-capable stream
        // even before anything is plugged in.
        return nil
    }
}

// Apple Bluetooth product IDs: macOS CoreTypes.bundle device model tags and
// the corroborating Bluetooth PID list (https://theapplewiki.com/wiki/Bluetooth_PIDs).
// These values identify the hardware family even after an AirPods rename.
struct HeadphoneHardwareIdentity: Equatable {
    let kind: HeadphoneKind
    let name: String

    static func appleProduct(_ id: UInt16) -> Self? {
        switch id {
        case 0x2002: return .init(kind: .airPods, name: "AirPods (1st generation)")
        case 0x200F: return .init(kind: .airPods, name: "AirPods (2nd generation)")
        case 0x2013: return .init(kind: .airPods, name: "AirPods (3rd generation)")
        case 0x2019, 0x201C, 0x201E, 0x2020: return .init(kind: .airPods, name: "AirPods 4")
        case 0x201B: return .init(kind: .airPods, name: "AirPods 4 (ANC)")
        case 0x2030, 0x2036: return .init(kind: .airPods, name: "AirPods 5")
        case 0x200E: return .init(kind: .airPodsPro, name: "AirPods Pro (1st generation)")
        case 0x2014: return .init(kind: .airPodsPro, name: "AirPods Pro (2nd generation, Lightning)")
        case 0x2024: return .init(kind: .airPodsPro, name: "AirPods Pro (2nd generation, USB-C)")
        case 0x2027: return .init(kind: .airPodsPro, name: "AirPods Pro (3rd generation)")
        case 0x200A: return .init(kind: .airPodsMax, name: "AirPods Max (Lightning)")
        case 0x201F: return .init(kind: .airPodsMax, name: "AirPods Max (USB-C)")
        case 0x202D: return .init(kind: .airPodsMax, name: "AirPods Max 2")
        default: return nil
        }
    }
}

struct HeadphoneDevice: Equatable {
    let uid: String
    let name: String
    let kind: HeadphoneKind
    let modelUID: String
    let isBluetooth: Bool

    init(uid: String, name: String, kind: HeadphoneKind, modelUID: String = "", isBluetooth: Bool = false) {
        self.uid = uid
        self.name = name
        self.kind = kind
        self.modelUID = modelUID
        self.isBluetooth = isBluetooth
    }
}

struct HeadphoneConnection: Identifiable, Equatable {
    let id = UUID()
    let device: HeadphoneDevice
}

// CoreAudio may report the device-list and default-route changes separately.
// A newly connected headset should only produce one toast, including on wake.
struct HeadphoneConnectionTracker {
    private var known: Set<String>?
    private var activeUID: String?
    private var lastShown: [String: Date] = [:]

    mutating func update(devices: [HeadphoneDevice], activeUID newActive: String?,
                         now: Date = .now) -> [HeadphoneConnection] {
        let current = Set(devices.map(\.uid))
        guard let previous = known else {
            known = current
            activeUID = newActive
            return []
        }
        let added = current.subtracting(previous)
        // Drop timestamps after a genuine disconnect so quick reconnects work.
        lastShown = lastShown.filter { current.contains($0.key) }
        let switched = newActive != activeUID
        known = current
        activeUID = newActive

        var candidates = devices.filter { added.contains($0.uid) }
        if switched, let active = devices.first(where: { $0.uid == newActive }),
           !added.contains(active.uid) {
            candidates.append(active)
        }
        // The default output is most relevant when multiple devices appear.
        candidates.sort {
            ($0.uid == newActive ? 0 : 1, $0.uid) < ($1.uid == newActive ? 0 : 1, $1.uid)
        }
        var events: [HeadphoneConnection] = []
        for device in candidates {
            if let last = lastShown[device.uid], now.timeIntervalSince(last) < 2 { continue }
            lastShown[device.uid] = now
            events.append(HeadphoneConnection(device: device))
        }
        return events
    }
}
