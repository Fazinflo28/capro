import Carbon.HIToolbox
import Foundation

/// A system-wide keyboard shortcut (works even when another app is in front).
/// Uses the classic Carbon hot key API, which needs no special permission.
final class HotKey {
    private static var instances: [UInt32: HotKey] = [:]
    private static var handlerInstalled = false

    private var hotKeyRef: EventHotKeyRef?
    private let id: UInt32
    private let action: () -> Void

    /// Default: Cmd+Shift+2
    static func commandShift2(action: @escaping () -> Void) -> HotKey? {
        HotKey(keyCode: UInt32(kVK_ANSI_2), modifiers: UInt32(cmdKey | shiftKey), id: 1, action: action)
    }

    /// Pause / resume: Cmd+Shift+1
    static func commandShift1(action: @escaping () -> Void) -> HotKey? {
        HotKey(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(cmdKey | shiftKey), id: 2, action: action)
    }

    init?(keyCode: UInt32, modifiers: UInt32, id: UInt32, action: @escaping () -> Void) {
        self.id = id
        self.action = action
        HotKey.installHandlerIfNeeded()

        let hotKeyID = EventHotKeyID(signature: OSType(0x4D595243) /* 'MYRC' */, id: id)
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        guard status == noErr else { return nil }
        HotKey.instances[id] = self
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        HotKey.instances[id] = nil
    }

    private static func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event,
                                           EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID),
                                           nil,
                                           MemoryLayout<EventHotKeyID>.size,
                                           nil,
                                           &hotKeyID)
            guard status == noErr else { return status }
            let pressedID = hotKeyID.id
            DispatchQueue.main.async { HotKey.instances[pressedID]?.action() }
            return noErr
        }, 1, &eventType, nil, nil)
    }
}
