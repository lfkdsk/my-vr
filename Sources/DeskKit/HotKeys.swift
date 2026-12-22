import Carbon.HIToolbox
import Foundation

/// System-wide shortcuts. Carbon hot keys need no permission and swallow only the exact combination.
@MainActor final class HotKeys {
    private static var shared: HotKeys?
    private var refs: [EventHotKeyRef] = []
    private var actions: [UInt32: () -> Void] = [:]
    private var handler: EventHandlerRef?
    /// Shortcuts another app already owns.
    private(set) var failed: [String] = []

    init() {
        HotKeys.shared = self
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            MainActor.assumeIsolated { HotKeys.shared?.actions[id.id]?() }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    /// Control-Option-Command plus `key`.
    func add(_ key: Int, _ name: String, _ action: @escaping () -> Void) {
        let id = UInt32(actions.count + 1)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(key), UInt32(controlKey | optionKey | cmdKey), EventHotKeyID(signature: 0x4445534b, id: id),
                                         GetEventDispatcherTarget(), 0, &ref)
        actions[id] = action
        if status == noErr, let ref { refs.append(ref) } else { failed.append(name) }
    }

    func removeAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []; actions = [:]
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        HotKeys.shared = nil
    }
}
