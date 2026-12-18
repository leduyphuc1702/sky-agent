import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ImageIO

/// Executes generic computer actions against one target window. All software
/// is driven like a human would: window screenshot + mouse/keyboard. Background
/// AXPress/AX scroll is used when the OS exposes a standard accessibility
/// action; background arrow-key scrolling is used only on safe, focused web
/// content with visual verification; otherwise the action briefly focuses its
/// window under the InputArbiter.
@MainActor
final class SwarmWindowExecutor {
    let target: DesktopWindow
    let agentID: String
    private let context = WindowContextService.shared
    private let a11y = AccessibilityService.shared
    private let arbiter: InputArbiter
    private let source = CGEventSource(stateID: .hidSystemState)
    private let log: (String) -> Void
    private let cursor: SwarmCursorOverlay
    private var lastPoint: CGPoint
    private var backgroundKeyScrollDisabled = false

    init(target: DesktopWindow, agentID: String, arbiter: InputArbiter, colorIndex: Int = 0, log: @escaping (String) -> Void) {
        self.target = target
        self.agentID = agentID
        self.arbiter = arbiter
        self.log = log
        self.cursor = SwarmCursorOverlay(label: agentID, colorIndex: colorIndex)
        self.lastPoint = CGPoint(x: target.bounds.midX, y: target.bounds.midY)
    }

    func currentAXWindow() -> AXUIElement? {
        context.axWindow(for: target)
    }

    /// Capture only this agent's window. Works while another app is frontmost.
    func capture() async throws -> ScreenCaptureFrame {
        try await ScreenCaptureService().captureWindow(windowID: target.id)
    }

    func outline(mapping: CoordinateMapping) -> String? {
        guard let axWindow = currentAXWindow() else { return nil }
        return context.outline(for: axWindow, mapping: mapping, maxChars: 2000)
    }

    func digest() -> String? {
        guard let axWindow = currentAXWindow() else { return nil }
        return context.digest(for: axWindow)
    }

    // MARK: Action execution

    func perform(_ call: SwarmToolCall, mapping: CoordinateMapping) async throws -> [String: Any] {
        switch call.action {
        case .click, .doubleClick, .rightClick:
            let point = try screenPoint(call, mapping: mapping)
            let modifiers = call.modifiers ?? []
            // Background AX fast path for plain clicks on standard controls.
            if call.action == .click, modifiers.isEmpty,
               let axWindow = currentAXWindow(),
               let hit = context.findElement(in: axWindow, screenPoint: point),
               hit.info.enabled,
               hit.info.actions.contains("AXPress"),
               AccessibilityService.actionableRoles.contains(hit.info.role) {
                let before = context.digest(for: axWindow)
                if a11y.press(hit.element) {
                    lastPoint = point
                    cursor.mark(at: point, action: "click")
                    try? await Task.sleep(for: .milliseconds(45))
                    let after = context.digest(for: axWindow)
                    let label = hit.info.label.isEmpty ? hit.info.role : hit.info.label
                    return [
                        "ok": true,
                        "detail": "\(call.action.rawValue) (\(Int(point.x)), \(Int(point.y))) via background AXPress on \(label)",
                        "ax": true,
                        "state_changed": before != nil && after != nil && before != after
                    ]
                }
            }
            let result = await arbiter.withLock(agent: agentID) {
                let focused = await focusForInput()
                guard focused else {
                    return ["ok": false, "detail": "Could not bring \(target.appName) window to front"]
                }
                lastPoint = point
                cursor.mark(at: point, action: call.action == .doubleClick ? "double-click" : (call.action == .rightClick ? "right-click" : "click"))
                postModifiers(modifiers, down: true)
                defer { postModifiers(modifiers, down: false) }
                let count = call.action == .doubleClick ? 2 : 1
                let button: CGMouseButton = call.action == .rightClick ? .right : .left
                let downType: CGEventType = call.action == .rightClick ? .rightMouseDown : .leftMouseDown
                let upType: CGEventType = call.action == .rightClick ? .rightMouseUp : .leftMouseUp
                for state in 1...count {
                    postMouse(downType, at: point, button: button, clickState: state)
                    usleep(30_000)
                    postMouse(upType, at: point, button: button, clickState: state)
                    if state < count { usleep(60_000) }
                }
                return [
                    "ok": true,
                    "detail": "\(call.action.rawValue) (\(Int(point.x)), \(Int(point.y))) in \(target.appName)",
                    "ax": false
                ]
            }
            try? await Task.sleep(for: .milliseconds(35))
            return result

        case .type:
            guard let text = call.text, !text.isEmpty else {
                throw SwarmToolCallError.invalidArguments("type requires text")
            }
            return await arbiter.withLock(agent: agentID) {
                let focused = await focusForInput()
                guard focused else {
                    return ["ok": false, "detail": "Could not bring \(target.appName) window to front"]
                }
                cursor.mark(at: lastPoint, action: "type")
                if call.replace == true {
                    postKey(code: 0, flags: .maskCommand) // cmd+a selects all
                    usleep(45_000)
                }
                for character in text {
                    postUnicode(character)
                    usleep(8_000)
                }
                usleep(20_000)
                return [
                    "ok": true,
                    "detail": "Typed \(text.count) characters in \(target.appName)",
                    "ax": false
                ]
            }

        case .paste:
            guard let text = call.text, !text.isEmpty else {
                throw SwarmToolCallError.invalidArguments("paste requires text")
            }
            return await arbiter.withLock(agent: agentID) {
                let focused = await focusForInput()
                guard focused else {
                    return ["ok": false, "detail": "Could not bring \(target.appName) window to front"]
                }
                usleep(60_000)
                cursor.mark(at: lastPoint, action: "paste")
                let pasteboard = NSPasteboard.general
                let previous = pasteboard.string(forType: .string)
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
                if call.replace == true, let selectAll = try? Self.parseShortcut(["cmd", "a"]) {
                    postShortcut(selectAll)
                    usleep(45_000)
                }
                if let paste = try? Self.parseShortcut(["cmd", "v"]) {
                    postShortcut(paste)
                }
                // Give the target app time to consume the pasteboard before
                // restoring the user's previous clipboard contents.
                usleep(550_000)
                if let previous {
                    pasteboard.clearContents()
                    pasteboard.setString(previous, forType: .string)
                }
                return [
                    "ok": true,
                    "detail": "Pasted \(text.count) characters in \(target.appName)",
                    "ax": false
                ]
            }

        case .key:
            let tokens = call.keys ?? []
            guard !tokens.isEmpty else {
                throw SwarmToolCallError.invalidArguments("key requires keys")
            }
            let parsed = try Self.parseShortcut(tokens)
            return await arbiter.withLock(agent: agentID) {
                let focused = await focusForInput()
                guard focused else {
                    return ["ok": false, "detail": "Could not bring \(target.appName) window to front"]
                }
                cursor.mark(at: lastPoint, action: "key \(parsed.label)")
                postShortcut(parsed)
                usleep(35_000)
                return ["ok": true, "detail": "Pressed \(parsed.label) in \(target.appName)", "ax": false]
            }

        case .scroll:
            let point = try screenPoint(call, mapping: mapping)
            let dy = call.dy ?? 0
            let amount = abs(dy) < 1 ? 120.0 : dy
            // Try background AX page scroll first (real Accessibility scroll action).
            if let axWindow = currentAXWindow() {
                let direction = amount >= 0 ? "down" : "up"
                let scrollResult = context.scrollByPage(in: axWindow, direction: direction, screenPoint: point)
                if scrollResult.handled {
                    lastPoint = point
                    cursor.mark(at: point, action: "scroll")
                    try? await Task.sleep(for: .milliseconds(80))
                    return [
                        "ok": true,
                        "detail": "Scrolled \(direction) via background AX (\(scrollResult.detail))",
                        "ax": true
                    ]
                }
            }
            // Next: background arrow keys posted to the target PID. Only used
            // on a web page whose own key window and focused element are safe;
            // verified against the visible AX outline with automatic fallback.
            if let background = await backgroundKeyScroll(amount: amount, mapping: mapping) {
                lastPoint = point
                cursor.mark(at: point, action: "scroll")
                return background
            }
            let duration = min(max(abs(amount) / 1100.0, 0.18), 1.4)
            lastPoint = point
            cursor.mark(at: point, action: "scroll")
            return await arbiter.withLock(agent: agentID) {
                let focused = await focusForInput()
                guard focused else {
                    return ["ok": false, "detail": "Could not bring \(target.appName) window to front"]
                }
                postMouse(.mouseMoved, at: point, button: .left)
                usleep(20_000)
                let started = CACurrentMediaTime()
                var sent = 0.0
                while true {
                    let elapsed = CACurrentMediaTime() - started
                    let t = min(1, max(0, elapsed / duration))
                    let eased = 1 - pow(1 - t, 3)
                    var step = (amount * eased - sent).rounded()
                    if t >= 1 { step = amount - sent }
                    if abs(step) >= 1 {
                        postScroll(pixelDeltaY: -step)
                        sent += step
                    }
                    if t >= 1 { break }
                    usleep(16_000)
                }
                usleep(30_000)
                return [
                    "ok": true,
                    "detail": "Scrolled \(Int(amount)) px at (\(Int(point.x)), \(Int(point.y))) in \(target.appName)",
                    "ax": false
                ]
            }

        case .drag:
            let start = try screenPoint(call, mapping: mapping)
            guard let x2 = call.x2, let y2 = call.y2 else {
                throw SwarmToolCallError.invalidArguments("drag requires x2/y2")
            }
            let end = CoordinateMapping.clamp(mapping.screenPoint(x: x2, y: y2), to: mapping.screenBounds)
            let modifiers = call.modifiers ?? []
            return await arbiter.withLock(agent: agentID) {
                let focused = await focusForInput()
                guard focused else {
                    return ["ok": false, "detail": "Could not bring \(target.appName) window to front"]
                }
                lastPoint = end
                cursor.mark(at: start, action: "drag")
                postModifiers(modifiers, down: true)
                defer { postModifiers(modifiers, down: false) }
                postMouse(.leftMouseDown, at: start, button: .left, clickState: 1)
                let steps = 18
                for step in 1...steps {
                    let t = Double(step) / Double(steps)
                    let eased = 1 - pow(1 - t, 2)
                    let point = CGPoint(
                        x: start.x + (end.x - start.x) * eased,
                        y: start.y + (end.y - start.y) * eased
                    )
                    postMouse(.leftMouseDragged, at: point, button: .left)
                    usleep(12_000)
                }
                usleep(25_000)
                postMouse(.leftMouseUp, at: end, button: .left, clickState: 1)
                return ["ok": true, "detail": "Dragged (\(Int(start.x)), \(Int(start.y))) → (\(Int(end.x)), \(Int(end.y)))", "ax": false]
            }

        case .wait:
            let seconds = min(max(call.seconds ?? 0.5, 0.05), 10.0)
            try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
            return ["ok": true, "detail": "Waited \(String(format: "%.2f", seconds))s"]

        case .send, .collect, .done:
            return ["ok": false, "detail": "Handled by the swarm runtime"]
        }
    }

    // MARK: Background keyboard scrolling

    private static let backgroundKeyScrollPointsPerArrow: Double = 40.0
    private static let maxBackgroundKeyPresses = 40

    /// Background keys are only safe when the target window is the app's own
    /// key/focused window, the window exposes web content, and the focused
    /// element is passive page content — never an editable field or control.
    /// The caller must hold the InputArbiter so no other synthetic action can
    /// change the target app's key window while keys are being posted.
    private func isBackgroundKeyScrollEligible(axWindow: AXUIElement?) -> Bool {
        guard !backgroundKeyScrollDisabled, let axWindow else { return false }
        guard context.isFocusedWindow(target, axWindow: axWindow) else { return false }
        guard context.containsWebArea(in: axWindow) else { return false }
        guard let focused = context.focusedElement(for: target.pid) else { return false }
        let role = focused.info.role
        let passiveRoles: Set<String> = ["AXWebArea", "AXStaticText", "AXImage", "AXHeading", "AXParagraph"]
        guard passiveRoles.contains(role) else { return false }
        guard !AccessibilityService.editableRoles.contains(role), !AccessibilityService.actionableRoles.contains(role) else { return false }
        if focused.info.actions.contains("AXPress") { return false }
        return true
    }

    private func backgroundKeyScroll(amount: Double, mapping: CoordinateMapping) async -> [String: Any]? {
        guard !backgroundKeyScrollDisabled else { return nil }
        guard isBackgroundKeyScrollEligible(axWindow: currentAXWindow()) else { return nil }
        return await arbiter.withLock(agent: agentID) { () -> [String: Any]? in
            // Re-check inside the lock: focus may have changed while waiting.
            guard let axWindow = currentAXWindow(),
                  isBackgroundKeyScrollEligible(axWindow: axWindow),
                  let baselineOutline = outline(mapping: mapping),
                  baselineOutline.contains("Visible text:")
            else { return nil }

            let beforeSignature: [UInt8]?
            if let beforeFrame = try? await capture() {
                beforeSignature = Self.visualSignature(beforeFrame.jpegData)
            } else {
                beforeSignature = nil
            }

            // Capture is async; confirm focus is still on the target window.
            guard let freshAXWindow = currentAXWindow(),
                  context.isFocusedWindow(target, axWindow: freshAXWindow)
            else { return nil }

            // Keep the same distance semantics as the foreground wheel path:
            // Chrome scrolls about 40 screen points per Down/Up arrow.
            let presses = min(
                Self.maxBackgroundKeyPresses,
                max(1, Int((abs(amount) / Self.backgroundKeyScrollPointsPerArrow).rounded()))
            )
            let keyCode: CGKeyCode = amount >= 0 ? 125 : 126
            let direction = amount >= 0 ? "down" : "up"
            let started = CACurrentMediaTime()

            for index in 0..<presses {
                postKeyToPid(code: keyCode, pid: target.pid)
                if index < presses - 1 { usleep(8_000) }
            }

            // Phase 1: wait for the visible-text outline to change, then settle.
            // Text-based pages (including Reels captions) settle here even if a
            // video keeps animating pixels.
            var lastOutline = baselineOutline
            var outlineChanged = false
            var stableOutlinePolls = 0
            var outlinePollCount = 0
            while CACurrentMediaTime() - started < 1.35 {
                try? await Task.sleep(for: .milliseconds(45))
                outlinePollCount += 1
                guard let current = outline(mapping: mapping) else { continue }
                if current != baselineOutline { outlineChanged = true }
                if outlineChanged {
                    if current == lastOutline { stableOutlinePolls += 1 } else { stableOutlinePolls = 0 }
                    lastOutline = current
                    if stableOutlinePolls >= 2 { break }
                } else if CACurrentMediaTime() - started >= 0.65 {
                    break
                }
            }
            let arrowName = direction == "down" ? "Down" : "Up"
            if outlineChanged {
                let elapsed = CACurrentMediaTime() - started
                log(String(format: "background-key scroll %@ %d×%@ (outline settled in %.2fs, %d polls)", direction, presses, arrowName, elapsed, outlinePollCount))
                return [
                    "ok": true,
                    "detail": String(format: "Scrolled %@ via background keys (%d×%@ arrow, outline settled in %.2fs)", direction, presses, arrowName, elapsed),
                    "ax": false,
                    "background": true
                ]
            }

            // Phase 2: visible text did not change. Some pages scroll only
            // images/canvas; verify pixel motion and let it settle before
            // deciding the keys had no effect.
            if let beforeSignature {
                var lastSignature = beforeSignature
                var pixelChanged = false
                var pixelSettled = false
                var stablePixelPolls = 0
                while CACurrentMediaTime() - started < 1.45 {
                    try? await Task.sleep(for: .milliseconds(55))
                    guard let frame = try? await capture(), let sig = Self.visualSignature(frame.jpegData) else { continue }
                    if Self.visualDifference(beforeSignature, sig) > 0.02 { pixelChanged = true }
                    if pixelChanged {
                        if Self.visualDifference(lastSignature, sig) <= 0.006 {
                            stablePixelPolls += 1
                            if stablePixelPolls >= 2 {
                                pixelSettled = true
                                break
                            }
                        } else {
                            stablePixelPolls = 0
                        }
                    }
                    lastSignature = sig
                    if !pixelChanged && CACurrentMediaTime() - started >= 0.95 { break }
                }
                // Require the viewport to settle; continuous animation (e.g.
                // video) must not be mistaken for a successful scroll.
                if pixelChanged && pixelSettled {
                    let elapsed = CACurrentMediaTime() - started
                    log(String(format: "background-key scroll %@ %d×%@ (pixel motion settled in %.2fs)", direction, presses, arrowName, elapsed))
                    return [
                        "ok": true,
                        "detail": String(format: "Scrolled %@ via background keys (%d×%@ arrow, viewport changed in %.2fs)", direction, presses, arrowName, elapsed),
                        "ax": false,
                        "background": true
                    ]
                }
            }

            // Nothing changed on screen: keys were ignored (or the page is
            // visually blank). Disable this fast path for this executor and
            // let the caller use the exact foreground smooth scroll fallback.
            backgroundKeyScrollDisabled = true
            log("background-key scroll had no visible effect; falling back to foreground smooth scroll")
            return nil
        }
    }

    private static func visualSignature(_ jpeg: Data) -> [UInt8]? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        let width = 40
        let height = 30
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }

    private static func visualDifference(_ first: [UInt8], _ second: [UInt8]) -> Double {
        guard first.count == second.count, first.count >= 4 else { return 1 }
        let pixelCount = first.count / 4
        var changed = 0
        var index = 0
        while index < first.count {
            let dr = abs(Int(first[index]) - Int(second[index]))
            let dg = abs(Int(first[index + 1]) - Int(second[index + 1]))
            let db = abs(Int(first[index + 2]) - Int(second[index + 2]))
            if dr + dg + db > 36 { changed += 1 }
            index += 4
        }
        return Double(changed) / Double(pixelCount)
    }

    // MARK: Input helpers

    private func screenPoint(_ call: SwarmToolCall, mapping: CoordinateMapping) throws -> CGPoint {
        guard let x = call.x, let y = call.y else {
            throw SwarmToolCallError.invalidArguments("\(call.action.rawValue) requires x/y")
        }
        return CoordinateMapping.clamp(mapping.screenPoint(x: x, y: y), to: mapping.screenBounds)
    }

    private func focusForInput() async -> Bool {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid {
            return true
        }
        let ok = await context.focusWindow(target, axWindow: currentAXWindow())
        if ok { usleep(25_000) }
        return ok
    }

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

    private func postKeyToPid(code: CGKeyCode, pid: pid_t) {
        if let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true) {
            tag(down)
            down.postToPid(pid)
        }
        if let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) {
            tag(up)
            up.postToPid(pid)
        }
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

    private func postUnicode(_ character: Character) {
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

    private func postModifiers(_ raw: [String], down: Bool) {
        var flags: CGEventFlags = []
        let mods = raw.compactMap { Self.modifier(for: $0) }
        if !down { flags = [] }
        let sequence = down ? mods : mods.reversed()
        for mod in sequence {
            if down { flags.insert(mod.flag) } else { flags.remove(mod.flag) }
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: mod.code, keyDown: down) else { continue }
            event.type = .flagsChanged
            event.flags = flags
            tag(event)
            event.post(tap: .cghidEventTap)
            usleep(8_000)
        }
    }

    private struct ParsedShortcut {
        var modifiers: [(code: CGKeyCode, flag: CGEventFlags, symbol: String)]
        var keyCode: CGKeyCode
        var label: String
    }

    private static func modifier(for token: String) -> (code: CGKeyCode, flag: CGEventFlags, symbol: String)? {
        switch token.lowercased() {
        case "cmd", "command", "meta", "super", "⌘": return (55, .maskCommand, "⌘")
        case "shift", "⇧": return (56, .maskShift, "⇧")
        case "option", "alt", "opt", "⌥": return (58, .maskAlternate, "⌥")
        case "ctrl", "control", "⌃": return (59, .maskControl, "⌃")
        default: return nil
        }
    }

    private static func parseShortcut(_ tokens: [String]) throws -> ParsedShortcut {
        var mods: [(code: CGKeyCode, flag: CGEventFlags, symbol: String)] = []
        var keyToken: String?
        for token in tokens {
            if token.lowercased() == "fn" { continue }
            if let mod = modifier(for: token) {
                if !mods.contains(where: { $0.flag == mod.flag }) { mods.append(mod) }
            } else if keyToken == nil {
                keyToken = token
            } else {
                throw SwarmToolCallError.invalidArguments("Invalid shortcut: \(tokens.joined(separator: "+"))")
            }
        }
        guard let keyToken, let code = keyCode(keyToken) else {
            throw SwarmToolCallError.invalidArguments("Unknown key: \(tokens.joined(separator: "+"))")
        }
        let label = mods.map(\.symbol).joined() + keyLabel(keyToken, code: code)
        return ParsedShortcut(modifiers: mods, keyCode: code, label: label)
    }

    private func postShortcut(_ shortcut: ParsedShortcut) {
        var flags: CGEventFlags = []
        for mod in shortcut.modifiers {
            flags.insert(mod.flag)
            if let event = CGEvent(keyboardEventSource: source, virtualKey: mod.code, keyDown: true) {
                event.type = .flagsChanged
                event.flags = flags
                tag(event)
                event.post(tap: .cghidEventTap)
                usleep(8_000)
            }
        }
        postKey(code: shortcut.keyCode, flags: flags)
        for mod in shortcut.modifiers.reversed() {
            flags.remove(mod.flag)
            if let event = CGEvent(keyboardEventSource: source, virtualKey: mod.code, keyDown: false) {
                event.type = .flagsChanged
                event.flags = flags
                tag(event)
                event.post(tap: .cghidEventTap)
                usleep(8_000)
            }
        }
    }

    private static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
        ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "delete": 51, "backspace": 51, "back_space": 51, "escape": 53, "esc": 53,
        "pgup": 116, "pgdn": 121, "up": 126, "down": 125, "left": 123, "right": 124,
        "arrowup": 126, "arrowdown": 125, "arrowleft": 123, "arrowright": 124,
        "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "page_up": 116, "page_down": 121, "forwarddelete": 117
    ]

    private static func keyCode(_ token: String) -> CGKeyCode? {
        keyCodes[token.lowercased()]
    }

    private static func keyLabel(_ token: String, code: CGKeyCode) -> String {
        switch code {
        case 36: return "Return"
        case 48: return "Tab"
        case 49: return "Space"
        case 51: return "Delete"
        case 53: return "Escape"
        case 123: return "Left"
        case 124: return "Right"
        case 125: return "Down"
        case 126: return "Up"
        default: return token.count == 1 ? token.uppercased() : token.capitalized
        }
    }
}
