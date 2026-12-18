import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Compact description of an Accessibility element.
struct AXElementInfo {
    var role: String
    var subrole: String
    var title: String
    var description: String
    var value: String
    var identifier: String
    var frame: CGRect?
    var actions: [String]
    var enabled: Bool
    var pid: pid_t
    var url: String = ""

    var label: String {
        for candidate in [description, title, identifier] {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        // Only use the value as a label when it is short (e.g. calculator
        // display digits); long document text stays out of logs/labels.
        let shortValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !shortValue.isEmpty, shortValue.count <= 60 { return shortValue }
        return ""
    }
}

/// Local Accessibility fast path for the agent: hit-testing, `AXPress` clicks,
/// `AXValue` typing, and state digests/outlines used to verify actions without
/// another vision model round-trip.
@MainActor
final class AccessibilityService {
    static let shared = AccessibilityService()

    static let actionableRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
        "AXMenuButton", "AXDisclosureTriangle", "AXLink", "AXTab"
    ]

    static let editableRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"
    ]

    static let outlineRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
        "AXMenuButton", "AXTextField", "AXTextArea", "AXSearchField",
        "AXComboBox", "AXLink", "AXSlider", "AXTab", "AXDisclosureTriangle"
    ]

    private init() {}

    var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    var ownPID: pid_t {
        getpid()
    }

    var frontmostPID: pid_t? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    // MARK: Element inspection

    private func copyAttribute(_ element: AXUIElement, _ attribute: CFString) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value
    }

    func string(_ element: AXUIElement, _ attribute: CFString) -> String {
        guard let raw = copyAttribute(element, attribute) else { return "" }
        if let string = raw as? String { return string }
        if let number = raw as? NSNumber { return number.stringValue }
        return ""
    }

    func valueString(of element: AXUIElement) -> String? {
        guard let raw = copyAttribute(element, kAXValueAttribute as CFString) else { return nil }
        if let string = raw as? String { return string }
        if let number = raw as? NSNumber { return number.stringValue }
        return nil
    }

    func frame(of element: AXUIElement) -> CGRect? {
        guard let rawPosition = copyAttribute(element, kAXPositionAttribute as CFString),
              let rawSize = copyAttribute(element, kAXSizeAttribute as CFString),
              CFGetTypeID(rawPosition) == AXValueGetTypeID(),
              CFGetTypeID(rawSize) == AXValueGetTypeID()
        else { return nil }
        let positionValue = unsafeBitCast(rawPosition, to: AXValue.self)
        let sizeValue = unsafeBitCast(rawSize, to: AXValue.self)
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &point),
              AXValueGetValue(sizeValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: point, size: size)
    }

    func actionNames(of element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success, let names else { return [] }
        if let list = names as? [String] { return list }
        return []
    }

    func pid(of element: AXUIElement) -> pid_t {
        var value: pid_t = 0
        AXUIElementGetPid(element, &value)
        return value
    }

    func info(of element: AXUIElement) -> AXElementInfo {
        let enabledBox = copyAttribute(element, kAXEnabledAttribute as CFString) as? NSNumber
        return AXElementInfo(
            role: string(element, kAXRoleAttribute as CFString),
            subrole: string(element, kAXSubroleAttribute as CFString),
            title: string(element, kAXTitleAttribute as CFString),
            description: string(element, kAXDescriptionAttribute as CFString),
            value: valueString(of: element) ?? "",
            identifier: string(element, "AXIdentifier" as CFString),
            frame: frame(of: element),
            actions: actionNames(of: element),
            enabled: enabledBox?.boolValue ?? true,
            pid: pid(of: element),
            url: linkURL(of: element)
        )
    }

    func linkURL(of element: AXUIElement) -> String {
        guard let raw = copyAttribute(element, "AXURL" as CFString) else { return "" }
        if let url = raw as? URL { return url.absoluteString }
        if let text = raw as? String { return text }
        return ""
    }

    func children(of element: AXUIElement) -> [AXUIElement] {
        guard let raw = copyAttribute(element, kAXChildrenAttribute as CFString) else { return [] }
        return raw as? [AXUIElement] ?? []
    }

    private func axElement(from raw: CFTypeRef?) -> AXUIElement? {
        guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(raw, to: AXUIElement.self)
    }

    func parent(of element: AXUIElement) -> AXUIElement? {
        axElement(from: copyAttribute(element, kAXParentAttribute as CFString))
    }

    // MARK: Hit testing / press

    func hitTest(at point: CGPoint) -> AXUIElement? {
        guard isTrusted else { return nil }
        let system = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        let error = AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element)
        guard error == .success else { return nil }
        return element
    }

    /// Returns the nearest clickable element under `point` (walking up a few
    /// parents from the hit-tested leaf, e.g. static text inside a button).
    func actionableElement(at point: CGPoint) -> (element: AXUIElement, info: AXElementInfo)? {
        guard let start = hitTest(at: point) else { return nil }
        var current: AXUIElement? = start
        var depth = 0
        while let element = current, depth < 8 {
            let elementInfo = info(of: element)
            if elementInfo.actions.contains("AXPress"),
               elementInfo.enabled,
               Self.actionableRoles.contains(elementInfo.role) {
                return (element, elementInfo)
            }
            if elementInfo.role == "AXWindow" { break }
            current = parent(of: element)
            depth += 1
        }
        return nil
    }

    @discardableResult
    func press(_ element: AXUIElement) -> Bool {
        AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    /// Nearest editable text element under `point` (walking up from the
    /// hit-tested leaf, e.g. a text glyph inside a text view).
    func editableElement(at point: CGPoint) -> (element: AXUIElement, info: AXElementInfo)? {
        guard isTrusted, let start = hitTest(at: point) else { return nil }
        var current: AXUIElement? = start
        var depth = 0
        while let element = current, depth < 8 {
            let elementInfo = info(of: element)
            if Self.editableRoles.contains(elementInfo.role), elementInfo.enabled {
                return (element, elementInfo)
            }
            if elementInfo.role == "AXWindow" { break }
            current = parent(of: element)
            depth += 1
        }
        return nil
    }

    /// Focus a specific text element so the next keyboard action lands in the
    /// field the agent just clicked, even when keyboard events race app focus.
    @discardableResult
    func focus(_ element: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
    }

    func isSameElement(_ first: AXUIElement, _ second: AXUIElement) -> Bool {
        CFEqual(first, second)
    }

    // MARK: Focused text input

    func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        return axElement(from: copyAttribute(system, kAXFocusedUIElementAttribute as CFString))
    }

    func focusedEditableElement() -> (element: AXUIElement, info: AXElementInfo)? {
        guard let element = focusedElement() else { return nil }
        let elementInfo = info(of: element)
        guard Self.editableRoles.contains(elementInfo.role) else { return nil }
        return (element, elementInfo)
    }

    /// UTF-16 selection/cursor range in a text element, when exposed.
    func selectedTextRange(of element: AXUIElement) -> NSRange? {
        guard let raw = copyAttribute(element, "AXSelectedTextRange" as CFString),
              CFGetTypeID(raw) == AXValueGetTypeID()
        else { return nil }
        let value = unsafeBitCast(raw, to: AXValue.self)
        var range = CFRange()
        guard AXValueGetValue(value, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    func setSelectedTextRange(_ range: NSRange, on element: AXUIElement) {
        var cfRange = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &cfRange) else { return }
        AXUIElementSetAttributeValue(element, "AXSelectedTextRange" as CFString, value)
    }

    func isValueSettable(_ element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        let error = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable)
        return error == .success && settable.boolValue
    }

    @discardableResult
    func setValue(_ text: String, on element: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, text as CFString) == .success
    }

    // MARK: Window snapshot / digest

    private func focusedWindow() -> AXUIElement? {
        guard let pid = frontmostPID, pid != ownPID else { return nil }
        let app = AXUIElementCreateApplication(pid)
        if let window = axElement(from: copyAttribute(app, kAXFocusedWindowAttribute as CFString)) {
            return window
        }
        if let raw = copyAttribute(app, kAXWindowsAttribute as CFString),
           let windows = raw as? [AXUIElement] {
            return windows.first
        }
        return nil
    }

    private func traverse(
        from root: AXUIElement,
        maxDepth: Int,
        maxNodes: Int,
        visit: (AXUIElement, AXElementInfo, Int) -> Void
    ) -> Int {
        var stack: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        while let (element, depth) = stack.popLast() {
            if visited >= maxNodes { break }
            visited += 1
            let elementInfo = info(of: element)
            visit(element, elementInfo, depth)
            if depth < maxDepth {
                let kids = children(of: element)
                if !kids.isEmpty {
                    for kid in kids.reversed() {
                        stack.append((kid, depth + 1))
                    }
                }
            }
        }
        return visited
    }

    /// Deterministic fingerprint of the frontmost window's Accessibility tree
    /// (control labels + displayed text values). Used to verify that an action
    /// changed the UI without calling the vision model.
    func stateDigest() -> String? {
        guard isTrusted, let window = focusedWindow() else { return nil }
        var parts: [String] = []
        let visited = traverse(from: window, maxDepth: 8, maxNodes: 180) { _, elementInfo, _ in
            switch elementInfo.role {
            case "AXStaticText", "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXWindow":
                let value = elementInfo.value.isEmpty ? elementInfo.label : elementInfo.value
                if !value.isEmpty {
                    parts.append("\(elementInfo.role)=\(value.prefix(80))")
                }
            default:
                if Self.actionableRoles.contains(elementInfo.role), !elementInfo.label.isEmpty {
                    parts.append("\(elementInfo.role)=\(elementInfo.label.prefix(40))")
                }
            }
        }
        guard visited > 0, !parts.isEmpty else { return nil }
        return "\(visited)#\(Self.fnv1a(parts.joined(separator: "|")))"
    }

    /// Compact Accessibility outline for the model: labelled controls with
    /// coordinates in screenshot pixels plus visible static text values.
    func contextSummary(mapping: CoordinateMapping, maxChars: Int = 1400) -> String? {
        guard isTrusted, let window = focusedWindow() else { return nil }
        var lines: [String] = []
        var texts: [String] = []
        var seen = Set<String>()
        var total = 0
        var truncated = false

        func appendLine(_ line: String) {
            if total + line.count + 1 > maxChars {
                truncated = true
                return
            }
            lines.append(line)
            total += line.count + 1
        }

        _ = traverse(from: window, maxDepth: 8, maxNodes: 200) { _, elementInfo, _ in
            guard !truncated || texts.count < 10 else { return }
            let frame = elementInfo.frame
            let mappedPoint: CGPoint? = frame.flatMap {
                let center = CGPoint(x: $0.midX, y: $0.midY)
                return Self.screenshotPoint(for: center, mapping: mapping)
            }
            if elementInfo.role == "AXStaticText" {
                let text = Self.clean(elementInfo.value.isEmpty ? elementInfo.label : elementInfo.value, limit: 70)
                if !text.isEmpty, !texts.contains(text), texts.count < 10 {
                    texts.append(text)
                }
                return
            }
            guard Self.outlineRoles.contains(elementInfo.role) else { return }
            let label = Self.clean(elementInfo.label, limit: 40)
            if elementInfo.role == "AXButton" || elementInfo.role == "AXCheckBox" || elementInfo.role == "AXRadioButton" || elementInfo.role == "AXPopUpButton" || elementInfo.role == "AXMenuButton" || elementInfo.role == "AXLink" || elementInfo.role == "AXTab" {
                guard !label.isEmpty else { return }
            }
            guard let mappedPoint else { return }
            let x = Int(mappedPoint.x.rounded())
            let y = Int(mappedPoint.y.rounded())
            let key = "\(elementInfo.role)|\(label)|\(x)|\(y)"
            guard !seen.contains(key) else { return }
            seen.insert(key)
            let kind = elementInfo.role.replacingOccurrences(of: "AX", with: "")
            let labelPart = label.isEmpty ? "\"\"" : "\"\(label)\""
            appendLine("- \(kind) \(labelPart) at (\(x), \(y))")
        }
        if truncated {
            lines.append("- …")
        }
        if !texts.isEmpty {
            appendLine("Visible text: " + texts.map { "\"\($0)\"" }.joined(separator: " | "))
        }
        guard !lines.isEmpty else { return nil }
        return lines.joined(separator: "\n")
    }

    // MARK: Helpers

    static func screenshotPoint(for screenPoint: CGPoint, mapping: CoordinateMapping) -> CGPoint? {
        let bounds = mapping.screenBounds
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let nx = (screenPoint.x - bounds.minX) / bounds.width
        let ny = (screenPoint.y - bounds.minY) / bounds.height
        guard nx >= -0.02, nx <= 1.02, ny >= -0.02, ny <= 1.02 else { return nil }
        return CGPoint(
            x: min(max(nx, 0), 1) * mapping.screenshotSize.width,
            y: min(max(ny, 0), 1) * mapping.screenshotSize.height
        )
    }

    private static func clean(_ raw: String, limit: Int) -> String {
        let collapsed = raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(whereSeparator: { $0 == " " })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if collapsed.count <= limit { return collapsed }
        return String(collapsed.prefix(limit - 1)) + "…"
    }

    private static func fnv1a(_ string: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}
