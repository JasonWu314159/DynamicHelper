// Owns a global, consuming auxiliary-key tap independently of the remote-control tap.
import AppKit
import Combine
import CoreGraphics

final class SystemAdjustmentController: ObservableObject {
    static let shared = SystemAdjustmentController()
    @Published private(set) var status = "尚未啟用"
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var observers: [NSObjectProtocol] = []
    private var wakeObserver: NSObjectProtocol?
    private var consumedKeys = Set<SystemAdjustmentKey>()
    private static let auxiliaryEventRawValue: UInt32 = 14

    static var remoteActive: Bool {
        let remote = RemoteInputInterceptor.shared
        return remote.isControling || remote.isAcquiringInput
    }

    static func enabled(_ kind: SystemAdjustmentKind) -> Bool {
        InteractionPreferences.enabled(kind == .volume ? InteractionPreferences.volumeHUD : InteractionPreferences.brightnessHUD)
    }

    func start() {
        guard observers.isEmpty else { return }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        })
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        refresh()
    }

    func stop() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        removeTap()
    }

    func requestPermissions() {
        RemoteControlPermissions.requestControl()
        RemoteControlPermissions.requestMonitoring()
        refresh()
    }

    func refresh() {
        guard Self.enabled(.volume) || Self.enabled(.brightness) else {
            removeTap()
            status = "已關閉，保留系統原生提示"
            return
        }
        let permissions = RemoteControlPermissions.current()
        guard permissions.canPost && permissions.canListen else {
            removeTap()
            status = "需要輸入監控與輸入控制權限，暫時使用系統原生提示"
            return
        }
        if let tap, CFMachPortIsValid(tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
            if CGEvent.tapIsEnabled(tap: tap) { status = "按鍵攔截已啟用"; return }
        }
        removeTap()
        let mask = CGEventMask(1) << Self.auxiliaryEventRawValue
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            return Unmanaged<SystemAdjustmentController>.fromOpaque(context).takeUnretainedValue()
                .handle(type: type, event: event)
        }
        guard let installed = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                 options: .defaultTap, eventsOfInterest: mask, callback: callback, userInfo: context)
                ?? CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap,
                 options: .defaultTap, eventsOfInterest: mask, callback: callback, userInfo: context),
              let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, installed, 0) else {
            status = "無法攔截媒體鍵，暫時使用系統原生提示"
            return
        }
        tap = installed
        source = runLoopSource
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: installed, enable: true)
        status = CGEvent.tapIsEnabled(tap: installed) ? "按鍵攔截已啟用" : "按鍵攔截未啟用"
    }

    private func removeTap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        consumedKeys.removeAll()
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let passthrough = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            consumedKeys.removeAll()
            DispatchQueue.main.async { [weak self] in self?.refresh() }
            return passthrough
        }
        guard !Self.remoteActive else {
            consumedKeys.removeAll()
            return passthrough
        }
        guard type.rawValue == Self.auxiliaryEventRawValue, let auxiliary = NSEvent(cgEvent: event),
              auxiliary.type == .systemDefined, auxiliary.subtype.rawValue == 8,
              let keyEvent = SystemAdjustmentKeyEvent(data1: auxiliary.data1) else { return passthrough }
        let key = keyEvent.key
        if !keyEvent.isDown {
            return consumedKeys.remove(key) != nil ? nil : passthrough
        }
        if !keyEvent.isRepeat { consumedKeys.remove(key) }
        guard Self.enabled(key.kind) else { return passthrough }
        let flags = auxiliary.modifierFlags
        guard flags.intersection([.command, .control]).isEmpty,
              !flags.contains(.option) || flags.contains(.shift) else { return passthrough }
        // Expanded/locked panels and an unacknowledged timer have no compact hint slot. Let macOS
        // provide feedback instead of consuming a key with nowhere to show it.
        let island = IslandTypeManager.shared
        guard island.NowType.level < IslandTypeManager.StandardSizeLevel, !island.isLock,
              !HoverState.IslandHoverState.isDragger,
              !island.isNotificationAwaitingAcknowledgement else { return passthrough }
        if key == .mute && keyEvent.isRepeat {
            return consumedKeys.contains(key) ? nil : passthrough
        }
        let fine = flags.contains([.shift, .option])
        let snapshot: SystemAdjustmentSnapshot?
        switch key.kind {
        case .brightness:
            snapshot = DisplayBrightness.shared.adjust(increase: key.increases, fine: fine)
                .map { SystemAdjustmentSnapshot(kind: .brightness, level: $0) }
        case .volume:
            snapshot = adjustVolume(key: key, fine: fine)
        }
        guard let snapshot else { return passthrough }
        consumedKeys.insert(key)
        DispatchQueue.main.async {
            guard !Self.remoteActive, Self.enabled(snapshot.kind) else { return }
            IslandTypeManager.shared.showCompactHint(.onSystemAdjustment, duration: 1.6, systemAdjustment: snapshot)
        }
        return nil
    }

    private func adjustVolume(key: SystemAdjustmentKey, fine: Bool) -> SystemAdjustmentSnapshot? {
        guard let current = VolumeFunc.getSystemVolume(), current.isFinite else { return nil }
        let muted = VolumeFunc.systemMuteState()
        if key == .mute {
            guard let muted, VolumeFunc.setSystemMute(!muted) else { return nil }
            return .init(kind: .volume, level: Double(current), muted: !muted)
        }
        let next = SystemAdjustmentKeyEvent.steppedLevel(Double(current), increase: key.increases, fine: fine)
        guard VolumeFunc.setSystemVolume(Float(next)) else { return nil }
        // Volume keys unmute the output, where the device has a mute control.
        if muted == true { _ = VolumeFunc.setSystemMute(false) }
        return .init(kind: .volume, level: next, muted: VolumeFunc.isSystemMuted())
    }
}
