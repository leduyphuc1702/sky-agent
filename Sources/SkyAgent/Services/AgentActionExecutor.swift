import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import QuartzCore

enum AgentActionError: LocalizedError {
    case missingCoordinate
    case missingText
    case invalidKey(String)
    case eventCreationFailed

    var errorDescription: String? {
        switch self {
        case .missingCoordinate:
            return "The action is missing x/y coordinates."
        case .missingText:
            return "The type action is missing text."
        case .invalidKey(let key):
            return "Unknown key: \(key)"
        case .eventCreationFailed:
            return "Could not create a system input event."
        }
    }
}

struct AgentActionOutcome: Sendable {
    var interrupted: Bool = false
    var detail: String
    /// The action was performed through the Accessibility fast path
    /// (`AXPress` / `AXValue`) instead of synthetic input events.
    var axFastPath: Bool = false
    /// Accessibility tree digest changed after the action (local verification).
    var stateChanged: Bool?
    /// Label/role of the Accessibility element used, when available.
    var axElement: String?
}

/// Executes model tool calls with Quartz events, driving the visible agent
/// cursor overlay. Every synthetic event is tagged with a magic user data
/// value so the user-activity tap ignores it.
@MainActor
final class AgentActionExecutor {
    private let cursor: AgentCursorController
    private let accessibility = AccessibilityService.shared
    private let source = CGEventSource(stateID: .hidSystemState)
    private var leftButtonDown = false
    private var rightButtonDown = false
    /// Editable element anchored by the most recent mouse click, so a batched
    /// key/type action lands in the clicked field even while app focus lags.
    private var clickFocus: (element: AXUIElement, pid: pid_t, at: Date)?
    /// Set after a shortcut that may move keyboard focus or open a field; the
    /// next `type` waits briefly for the field to appear before typing.
    private var pendingFocusWait = false

    init(cursor: AgentCursorController) {
        self.cursor = cursor
    }

    func perform(
        _ call: AgentToolCall,
        mapping: CoordinateMapping,
        isInterrupted: @escaping () -> Bool,
        fastBatch: Bool = false
    ) async throws -> AgentActionOutcome {
        func interrupted() -> Bool {
            isInterrupted() || Task.isCancelled
        }

        switch call.action {
        case .done:
            return AgentActionOutcome(detail: call.summary ?? "Done")

        case .wait:
            ensureCursorShown()
            let seconds = min(max(call.seconds ?? 0.5, 0.1), 5.0)
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if interrupted() { return AgentActionOutcome(interrupted: true, detail: "Interrupted while waiting") }
                try? await Task.sleep(for: .milliseconds(80))
            }
            return AgentActionOutcome(detail: "Waited \(String(format: "%.1f", seconds))s")

        case .click, .doubleClick, .rightClick:
            let target = try point(x: call.x, y: call.y, mapping: mapping)
            let modifiers = try parseModifiers(call.modifiers ?? [])
            clickFocus = nil
            pendingFocusWait = false
            ensureCursorShown()
            let glide = fastBatch ? 0.10 : 0.34
            guard await moveCursor(to: target, duration: glide, isInterrupted: isInterrupted) else {
                return AgentActionOutcome(interrupted: true, detail: "Interrupted while moving")
            }
            cursor.pulse(at: target)
            let before = fastBatch ? nil : currentDigest()

            // Local Accessibility fast path for single left clicks on controls
            // in the frontmost app: press the hit-tested element directly and
            // verify via the AX state digest. Modified clicks (cmd/shift/option)
            // always use real mouse events because modifiers change meaning.
            if call.action == .click,
               modifiers.isEmpty,
               accessibility.isTrusted,
               let front = accessibility.frontmostPID,
               front != accessibility.ownPID,
               let hit = accessibility.actionableElement(at: target),
               hit.info.pid == front,
               hit.info.pid != accessibility.ownPID,
               accessibility.press(hit.element) {
                let changed: Bool?
                if fastBatch {
                    try? await Task.sleep(for: .milliseconds(12))
                    changed = nil
                } else {
                    changed = await settleAndCompare(before: before)
                }
                let elementLabel = hit.info.label.isEmpty ? hit.info.role : hit.info.label
                return AgentActionOutcome(
                    detail: "Click at (\(Int(target.x)), \(Int(target.y))) (AX: \(elementLabel))",
                    axFastPath: true,
                    stateChanged: changed,
                    axElement: elementLabel
                )
            }

            let heldFlags = pressModifiers(modifiers)
            defer { releaseModifiers(modifiers, from: heldFlags) }

            // Anchor the editable element under the pointer before the click so
            // an immediately following type/key action is synchronized.
            if call.action != .rightClick,
               accessibility.isTrusted,
               let editable = accessibility.editableElement(at: target),
               editable.info.pid != accessibility.ownPID {
                clickFocus = (editable.element, editable.info.pid, Date())
            }
            switch call.action {
            case .doubleClick:
                postMouse(.leftMouseDown, at: target, button: .left, clickState: 1, flags: heldFlags)
                postMouse(.leftMouseUp, at: target, button: .left, clickState: 1, flags: heldFlags)
                try? await Task.sleep(for: .milliseconds(70))
                if interrupted() {
                    return AgentActionOutcome(interrupted: true, detail: "Interrupted before double click")
                }
                postMouse(.leftMouseDown, at: target, button: .left, clickState: 2, flags: heldFlags)
                postMouse(.leftMouseUp, at: target, button: .left, clickState: 2, flags: heldFlags)
            case .rightClick:
                postMouse(.rightMouseDown, at: target, button: .right, flags: heldFlags)
                try? await Task.sleep(for: .milliseconds(45))
                postMouse(.rightMouseUp, at: target, button: .right, flags: heldFlags)
            default:
                postMouse(.leftMouseDown, at: target, button: .left, flags: heldFlags)
                try? await Task.sleep(for: .milliseconds(45))
                postMouse(.leftMouseUp, at: target, button: .left, flags: heldFlags)
            }
            let label: String = switch call.action {
            case .doubleClick: "Double-click"
            case .rightClick: "Right-click"
            default: "Click"
            }
            let suffix = modifierSuffix(modifiers)
            let changed: Bool?
            if fastBatch {
                try? await Task.sleep(for: .milliseconds(35))
                changed = nil
            } else {
                changed = await settleAndCompare(before: before)
            }
            return AgentActionOutcome(
                detail: "\(label)\(suffix) at (\(Int(target.x)), \(Int(target.y)))",
                stateChanged: changed
            )

        case .move:
            let target = try point(x: call.x, y: call.y, mapping: mapping)
            ensureCursorShown()
            guard await moveCursor(to: target, duration: 0.34, isInterrupted: isInterrupted) else {
                return AgentActionOutcome(interrupted: true, detail: "Interrupted while moving")
            }
            return AgentActionOutcome(detail: "Moved pointer to (\(Int(target.x)), \(Int(target.y)))")

        case .drag:
            let start = try point(x: call.x, y: call.y, mapping: mapping)
            let end = try point(x: call.x2, y: call.y2, mapping: mapping)
            let modifiers = try parseModifiers(call.modifiers ?? [])
            clickFocus = nil
            pendingFocusWait = false
            ensureCursorShown()
            guard await moveCursor(to: start, duration: 0.32, isInterrupted: isInterrupted) else {
                return AgentActionOutcome(interrupted: true, detail: "Interrupted while moving to drag start")
            }
            let heldFlags = pressModifiers(modifiers)
            postMouse(.leftMouseDown, at: start, button: .left, flags: heldFlags)
            leftButtonDown = true
            // Let the target register the pressed state before the first drag
            // delta, matching the pacing of a physical drag.
            try? await Task.sleep(for: .milliseconds(30))
            if interrupted() {
                postMouse(.leftMouseUp, at: start, button: .left, flags: heldFlags)
                leftButtonDown = false
                releaseModifiers(modifiers, from: heldFlags)
                return AgentActionOutcome(interrupted: true, detail: "Interrupted during drag")
            }
            let duration = min(max(call.seconds ?? 0.55, 0.25), 2.5)
            let moved = await cursor.move(to: end, duration: duration, isInterrupted: interrupted) { [weak self] point in
                self?.postMouse(.leftMouseDragged, at: point, button: .left, flags: heldFlags)
            }
            let endPoint = cursor.position
            if moved {
                // Hold briefly over the drop target before releasing so apps
                // can process the final drag delta and show the drop state.
                try? await Task.sleep(for: .milliseconds(35))
            }
            postMouse(.leftMouseUp, at: endPoint, button: .left, flags: heldFlags)
            leftButtonDown = false
            releaseModifiers(modifiers, from: heldFlags)
            if !moved {
                return AgentActionOutcome(interrupted: true, detail: "Interrupted during drag")
            }
            return AgentActionOutcome(detail: "Dragged from (\(Int(start.x)), \(Int(start.y))) to (\(Int(end.x)), \(Int(end.y)))")

        case .hold:
            let target = try point(x: call.x, y: call.y, mapping: mapping)
            ensureCursorShown()
            guard await moveCursor(to: target, duration: 0.28, isInterrupted: isInterrupted) else {
                return AgentActionOutcome(interrupted: true, detail: "Interrupted while moving to hold")
            }
            cursor.pulse(at: target)
            let seconds = min(max(call.seconds ?? 0.8, 0.1), 5.0)
            let before = currentDigest()
            postMouse(.leftMouseDown, at: target, button: .left)
            leftButtonDown = true
            let deadline = Date().addingTimeInterval(seconds)
            var cancelled = false
            while Date() < deadline {
                if interrupted() { cancelled = true; break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            postMouse(.leftMouseUp, at: target, button: .left)
            leftButtonDown = false
            if cancelled {
                return AgentActionOutcome(interrupted: true, detail: "Interrupted while holding mouse")
            }
            let changed = await settleAndCompare(before: before)
            return AgentActionOutcome(
                detail: "Held left mouse at (\(Int(target.x)), \(Int(target.y))) for \(String(format: "%.1f", seconds))s",
                stateChanged: changed
            )

        case .scroll:
            let target = try point(x: call.x, y: call.y, mapping: mapping)
            ensureCursorShown()
            guard await moveCursor(to: target, duration: 0.28, isInterrupted: isInterrupted) else {
                return AgentActionOutcome(interrupted: true, detail: "Interrupted while moving to scroll")
            }
            cursor.pulse(at: target)
            // Tool semantics: positive dy scrolls down (reveals content below).
            // Emit fine-grained eased pixel deltas at display rate (~60 Hz)
            // instead of coarse 80 px jumps so the page glides like a trackpad.
            var dy = call.dy ?? 0
            if abs(dy) < 1 { dy = dy >= 0 ? 80 : -80 }
            let distance = abs(dy)
            let duration = min(max(distance / 1100.0, 0.22), 1.8)
            let started = CACurrentMediaTime()
            var sent = 0.0
            while true {
                if interrupted() { return AgentActionOutcome(interrupted: true, detail: "Interrupted while scrolling") }
                let elapsed = CACurrentMediaTime() - started
                let t = min(1, max(0, elapsed / duration))
                let eased = 1 - pow(1 - t, 3)
                var step = (dy * eased - sent).rounded()
                if t >= 1 { step = dy - sent }
                if abs(step) >= 1 {
                    postScroll(pixelDeltaY: -step)
                    sent += step
                }
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(16))
            }
            return AgentActionOutcome(detail: "Scrolled \(Int(dy)) px at (\(Int(target.x)), \(Int(target.y)))")

        case .type:
            guard let text = call.text, !text.isEmpty else { throw AgentActionError.missingText }
            ensureCursorShown()
            let before = fastBatch ? nil : currentDigest()

            // Resolve the text target. A recent click anchors its editable
            // element (and is focused through AX); otherwise use the system
            // focus, waiting briefly after a shortcut/click if focus is still
            // moving (e.g. Spotlight opening after cmd+space).
            var target = accessibility.focusedEditableElement()
            if let anchor = clickFocus {
                let fresh = Date().timeIntervalSince(anchor.at) < 3.0
                if fresh,
                   anchor.pid == accessibility.frontmostPID,
                   AccessibilityService.editableRoles.contains(accessibility.info(of: anchor.element).role) {
                    let anchorInfo = accessibility.info(of: anchor.element)
                    if let focused = target, accessibility.isSameElement(focused.element, anchor.element) {
                        target = (anchor.element, anchorInfo)
                    } else if accessibility.focus(anchor.element) {
                        target = (anchor.element, anchorInfo)
                    }
                }
                clickFocus = nil
            } else if target == nil && pendingFocusWait {
                for _ in 0..<20 {
                    if interrupted() {
                        return AgentActionOutcome(interrupted: true, detail: "Interrupted while waiting for text focus")
                    }
                    try? await Task.sleep(for: .milliseconds(12))
                    target = accessibility.focusedEditableElement()
                    if target != nil { break }
                }
            }
            pendingFocusWait = false

            // Local Accessibility fast path: append directly to the focused
            // text field/area when it exposes a settable AXValue.
            if accessibility.isTrusted,
               let front = accessibility.frontmostPID,
               front != accessibility.ownPID,
               let focused = target,
               focused.info.pid == front,
               focused.info.pid != accessibility.ownPID,
               accessibility.isValueSettable(focused.element) {
                let existing = accessibility.valueString(of: focused.element) ?? ""
                let existingLength = (existing as NSString).length
                if existingLength < 20_000 {
                    // Respect the current selection/caret: replace the selected
                    // range (or insert at the caret) when AX exposes it, else
                    // only use AX for an empty field.
                    var updated: String?
                    var newCursor: Int?
                    if existing.isEmpty {
                        updated = text
                    } else if let selection = accessibility.selectedTextRange(of: focused.element),
                              selection.location <= existingLength,
                              selection.location + selection.length <= existingLength {
                        updated = (existing as NSString).replacingCharacters(in: selection, with: text)
                        newCursor = selection.location + (text as NSString).length
                    }
                    if let updated,
                       accessibility.setValue(updated, on: focused.element),
                       accessibility.valueString(of: focused.element) == updated {
                        if let newCursor {
                            accessibility.setSelectedTextRange(NSRange(location: newCursor, length: 0), on: focused.element)
                        }
                        let changed: Bool?
                        if fastBatch {
                            try? await Task.sleep(for: .milliseconds(12))
                            changed = nil
                        } else {
                            changed = await settleAndCompare(before: before)
                        }
                        let elementLabel = focused.info.label.isEmpty ? focused.info.role : focused.info.label
                        return AgentActionOutcome(
                            detail: "Typed \(text.count) characters (AX into \(elementLabel))",
                            axFastPath: true,
                            stateChanged: changed,
                            axElement: elementLabel
                        )
                    }
                }
            }

            var typed = 0
            for character in text {
                if interrupted() {
                    return AgentActionOutcome(interrupted: true, detail: "Interrupted after typing \(typed) characters")
                }
                if character == "\n" || character == "\r" {
                    postKey(code: Self.keyCode("return")!, flags: [])
                } else {
                    postUnicodeCharacter(character)
                }
                typed += 1
                try? await Task.sleep(for: .milliseconds(6))
            }
            let changed: Bool?
            if fastBatch {
                try? await Task.sleep(for: .milliseconds(30))
                changed = nil
            } else {
                changed = await settleAndCompare(before: before)
            }
            return AgentActionOutcome(detail: "Typed \(typed) characters", stateChanged: changed)

        case .key:
            guard let rawKeys = call.keys, !rawKeys.isEmpty else {
                throw AgentActionError.invalidKey("(empty)")
            }
            ensureCursorShown()
            let tokens = rawKeys
                .flatMap { $0.split(whereSeparator: { $0 == "+" }).map { String($0).lowercased() } }
                .filter { !$0.isEmpty }
            let parsed = try parseShortcut(tokens)
            if let anchor = clickFocus,
               anchor.pid == accessibility.frontmostPID,
               Date().timeIntervalSince(anchor.at) < 3.0 {
                if !(accessibility.focusedEditableElement().map { accessibility.isSameElement($0.element, anchor.element) } ?? false) {
                    accessibility.focus(anchor.element)
                }
            }
            clickFocus = nil
            pendingFocusWait = true
            let before = fastBatch ? nil : currentDigest()
            postShortcut(modifiers: parsed.modifiers, keyCode: parsed.keyCode)
            let changed: Bool?
            if fastBatch {
                try? await Task.sleep(for: .milliseconds(12))
                changed = nil
            } else {
                changed = await settleAndCompare(before: before)
            }
            return AgentActionOutcome(detail: "Pressed \(parsed.label)", stateChanged: changed)
        }
    }

    func releaseAllButtons() {
        clickFocus = nil
        pendingFocusWait = false
        let location = CGEvent(source: nil)?.location ?? cursor.position
        if leftButtonDown {
            postMouse(.leftMouseUp, at: location, button: .left)
            leftButtonDown = false
        }
        if rightButtonDown {
            postMouse(.rightMouseUp, at: location, button: .right)
            rightButtonDown = false
        }
    }

    // MARK: Cursor helpers

    private func ensureCursorShown() {
        if !cursor.isVisible {
            let origin = CGEvent(source: nil)?.location ?? CGPoint(x: 200, y: 200)
            cursor.show(at: origin)
        }
        cursor.hideSystemCursor()
    }

    private func moveCursor(
        to target: CGPoint,
        duration: TimeInterval,
        isInterrupted: @escaping () -> Bool
    ) async -> Bool {
        await cursor.move(to: target, duration: duration, isInterrupted: isInterrupted) { [weak self] point in
            self?.postMouse(.mouseMoved, at: point, button: .left)
        }
    }

    private func point(x: Double?, y: Double?, mapping: CoordinateMapping) throws -> CGPoint {
        guard let x, let y else { throw AgentActionError.missingCoordinate }
        let mapped = mapping.screenPoint(x: x, y: y)
        return CoordinateMapping.clamp(mapped, to: mapping.screenBounds)
    }

    // MARK: Accessibility verification

    private func currentDigest() -> String? {
        guard accessibility.isTrusted else { return nil }
        return accessibility.stateDigest()
    }

    /// Give the frontmost app a moment to update, then compare the AX state
    /// digest captured before the action. Returns nil when no digest is
    /// available (untrusted AX, no frontmost foreign window, etc.).
    private func settleAndCompare(before: String?) async -> Bool? {
        guard let before else { return nil }
        try? await Task.sleep(for: .milliseconds(75))
        guard let after = accessibility.stateDigest() else { return nil }
        return before != after
    }

    // MARK: Raw event posting

    private func tag(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: UserActivityMonitor.syntheticMagic)
    }

    private func postMouse(
        _ type: CGEventType,
        at point: CGPoint,
        button: CGMouseButton,
        clickState: Int = 1,
        flags: CGEventFlags = []
    ) {
        guard let event = CGEvent(
            mouseEventSource: source,
            mouseType: type,
            mouseCursorPosition: point,
            mouseButton: button
        ) else { return }
        event.flags = flags
        event.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        tag(event)
        event.post(tap: .cghidEventTap)
    }

    private func postScroll(pixelDeltaY: Double) {
        guard let event = CGEvent(
            scrollWheelEvent2Source: source,
            units: .pixel,
            wheelCount: 1,
            wheel1: Int32(pixelDeltaY.rounded()),
            wheel2: 0,
            wheel3: 0
        ) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        tag(event)
        event.post(tap: .cghidEventTap)
    }

    private func postKey(code: CGKeyCode, flags: CGEventFlags) {
        if let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true) {
            down.flags = flags
            tag(down)
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) {
            up.flags = flags
            tag(up)
            up.post(tap: .cghidEventTap)
        }
    }

    private func postUnicodeCharacter(_ character: Character) {
        var utf16 = Array(String(character).utf16)
        if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true) {
            down.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
            tag(down)
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
            up.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
            tag(up)
            up.post(tap: .cghidEventTap)
        }
    }

    private typealias KeyModifier = (code: CGKeyCode, flag: CGEventFlags, symbol: String)

    private struct ParsedShortcut {
        var modifiers: [KeyModifier]
        var keyCode: CGKeyCode
        var label: String
    }

    private func modifier(for token: String) -> KeyModifier? {
        switch token {
        case "cmd", "command", "meta", "super", "⌘":
            return (55, .maskCommand, "⌘")
        case "shift", "⇧":
            return (56, .maskShift, "⇧")
        case "option", "alt", "opt", "⌥":
            return (58, .maskAlternate, "⌥")
        case "ctrl", "control", "⌃":
            return (59, .maskControl, "⌃")
        default:
            return nil
        }
    }

    private func parseModifiers(_ raw: [String]) throws -> [KeyModifier] {
        var result: [KeyModifier] = []
        for item in raw {
            let parts = item
                .split(whereSeparator: { $0 == "+" })
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            guard !parts.isEmpty else { continue }
            for part in parts {
                if part == "fn" { continue }
                guard let mod = modifier(for: part) else {
                    throw AgentActionError.invalidKey(item)
                }
                if !result.contains(where: { $0.flag == mod.flag }) {
                    result.append(mod)
                }
            }
        }
        return result
    }

    private func pressModifiers(_ modifiers: [KeyModifier]) -> CGEventFlags {
        var runningFlags: CGEventFlags = []
        for modifier in modifiers {
            runningFlags.insert(modifier.flag)
            postFlagsChanged(code: modifier.code, flags: runningFlags, keyDown: true)
            usleep(8_000)
        }
        return runningFlags
    }

    private func releaseModifiers(_ modifiers: [KeyModifier], from flags: CGEventFlags) {
        var runningFlags = flags
        for modifier in modifiers.reversed() {
            runningFlags.remove(modifier.flag)
            postFlagsChanged(code: modifier.code, flags: runningFlags, keyDown: false)
            usleep(8_000)
        }
    }

    private func modifierSuffix(_ modifiers: [KeyModifier]) -> String {
        guard !modifiers.isEmpty else { return "" }
        return " with " + modifiers.map(\.symbol).joined()
    }

    private func parseShortcut(_ tokens: [String]) throws -> ParsedShortcut {
        var modifiers: [KeyModifier] = []
        var keyToken: String?
        for token in tokens {
            if token == "fn" { continue }
            if let mod = modifier(for: token) {
                if !modifiers.contains(where: { $0.flag == mod.flag }) {
                    modifiers.append(mod)
                }
            } else if keyToken == nil {
                keyToken = token
            } else {
                throw AgentActionError.invalidKey(tokens.joined(separator: "+"))
            }
        }
        guard let keyToken, let keyCode = Self.keyCode(keyToken) else {
            throw AgentActionError.invalidKey(tokens.joined(separator: " "))
        }
        let label = modifiers.map(\.symbol).joined() + Self.keyLabel(keyToken, keyCode: keyCode)
        return ParsedShortcut(modifiers: modifiers, keyCode: keyCode, label: label)
    }

    private func postShortcut(modifiers: [KeyModifier], keyCode: CGKeyCode) {
        let flags = pressModifiers(modifiers)
        postKey(code: keyCode, flags: flags)
        releaseModifiers(modifiers, from: flags)
    }

    private func postFlagsChanged(code: CGKeyCode, flags: CGEventFlags, keyDown: Bool) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: keyDown) else { return }
        event.type = .flagsChanged
        event.flags = flags
        tag(event)
        event.post(tap: .cghidEventTap)
    }

    // MARK: Key codes

    private static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
        ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "delete": 51, "backspace": 51, "back_space": 51, "⌫": 51,
        "escape": 53, "esc": 53, "⎋": 53,
        "spacebar": 49, "␣": 49, "↩": 36, "⇥": 48, "⌦": 117,
        "pgup": 116, "pgdn": 121, "↑": 126, "↓": 125, "←": 123, "→": 124,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        "home": 115, "pageup": 116, "page_up": 116, "forwarddelete": 117, "delete_forward": 117,
        "end": 119, "pagedown": 121, "page_down": 121,
        "left": 123, "arrowleft": 123, "right": 124, "arrowright": 124,
        "down": 125, "arrowdown": 125, "up": 126, "arrowup": 126
    ]

    private static func keyCode(_ token: String) -> CGKeyCode? {
        keyCodes[token.lowercased()]
    }

    private static func keyLabel(_ token: String, keyCode: CGKeyCode) -> String {
        switch keyCode {
        case 36: return "Return"
        case 48: return "Tab"
        case 49: return "Space"
        case 51: return "Delete"
        case 53: return "Escape"
        case 115: return "Home"
        case 116: return "Page Up"
        case 117: return "Forward Delete"
        case 119: return "End"
        case 121: return "Page Down"
        case 123: return "Left"
        case 124: return "Right"
        case 125: return "Down"
        case 126: return "Up"
        default:
            if token.count == 1 { return token.uppercased() }
            return token.capitalized
        }
    }
}
