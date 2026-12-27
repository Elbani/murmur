import Carbon.HIToolbox

/// System-wide shortcut. Needs no permission, and the keystroke never reaches the front app.
final class HotKey {
    private static var active: [UInt32: HotKey] = [:]
    private static var nextID: UInt32 = 1
    private static var handlerInstalled = false

    private var ref: EventHotKeyRef?
    private let id: UInt32
    private let onPress: () -> Void
    private let onRelease: () -> Void

    init?(key: Int, modifiers: Int, onPress: @escaping () -> Void, onRelease: @escaping () -> Void = {}) {
        Self.installHandler()
        id = Self.nextID
        Self.nextID += 1
        self.onPress = onPress
        self.onRelease = onRelease
        let hotKeyID = EventHotKeyID(signature: 0x4D524D52, id: id)
        guard RegisterEventHotKey(UInt32(key), UInt32(modifiers), hotKeyID,
                                  GetApplicationEventTarget(), 0, &ref) == noErr else { return nil }
        Self.active[id] = self
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        Self.active[id] = nil
    }

    private static func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard let hotKey = HotKey.active[id.id] else { return OSStatus(eventNotHandledErr) }
            GetEventKind(event) == UInt32(kEventHotKeyPressed) ? hotKey.onPress() : hotKey.onRelease()
            return noErr
        }, types.count, &types, nil, nil)
    }
}
