import Carbon.HIToolbox
import Foundation

/// Carbon global hotkeys: launcher (⌥Space) and stop (⌘⇧.) plus Escape handling.
final class GlobalHotKeyCenter {
    private var handlers: [UInt32: () -> Void] = [:]
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var eventHandler: EventHandlerRef?

    init() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, eventRef, userData in
                guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr else { return status }
                let center = Unmanaged<GlobalHotKeyCenter>.fromOpaque(userData).takeUnretainedValue()
                let action = center.handlers[hotKeyID.id]
                DispatchQueue.main.async {
                    action?()
                }
                return noErr
            },
            1,
            &eventType,
            selfPointer,
            &eventHandler
        )
    }

    deinit {
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        if let eventHandler {
            RemoveEventHandler(eventHandler)
        }
    }

    @discardableResult
    func register(id: UInt32, keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) -> Bool {
        if let existing = hotKeyRefs.removeValue(forKey: id) {
            UnregisterEventHotKey(existing)
        }
        handlers[id] = action
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x534B5941), id: id) // 'SKYA'
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            hotKeyRefs[id] = ref
            return true
        }
        return false
    }

    enum HotKey {
        static let launcherID: UInt32 = 1
        static let stopID: UInt32 = 2

        static let stopKeyCode = UInt32(kVK_ANSI_Period)
        static let stopModifiers = UInt32(cmdKey | shiftKey)
    }
}

/// Choices for the global "open SkyAgent" shortcut. The label is what is
/// stored in `skydive.shortcut`.
struct LauncherShortcut: Identifiable, Equatable {
    let label: String
    let keycaps: [String]
    let keyCode: UInt32
    let modifiers: UInt32

    var id: String { label }

    static let presets: [LauncherShortcut] = [
        .init(label: "⌥Space", keycaps: ["⌥", "Space"], keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)),
        .init(label: "⌃Space", keycaps: ["⌃", "Space"], keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey)),
        .init(label: "⌥⌘Space", keycaps: ["⌥", "⌘", "Space"], keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey | cmdKey)),
        .init(label: "⌃⌥Space", keycaps: ["⌃", "⌥", "Space"], keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey)),
        .init(label: "⇧⌘Space", keycaps: ["⇧", "⌘", "Space"], keyCode: UInt32(kVK_Space), modifiers: UInt32(shiftKey | cmdKey)),
        .init(label: "⌥⌘K", keycaps: ["⌥", "⌘", "K"], keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(optionKey | cmdKey))
    ]

    static let `default` = presets[0]

    static func named(_ label: String?) -> LauncherShortcut {
        presets.first { $0.label == label } ?? .default
    }
}
