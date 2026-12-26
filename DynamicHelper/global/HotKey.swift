//
//  HotKey.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/8/5.
//

import Cocoa
import Carbon.HIToolbox

class HotKeyManager {
    static let shared = HotKeyManager()
    private static let hotKeySignature: OSType = OSType(bitPattern: Int32(truncatingIfNeeded: "HK01".fourCharCodeValue))
    
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyHandler: (() -> Void)?
    
    deinit {
        unregisterHotKey()
        if let handlerRef = eventHandlerRef {
            RemoveEventHandler(handlerRef)
            eventHandlerRef = nil
        }
    }
    
    func unregisterHotKey() {
        if let existingRef = hotKeyRef {
            UnregisterEventHotKey(existingRef)
            hotKeyRef = nil
        }
    }
    
    func registerHotKey(keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) {
        unregisterHotKey()
        
        let eventHotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: 1)
        self.hotKeyHandler = handler
        
        // 註冊快捷鍵
        let status = RegisterEventHotKey(keyCode,
                                         modifiers,
                                         eventHotKeyID,
                                         GetApplicationEventTarget(),
                                         0,
                                         &hotKeyRef)
        
        guard status == noErr else {
            print("❌ 註冊快捷鍵失敗：\(status)")
            return
        }
        
        // 僅安裝一次熱鍵事件處理器，避免重複安裝造成洩漏或重複觸發
        if eventHandlerRef == nil {
            var eventType = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            )
            InstallEventHandler(
                GetApplicationEventTarget(),
                { (_, theEvent, _) in
                    var hotKeyID = EventHotKeyID()
                    GetEventParameter(theEvent,
                                      EventParamName(kEventParamDirectObject),
                                      EventParamType(typeEventHotKeyID),
                                      nil,
                                      MemoryLayout<EventHotKeyID>.size,
                                      nil,
                                      &hotKeyID)
                    
                    if hotKeyID.signature == HotKeyManager.hotKeySignature {
                        HotKeyManager.shared.hotKeyHandler?()
                    }
                    
                    return noErr
                },
                1,
                &eventType,
                nil,
                &eventHandlerRef
            )
        }
    }
}

extension String {
    var fourCharCodeValue: FourCharCode {
        var result: FourCharCode = 0
        if let data = self.data(using: .macOSRoman), data.count == 4 {
            data.withUnsafeBytes {
                result = $0.load(as: FourCharCode.self)
            }
        }
        return result
    }
}
