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
        "AXComboBox", "AXLink", "AXSlider", "AXTab", "AXDisclosureTriangle",
        "AXMenuItem", "AXMenuBarItem", "AXIncrementor", "AXColorWell"
    ]

    /// Chromium browsers only build their web Accessibility tree when an
    /// assistive client asks for it (`AXEnhancedUserInterface`).
    static let chromiumBundleIDs: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
        "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser",
        "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "org.chromium.Chromium",
        "ru.yandex.desktop.yandex-browser", "com.coccoc.Coccoc"
    ]

    private var webAXEnabledPIDs = Set<pid_t>()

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

    /// The app the agent is working in: the frontmost app, or — while
    /// SkyAgent's own composer is frontmost — the owner of the topmost
    /// on-screen window of another app.
    var targetPID: pid_t? {
        if let front = frontmostPID, front != ownPID { return front }
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for entry in raw {
            guard let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pid != ownPID,
                  (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
            else { continue }
            return pid
        }
        return nil
    }

    /// Ask Chromium / Electron apps to expose their web content tree. Done
    /// once per process; harmless for apps that ignore the attributes.
    func enableWebAccessibility(pid: pid_t) {
        guard isTrusted, pid != ownPID, !webAXEnabledPIDs.contains(pid) else { return }
        webAXEnabledPIDs.insert(pid)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
           Self.chromiumBundleIDs.contains(bundleID) {
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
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

    private static let nodeAttributes: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXValueAttribute, "AXIdentifier", kAXPositionAttribute, kAXSizeAttribute,
        kAXEnabledAttribute, "AXURL", kAXChildrenAttribute
    ]

    /// Element info plus children in a single Accessibility IPC round trip
    /// (instead of ~11 separate attribute reads). Action names are only read
    /// when requested because they cost another round trip.
    func node(of element: AXUIElement, includeActions: Bool = false) -> (info: AXElementInfo, children: [AXUIElement]) {
        var raw: CFArray?
        let names = Self.nodeAttributes as CFArray
        guard AXUIElementCopyMultipleAttributeValues(element, names, AXCopyMultipleAttributeOptions(rawValue: 0), &raw) == .success,
              let values = raw as? [AnyObject],
              values.count == Self.nodeAttributes.count
        else {
            var fallback = info(of: element)
            if !includeActions { fallback.actions = [] }
            return (fallback, children(of: element))
        }
        func value(_ index: Int) -> CFTypeRef? {
            let item = values[index] as CFTypeRef
            if CFGetTypeID(item) == AXValueGetTypeID(),
               AXValueGetType(unsafeBitCast(item, to: AXValue.self)) == .axError {
                return nil
            }
            return item
        }
        func text(_ index: Int) -> String {
            guard let item = value(index) else { return "" }
            if let string = item as? String { return string }
            if let number = item as? NSNumber { return number.stringValue }
            return ""
        }
        var frame: CGRect?
        if let position = value(6), let size = value(7),
           CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() {
            var point = CGPoint.zero
            var extent = CGSize.zero
            if AXValueGetValue(unsafeBitCast(position, to: AXValue.self), .cgPoint, &point),
               AXValueGetValue(unsafeBitCast(size, to: AXValue.self), .cgSize, &extent) {
                frame = CGRect(origin: point, size: extent)
            }
        }
        var url = ""
        if let rawURL = value(9) {
            if let link = rawURL as? URL { url = link.absoluteString } else if let string = rawURL as? String { url = string }
        }
        let info = AXElementInfo(
            role: text(0),
            subrole: text(1),
            title: text(2),
            description: text(3),
            value: text(4),
            identifier: text(5),
            frame: frame,
            actions: includeActions ? actionNames(of: element) : [],
            enabled: (value(8) as? NSNumber)?.boolValue ?? true,
            pid: pid(of: element),
            url: url
        )
        let kids = value(10) as? [AXUIElement] ?? []
        return (info, kids)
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
        guard let pid = targetPID, pid != ownPID else { return nil }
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

    func hasWindow(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        if axElement(from: copyAttribute(app, kAXFocusedWindowAttribute as CFString)) != nil { return true }
        return !((copyAttribute(app, kAXWindowsAttribute as CFString) as? [AXUIElement]) ?? []).isEmpty
    }

    /// Depth-first (document order) walk with a node and time budget.
    /// Subtrees whose frame lies entirely outside `visibleRect` are skipped,
    /// so long scrolled-away lists and web pages cost nothing.
    private func traverse(
        from root: AXUIElement,
        maxDepth: Int,
        maxNodes: Int,
        timeBudget: TimeInterval = 0.25,
        visibleRect: CGRect? = nil,
        visit: (AXUIElement, AXElementInfo, Int) -> Void
    ) -> Int {
        var stack: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        let deadline = Date().addingTimeInterval(timeBudget)
        while let (element, depth) = stack.popLast() {
            if visited >= maxNodes || Date() > deadline { break }
            visited += 1
            let (elementInfo, kids) = node(of: element)
            if let visibleRect, let frame = elementInfo.frame,
               frame.width > 0, frame.height > 0, !frame.intersects(visibleRect) {
                continue
            }
            visit(element, elementInfo, depth)
            if depth < maxDepth, !kids.isEmpty {
                for kid in kids.reversed() {
                    stack.append((kid, depth + 1))
                }
            }
        }
        return visited
    }

    /// Visible part of the target window (window frame clipped to its screen).
    private func visibleRect(of window: AXUIElement) -> CGRect? {
        guard let frame = frame(of: window) else { return nil }
        let screens = NSScreen.screens.map { screen -> CGRect in
            // NSScreen uses bottom-left origin; AX frames use top-left.
            let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
            return CGRect(
                x: screen.frame.minX,
                y: primaryHeight - screen.frame.maxY,
                width: screen.frame.width,
                height: screen.frame.height
            )
        }
        let screen = screens.first(where: { $0.intersects(frame) }) ?? screens.first ?? frame
        let clipped = frame.intersection(screen)
        return clipped.isNull ? frame : clipped
    }

    /// Deterministic fingerprint of the frontmost window's Accessibility tree
    /// (control labels + displayed text values). Used to verify that an action
    /// changed the UI without calling the vision model.
    func stateDigest() -> String? {
        guard isTrusted, let window = focusedWindow() else { return nil }
        var parts: [String] = []
        let visited = traverse(
            from: window,
            maxDepth: 40,
            maxNodes: 320,
            timeBudget: 0.3,
            visibleRect: visibleRect(of: window)
        ) { _, elementInfo, _ in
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

    /// Compact Accessibility outline for the model: app / window / URL /
    /// focused-field header, then visible controls and text in document order
    /// with coordinates in screenshot pixels. Open menus are listed first.
    func contextSummary(mapping: CoordinateMapping, maxChars: Int = 4200) -> String? {
        guard isTrusted, let pid = targetPID, pid != ownPID else { return nil }
        enableWebAccessibility(pid: pid)
        let app = AXUIElementCreateApplication(pid)
        let window = focusedWindow()
        var header: [String] = []
        var lines: [String] = []
        var seen = Set<String>()
        var seenTexts = Set<String>()
        var total = 0
        var truncated = false
        var pageURL = ""

        func appendLine(_ line: String) {
            if total + line.count + 1 > maxChars {
                truncated = true
                return
            }
            lines.append(line)
            total += line.count + 1
        }

        func visit(_ elementInfo: AXElementInfo) {
            if elementInfo.role == "AXWebArea", pageURL.isEmpty, !elementInfo.url.isEmpty {
                pageURL = elementInfo.url
            }
            guard !truncated else { return }
            let frame = elementInfo.frame
            if let frame, frame.width < 2 || frame.height < 2 { return }
            guard let mappedPoint = frame.flatMap({
                Self.screenshotPoint(for: CGPoint(x: $0.midX, y: $0.midY), mapping: mapping)
            }) else { return }
            let x = Int(mappedPoint.x.rounded())
            let y = Int(mappedPoint.y.rounded())

            if elementInfo.role == "AXStaticText" || elementInfo.role == "AXHeading" {
                let text = Self.clean(elementInfo.value.isEmpty ? elementInfo.label : elementInfo.value, limit: 90)
                guard !text.isEmpty, !seenTexts.contains(text) else { return }
                seenTexts.insert(text)
                appendLine("- Text \"\(text)\" at (\(x), \(y))")
                return
            }
            if elementInfo.role == "AXImage" {
                let label = Self.clean(elementInfo.description.isEmpty ? elementInfo.title : elementInfo.description, limit: 48)
                guard !label.isEmpty else { return }
                appendLine("- Image \"\(label)\" at (\(x), \(y))")
                return
            }
            guard Self.outlineRoles.contains(elementInfo.role) else { return }
            let label = Self.clean(elementInfo.label, limit: 60)
            let isEditable = Self.editableRoles.contains(elementInfo.role)
            if !isEditable, elementInfo.role != "AXSlider", label.isEmpty { return }
            var detail = label.isEmpty ? "\"\"" : "\"\(label)\""
            if isEditable, !elementInfo.value.isEmpty, elementInfo.value != elementInfo.label {
                detail += " value=\"\(Self.clean(elementInfo.value, limit: 160))\""
            } else if elementInfo.role == "AXCheckBox" || elementInfo.role == "AXRadioButton" || elementInfo.role == "AXSlider" {
                if !elementInfo.value.isEmpty { detail += " value=\(Self.clean(elementInfo.value, limit: 20))" }
            }
            if !elementInfo.enabled { detail += " disabled" }
            let key = "\(elementInfo.role)|\(detail)|\(x)|\(y)"
            guard !seen.contains(key) else { return }
            seen.insert(key)
            // The label text inside a button/link is not repeated as Text.
            seenTexts.insert(Self.clean(elementInfo.label, limit: 90))
            let kind = elementInfo.role.replacingOccurrences(of: "AX", with: "")
            appendLine("- \(kind) \(detail) at (\(x), \(y))")
        }

        // Open context / pop-up menus live under the application element,
        // not the window.
        for child in children(of: app) where string(child, kAXRoleAttribute as CFString) == "AXMenu" {
            appendLine("Open menu:")
            _ = traverse(from: child, maxDepth: 3, maxNodes: 80, timeBudget: 0.08) { _, elementInfo, _ in
                visit(elementInfo)
            }
        }

        if let window {
            let rect = visibleRect(of: window)
            _ = traverse(from: window, maxDepth: 48, maxNodes: 900, timeBudget: 0.35, visibleRect: rect) { _, elementInfo, _ in
                visit(elementInfo)
            }
        }
        if truncated {
            lines.append("- … (outline truncated; use the screenshot for the rest)")
        }

        let appName = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "unknown app"
        let windowTitle = window.map { Self.clean(string($0, kAXTitleAttribute as CFString), limit: 120) } ?? ""
        header.append("App: \(appName)" + (windowTitle.isEmpty ? "" : " — window \"\(windowTitle)\""))
        if !pageURL.isEmpty {
            header.append("URL: \(Self.clean(pageURL, limit: 200))")
        }
        if let focused = focusedElement(), pid == self.pid(of: focused) {
            let focusedInfo = info(of: focused)
            if Self.editableRoles.contains(focusedInfo.role) {
                let label = Self.clean(focusedInfo.label, limit: 60)
                header.append("Keyboard focus: \(focusedInfo.role.replacingOccurrences(of: "AX", with: "")) \"\(label)\"")
            }
        }
        if window == nil {
            header.append("(no window is open in this app)")
        }
        return (header + lines).joined(separator: "\n")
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
