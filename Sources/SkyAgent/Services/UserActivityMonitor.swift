import AppKit
import CoreGraphics
import CoreFoundation

/// Observes physical mouse and keyboard activity system-wide (listen-only
/// CGEventTap). Synthetic events posted by the agent carry `syntheticMagic`
/// in `eventSourceUserData` and are ignored, as are clicks inside SkyAgent's
/// own composer panel.
@MainActor
final class UserActivityMonitor {
    static let syntheticMagic: Int64 = 0x534B5941 // 'SKYA'

    /// Called on every qualifying physical input event (mouse move past a
    /// threshold, click, drag, scroll, key down, modifier change).
    var onActivity: (() -> Void)?
    /// Called for semantic events that should be logged and summarized for
    /// the model when it resumes.
    var onEvent: ((UserInputEvent) -> Void)?
    /// Composer/platter frame in top-left screen coordinates. Pointer events
    /// inside these rects are UI clicks on SkyAgent itself and are ignored.
    var ignoredRectsProvider: (() -> [CGRect])?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private(set) var isRunning = false

    /// What raised the latest `onActivity` (event type, source pid), for logs.
    private(set) var lastTrigger = ""

    private var lastPointerLocation: CGPoint = .zero
    private var dragStart: CGPoint?
    private var clickCount = 1
    private var lastScrollLogTime: TimeInterval = 0

    func start() {
        guard !isRunning else { return }
        var mask: CGEventMask = 0
        let types: [CGEventType] = [
            .mouseMoved,
            .leftMouseDown,
            .leftMouseUp,
            .leftMouseDragged,
            .rightMouseDown,
            .rightMouseUp,
            .otherMouseDown,
            .scrollWheel,
            .keyDown,
            .flagsChanged
        ]
        for type in types {
            mask |= CGEventMask(1) << CGEventMask(type.rawValue)
        }

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: skyUserEventTapCallback,
            userInfo: refcon
        ) else {
            isRunning = false
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        isRunning = true
        if let current = CGEvent(source: nil)?.location {
            lastPointerLocation = current
        }
    }

    func stop() {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        isRunning = false
    }

    /// If the tap could not be created earlier (before Accessibility was
    /// granted), try again. Safe to call repeatedly.
    func retryStartIfNeeded() {
        if !isRunning { start() }
    }

    fileprivate func handleTapEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            return
        }

        let magic = event.getIntegerValueField(.eventSourceUserData)
        if magic == Self.syntheticMagic { return }

        let sourcePID = event.getIntegerValueField(.eventSourceUnixProcessID)
        if sourcePID != 0 && sourcePID == Int64(getpid()) { return }

        // Physical hardware keyboard events carry pid 0. Input methods (e.g.
        // a Vietnamese IME) re-post key events from their own helper process
        // in response to synthetic Unicode typing; ignore those injected
        // keyboard events so the agent's own typing is not treated as user
        // input. Mouse events from automation tools are still observed.
        if (type == .keyDown || type == .flagsChanged), sourcePID != 0 {
            return
        }

        let point = event.location
        lastTrigger = "event \(type.rawValue) from pid \(sourcePID) at (\(Int(point.x)), \(Int(point.y)))"

        if type != .keyDown && type != .flagsChanged {
            let ignored = ignoredRectsProvider?() ?? []
            if ignored.contains(where: { $0.contains(point) }) {
                return
            }
        }

        switch type {
        case .mouseMoved:
            let dx = point.x - lastPointerLocation.x
            let dy = point.y - lastPointerLocation.y
            if dx * dx + dy * dy > 9 {
                lastPointerLocation = point
                onActivity?()
            }

        case .leftMouseDown:
            lastPointerLocation = point
            dragStart = point
            let state = Int(event.getIntegerValueField(.mouseEventClickState))
            clickCount = max(1, state)
            onActivity?()

        case .leftMouseDragged:
            lastPointerLocation = point
            onActivity?()

        case .leftMouseUp:
            lastPointerLocation = point
            if let start = dragStart {
                let distance = hypot(point.x - start.x, point.y - start.y)
                if distance >= 5 {
                    onEvent?(UserInputEvent(kind: .drag(start: start, end: point), location: point))
                } else {
                    onEvent?(UserInputEvent(kind: .leftClick(count: min(clickCount, 2)), location: point))
                }
            }
            dragStart = nil
            onActivity?()

        case .rightMouseDown:
            lastPointerLocation = point
            onEvent?(UserInputEvent(kind: .rightClick, location: point))
            onActivity?()

        case .rightMouseUp:
            lastPointerLocation = point
            onActivity?()

        case .otherMouseDown:
            lastPointerLocation = point
            onEvent?(UserInputEvent(kind: .leftClick(count: 1), location: point))
            onActivity?()

        case .scrollWheel:
            lastPointerLocation = point
            let pointDelta = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
            let fixedDelta = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            let delta = pointDelta != 0 ? pointDelta : fixedDelta
            let now = Date().timeIntervalSinceReferenceDate
            if abs(delta) > 0.01, now - lastScrollLogTime > 0.12 {
                lastScrollLogTime = now
                onEvent?(UserInputEvent(kind: .scroll(dy: delta), location: point))
            }
            onActivity?()

        case .keyDown:
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if !isRepeat {
                let nsEvent = NSEvent(cgEvent: event)
                let flags = nsEvent?.modifierFlags ?? []
                let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                if flags.contains(.command) || flags.contains(.control) || flags.contains(.option) {
                    let combo = Self.describeShortcut(flags: flags, keyCode: keyCode, characters: nsEvent?.charactersIgnoringModifiers ?? "")
                    onEvent?(UserInputEvent(kind: .keyCombo(combo), location: point))
                } else {
                    onEvent?(UserInputEvent(kind: .typing(count: 1), location: point))
                }
            }
            onActivity?()

        case .flagsChanged:
            onActivity?()

        default:
            break
        }
    }

    // MARK: Key descriptions

    private static let specialKeyNames: [UInt16: String] = [
        36: "Return",
        48: "Tab",
        49: "Space",
        51: "Delete",
        53: "Escape",
        115: "Home",
        116: "Page Up",
        117: "Forward Delete",
        119: "End",
        121: "Page Down",
        123: "Left",
        124: "Right",
        125: "Down",
        126: "Up"
    ]

    static func describeShortcut(flags: NSEvent.ModifierFlags, keyCode: UInt16, characters: String) -> String {
        var text = ""
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }

        if let special = specialKeyNames[keyCode] {
            text += special
        } else {
            let trimmed = characters.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                text += trimmed.uppercased()
            } else {
                text += "Key \(keyCode)"
            }
        }
        return text
    }
}

private func skyUserEventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let monitor = Unmanaged<UserActivityMonitor>.fromOpaque(refcon).takeUnretainedValue()
    MainActor.assumeIsolated {
        monitor.handleTapEvent(type: type, event: event)
    }
    return Unmanaged.passUnretained(event)
}
