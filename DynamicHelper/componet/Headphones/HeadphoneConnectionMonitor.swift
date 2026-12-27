// Read-only CoreAudio event monitor. No Bluetooth permissions or polling;
// it observes available audio devices and changes to the default audio route.
import Foundation
import CoreAudio

final class HeadphoneConnectionMonitor {
    static let shared = HeadphoneConnectionMonitor()
    private let queue = DispatchQueue(label: "DynamicHelper.HeadphoneConnection")
    private let systemID = AudioObjectID(kAudioObjectSystemObject)
    private var listener: AudioObjectPropertyListenerBlock?
    private var registeredSystem: [AudioObjectPropertyAddress] = []
    private var registeredDevice: [AudioObjectPropertyAddress] = []
    private var observedDevice = AudioObjectID(kAudioObjectUnknown)
    private var pendingRefresh: DispatchWorkItem?
    private var tracker = HeadphoneConnectionTracker()

    func start() {
        queue.async { [weak self] in self?.startOnQueue() }
    }

    func stop() {
        queue.async { [weak self] in self?.stopOnQueue() }
    }

    private func startOnQueue() {
        guard listener == nil else { return }
        HeadphoneDiagnostics.log("START revision=earbud-diagnostic-v1 app=\(Bundle.main.bundleURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleRefresh()
        }
        listener = block
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
            var address = Self.address(selector)
            if AudioObjectAddPropertyListenerBlock(systemID, &address, queue, block) == noErr {
                registeredSystem.append(address)
            }
        }
        refresh()
    }

    private func stopOnQueue() {
        pendingRefresh?.cancel()
        pendingRefresh = nil
        if let block = listener {
            for var address in registeredSystem {
                AudioObjectRemovePropertyListenerBlock(systemID, &address, queue, block)
            }
            removeDeviceListeners(block)
        }
        registeredSystem.removeAll()
        listener = nil
        tracker = HeadphoneConnectionTracker()
    }

    private func scheduleRefresh() {
        guard listener != nil else { return }
        pendingRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingRefresh = nil
            self?.refresh()
        }
        pendingRefresh = work
        // Coalesce profile changes during Bluetooth audio negotiation.
        queue.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func refresh() {
        guard listener != nil else { return }
        let defaultID = Self.uint32(systemID, kAudioHardwarePropertyDefaultOutputDevice)
            ?? AudioObjectID(kAudioObjectUnknown)
        watchOutput(defaultID)
        guard let ids = Self.ids(systemID, kAudioHardwarePropertyDevices) else { return }
        // Include the selected output even while the hardware list is settling.
        let allIDs = Set(ids + [defaultID]).filter { $0 != kAudioObjectUnknown }
        var devices: [String: HeadphoneDevice] = [:]
        var activeUID: String?
        for id in allIDs {
            guard let device = Self.headphone(id) else { continue }
            devices[device.uid] = device
            if id == defaultID { activeUID = device.uid }
        }
        let events = tracker.update(devices: Array(devices.values), activeUID: activeUID)
        HeadphoneDiagnostics.log("REFRESH audioDevices=\(allIDs.count) defaultID=\(defaultID) headphones=\(devices.count) events=\(events.count)")
        // One toast per coalesced hardware change. Prefer the active output
        // if several Bluetooth audio profiles become available together.
        guard let event = events.first else { return }
        HeadphoneDiagnostics.log("EVENT id=\(event.id) name=\(HeadphoneDiagnostics.safe(event.device.name)) detected=\(event.device.kind) active=\(event.device.uid == activeUID)")
        DispatchQueue.main.async {
            guard InteractionPreferences.enabled(InteractionPreferences.headphoneToast) else {
                HeadphoneDiagnostics.log("EVENT suppressed by headphone toast preference")
                return
            }
            IslandTypeManager.shared.showCompactHint(.onHeadphones, duration: 5, headphones: event)
        }
    }

    private func watchOutput(_ id: AudioObjectID) {
        guard id != observedDevice, let block = listener else { return }
        removeDeviceListeners(block)
        observedDevice = id
        guard id != kAudioObjectUnknown else { return }
        for selector in [kAudioDevicePropertyDataSource, kAudioDevicePropertyStreams] {
            var address = Self.address(selector, scope: kAudioDevicePropertyScopeOutput)
            if AudioObjectHasProperty(id, &address),
               AudioObjectAddPropertyListenerBlock(id, &address, queue, block) == noErr {
                registeredDevice.append(address)
            }
        }
    }

    private func removeDeviceListeners(_ block: @escaping AudioObjectPropertyListenerBlock) {
        for var address in registeredDevice {
            AudioObjectRemovePropertyListenerBlock(observedDevice, &address, queue, block)
        }
        registeredDevice.removeAll()
        observedDevice = AudioObjectID(kAudioObjectUnknown)
    }

    private static func headphone(_ id: AudioObjectID) -> HeadphoneDevice? {
        guard uint32(id, kAudioDevicePropertyDeviceIsAlive) != 0,
              let outputs = ids(id, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput),
              !outputs.isEmpty,
              let name = string(id, kAudioObjectPropertyName),
              let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
        let model = string(id, kAudioDevicePropertyModelUID) ?? ""
        let transport = uint32(id, kAudioDevicePropertyTransportType)
        // Exclude virtual and aggregate devices created by audio capture apps.
        guard transport != kAudioDeviceTransportTypeVirtual,
              transport != kAudioDeviceTransportTypeAggregate else { return nil }
        let terminal = outputs.contains {
            uint32($0, kAudioStreamPropertyTerminalType) == kAudioStreamTerminalTypeHeadphones
        }
        let inputs = ids(id, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput) ?? []
        let headsetMic = inputs.contains {
            uint32($0, kAudioStreamPropertyTerminalType) == kAudioStreamTerminalTypeHeadsetMicrophone
        }
        let source = uint32(id, kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeOutput)
        // Built-in analog jack drivers may use either 'hdpn' or 'hdph'.
        let headphoneSource = source == 0x6864706E || source == kAudioStreamTerminalTypeHeadphones
        guard let kind = HeadphoneKind.identify(
            name: name, model: model, headphoneTerminal: terminal || headsetMic,
            builtIn: transport == kAudioDeviceTransportTypeBuiltIn,
            headphoneSource: headphoneSource
        ) else {
            if transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE {
                HeadphoneDiagnostics.log("CLASSIFY id=\(id) name=\(HeadphoneDiagnostics.safe(name)) model=\(HeadphoneDiagnostics.safe(model)) transport=\(transport ?? 0) detected=unrecognized")
            }
            return nil
        }
        HeadphoneDiagnostics.log("CLASSIFY id=\(id) name=\(HeadphoneDiagnostics.safe(name)) model=\(HeadphoneDiagnostics.safe(model)) transport=\(transport ?? 0) terminal=\(terminal) headsetMic=\(headsetMic) headphoneSource=\(headphoneSource) detected=\(kind)")
        return HeadphoneDevice(uid: uid, name: name, kind: kind, modelUID: model,
                               isBluetooth: transport == kAudioDeviceTransportTypeBluetooth ||
                                   transport == kAudioDeviceTransportTypeBluetoothLE)
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var addr = address(selector, scope: scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func ids(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID]? {
        var addr = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr else { return nil }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        guard count > 0 else { return [] }
        var values = [AudioObjectID](repeating: 0, count: count)
        let status = values.withUnsafeMutableBufferPointer { buffer in
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, buffer.baseAddress!)
        }
        guard status == noErr else { return nil }
        return Array(values.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr,
              let text = value?.takeRetainedValue() else { return nil }
        return text as String
    }
}
