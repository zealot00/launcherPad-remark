import AppKit
import Carbon.HIToolbox

/// A system wide hot key registered through Carbon.
///
/// Carbon hot keys are handled by the window server and therefore work
/// without the accessibility permission that `NSEvent` global monitors
/// would require.
final class GlobalHotKey {

    /// 'CLPD'
    private static let signature: OSType = 0x434C_5044
    /// 'CLPT' — the signature of the diagnostic modes.
    ///
    /// They must not fight the running application for the hot key: the
    /// window server only gives it to the first one that asks for it.
    static let toolSignature: OSType = 0x434C_5054

    private var signature: OSType = GlobalHotKey.signature

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private let identifier: UInt32
    private var registered = false

    var onTrigger: (() -> Void)?

    init(identifier: UInt32 = 1, signature: OSType = GlobalHotKey.signature) {
        self.identifier = identifier
        self.signature = signature
    }

    deinit {
        unregister()
    }

    /// Registers the hot key. `keyCode` is a virtual key code (e.g. the
    /// space bar), `modifiers` a combination of the Carbon modifier masks.
    @discardableResult
    func register(keyCode: UInt32, modifiers: UInt32) -> Bool {
        unregister()

        let hotKeyID = EventHotKeyID(signature: signature, id: identifier)
        let status = RegisterEventHotKey(keyCode,
                                         modifiers,
                                         hotKeyID,
                                         GetEventDispatcherTarget(),
                                         0,
                                         &hotKeyRef)
        guard status == noErr, hotKeyRef != nil else {
            NSLog("ClassicLaunchpad: RegisterEventHotKey failed with status \(status)")
            return false
        }

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))

        let context = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(GetEventDispatcherTarget(),
                                                Self.handler,
                                                1,
                                                &eventType,
                                                context,
                                                &eventHandler)
        guard installStatus == noErr else {
            NSLog("ClassicLaunchpad: InstallEventHandler failed with status \(installStatus)")
            unregister()
            return false
        }

        registered = true
        return true
    }

    func unregister() {
        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        registered = false
    }

    var isRegistered: Bool { registered }

    private static let handler: EventHandlerUPP = { _, event, userData in
        guard let event, let userData else { return OSStatus(eventNotHandledErr) }

        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(event,
                                       EventParamName(kEventParamDirectObject),
                                       EventParamType(typeEventHotKeyID),
                                       nil,
                                       MemoryLayout<EventHotKeyID>.size,
                                       nil,
                                       &hotKeyID)
        guard status == noErr else { return OSStatus(eventNotHandledErr) }

        let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
        DispatchQueue.main.async {
            hotKey.onTrigger?()
        }
        return noErr
    }
}
