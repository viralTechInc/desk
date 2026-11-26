import Carbon.HIToolbox

/// A system-wide keyboard shortcut that works while Desk runs, whichever app is in front
/// (Carbon hot keys need no Accessibility permission and work inside the sandbox).
@MainActor
final class GlobalHotKey {
    struct Combo: Equatable {
        var keyCode: UInt32
        var modifiers: UInt32
        var display: String

        /// ⌃⌥D, for "dictate". Clear of Claude's own ⌥Space and the input-source switchers.
        static let dictate = Combo(keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(controlKey | optionKey), display: "⌃⌥D")
        static let escape = Combo(keyCode: UInt32(kVK_Escape), modifiers: 0, display: "esc")
    }

    let combo: Combo
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private let hotKeyID: UInt32
    private static var nextID: UInt32 = 1
    private static var registry: [UInt32: GlobalHotKey] = [:]
    private static var handler: EventHandlerRef?

    init(_ combo: Combo) {
        self.combo = combo
        hotKeyID = Self.nextID
        Self.nextID += 1
    }

    var isRegistered: Bool { hotKeyRef != nil }

    @discardableResult
    func register() -> Bool {
        guard hotKeyRef == nil else { return true }
        Self.installHandler()
        let id = EventHotKeyID(signature: OSType(0x4445_534B), id: hotKeyID) // 'DESK'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        hotKeyRef = ref
        Self.registry[hotKeyID] = self
        return true
    }

    func unregister() {
        guard let hotKeyRef else { return }
        UnregisterEventHotKey(hotKeyRef)
        self.hotKeyRef = nil
        Self.registry[hotKeyID] = nil
    }

    private static func installHandler() {
        guard handler == nil else { return }
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetApplicationEventTarget(), hotKeyCallback, types.count, &types, nil, &handler)
    }

    fileprivate static func dispatch(id: UInt32, pressed: Bool) {
        guard let key = registry[id] else { return }
        if pressed { key.onPress?() } else { key.onRelease?() }
    }
}

/// Carbon delivers hot-key events on the main thread.
private func hotKeyCallback(_ next: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }
    var id = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
    guard status == noErr else { return status }
    let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
    let keyID = id.id
    MainActor.assumeIsolated { GlobalHotKey.dispatch(id: keyID, pressed: pressed) }
    return noErr
}
