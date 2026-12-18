import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// One on-screen (or off-screen) application window from the window server.
struct DesktopWindow: Sendable, Equatable {
    let id: CGWindowID
    let pid: pid_t
    let appName: String
    let title: String
    let bounds: CGRect

    var label: String {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(appName) · \(cleanTitle.isEmpty ? "untitled" : cleanTitle) · window=\(id) · pid=\(pid)"
    }
}

/// Enumerates real macOS windows and maps them to Accessibility windows.
/// Window-scoped reading/capture works in the background without stealing
/// focus; only synthetic mouse/keyboard input needs the InputArbiter.
@MainActor
enum DesktopWindowCatalog {
    static func list(includeOffscreen: Bool = true) -> [DesktopWindow] {
        let options: CGWindowListOption = includeOffscreen
            ? [.optionAll, .excludeDesktopElements]
            : [.optionOnScreenOnly, .excludeDesktopElements]
        guard let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let ownPID = getpid()
        var seen = Set<CGWindowID>()
        var result: [DesktopWindow] = []
        for entry in raw {
            guard let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pid != ownPID,
                  let number = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer == 0,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 240, bounds.height >= 180,
                  !seen.contains(number)
            else { continue }
            let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            if alpha <= 0.01 { continue }
            let app = entry[kCGWindowOwnerName as String] as? String ?? ""
            let title = entry[kCGWindowName as String] as? String ?? ""
            seen.insert(number)
            result.append(DesktopWindow(id: number, pid: pid, appName: app, title: title, bounds: bounds))
        }
        return result
    }

    static func resolve(app: String?, title: String?, windowID: UInt32? = nil) -> DesktopWindow? {
        let windows = list(includeOffscreen: true)
        if let windowID {
            if let exact = windows.first(where: { $0.id == windowID }) { return exact }
        }
        var candidates = windows
        if let app, !app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let needle = app.lowercased()
            let filtered = candidates.filter { $0.appName.lowercased().contains(needle) }
            if !filtered.isEmpty { candidates = filtered }
        }
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let needle = title.lowercased()
            let filtered = candidates.filter { $0.title.lowercased().contains(needle) }
            if !filtered.isEmpty { candidates = filtered }
        }
        if windowID != nil, candidates.count == windows.count {
            // A stale window id should not silently pick an unrelated window.
            return nil
        }
        return candidates.sorted { lhs, rhs in
            let l = lhs.bounds.width * lhs.bounds.height
            let r = rhs.bounds.width * rhs.bounds.height
            return l > r
        }.first
    }
}

@MainActor
final class WindowContextService {
    static let shared = WindowContextService()
    private let a11y = AccessibilityService.shared

    private init() {}

    func axWindows(for pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw) == .success,
              let list = raw as? [AXUIElement]
        else { return [] }
        return list
    }

    func axWindow(for target: DesktopWindow) -> AXUIElement? {
        let windows = axWindows(for: target.pid)
        guard !windows.isEmpty else { return nil }
        let wantedTitle = target.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let infos = windows.map { ($0, a11y.info(of: $0)) }
        func frameDistance(_ frame: CGRect?) -> CGFloat {
            guard let frame else { return .greatestFiniteMagnitude }
            return abs(frame.minX - target.bounds.minX)
                + abs(frame.minY - target.bounds.minY)
                + abs(frame.width - target.bounds.width)
                + abs(frame.height - target.bounds.height)
        }
        if !wantedTitle.isEmpty {
            let exact = infos.filter { $0.1.title.lowercased() == wantedTitle }
            if let best = exact.min(by: { frameDistance($0.1.frame) < frameDistance($1.1.frame) }) {
                return best.0
            }
            let partial = infos.filter {
                let title = $0.1.title.lowercased()
                return !title.isEmpty && (title.contains(wantedTitle) || wantedTitle.contains(title))
            }
            if let best = partial.min(by: { frameDistance($0.1.frame) < frameDistance($1.1.frame) }) {
                return best.0
            }
        }
        if let best = infos.min(by: { frameDistance($0.1.frame) < frameDistance($1.1.frame) }),
           frameDistance(best.1.frame) < 160 {
            return best.0
        }
        return infos.first?.0
    }

    /// App-level focused window. Inactive apps still keep a focused/key window,
    /// which is where `postToPid` keyboard events are delivered.
    func focusedWindow(for pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(raw, to: AXUIElement.self)
    }

    /// App-level focused element (what posted keys would go to right now).
    func focusedElement(for pid: pid_t) -> (element: AXUIElement, info: AXElementInfo)? {
        let app = AXUIElementCreateApplication(pid)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeBitCast(raw, to: AXUIElement.self)
        return (element, a11y.info(of: element))
    }

    /// True only when the app's focused/key window is the target window.
    /// Posted keyboard events go to the app's key window, so this prevents
    /// background keys from scrolling or activating a different window.
    func isFocusedWindow(_ target: DesktopWindow, axWindow: AXUIElement?) -> Bool {
        guard let focused = focusedWindow(for: target.pid) else { return false }
        if let axWindow, a11y.isSameElement(focused, axWindow) { return true }
        let info = a11y.info(of: focused)
        let b = target.bounds
        guard let frame = info.frame else { return false }
        let frameOK = abs(frame.minX - b.minX) < 80
            && abs(frame.minY - b.minY) < 80
            && abs(frame.width - b.width) < 80
            && abs(frame.height - b.height) < 80
        let focusedTitle = info.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let wantedTitle = target.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let titleOK = wantedTitle.isEmpty || focusedTitle.isEmpty
            || focusedTitle.contains(wantedTitle) || wantedTitle.contains(focusedTitle)
        return frameOK && titleOK
    }

    func containsWebArea(in window: AXUIElement, maxDepth: Int = 9, maxNodes: Int = 260) -> Bool {
        for (_, info) in elements(in: window, maxDepth: maxDepth, maxNodes: maxNodes) {
            if info.role == "AXWebArea" { return true }
        }
        return false
    }

    func elements(
        in window: AXUIElement,
        maxDepth: Int = 12,
        maxNodes: Int = 600
    ) -> [(element: AXUIElement, info: AXElementInfo)] {
        var stack: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0
        var result: [(AXUIElement, AXElementInfo)] = []
        while let (element, depth) = stack.popLast() {
            if visited >= maxNodes { break }
            visited += 1
            result.append((element, a11y.info(of: element)))
            if depth < maxDepth {
                let kids = a11y.children(of: element)
                if !kids.isEmpty {
                    for kid in kids.reversed() {
                        stack.append((kid, depth + 1))
                    }
                }
            }
        }
        return result
    }

    /// Window-scoped compact AX outline with coordinates in the window
    /// capture's pixel space, visible text, control labels, AXLink URLs, and
    /// optional editable text values.
    func outline(
        for window: AXUIElement,
        mapping: CoordinateMapping,
        maxChars: Int = 2200,
        includeEditableValues: Bool = true,
        includeLinks: Bool = true
    ) -> String? {
        guard a11y.isTrusted else { return nil }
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

        let nodes = elements(in: window, maxDepth: 10, maxNodes: 260)
        for (_, info) in nodes {
            guard !truncated else { break }
            let frame = info.frame
            if let frame, frame.width < 2 || frame.height < 2 { continue }
            let mappedPoint: CGPoint? = frame.flatMap {
                AccessibilityService.screenshotPoint(for: CGPoint(x: $0.midX, y: $0.midY), mapping: mapping)
            }
            if info.role == "AXStaticText" {
                // Only report text actually inside the current window viewport.
                if frame != nil, mappedPoint == nil { continue }
                let text = Self.clean(info.value.isEmpty ? info.label : info.value, limit: 90)
                if !text.isEmpty, !texts.contains(text), texts.count < 12 {
                    texts.append(text)
                }
                continue
            }
            guard AccessibilityService.outlineRoles.contains(info.role) else { continue }
            let label = Self.clean(info.label, limit: 48)
            let isControl = info.role == "AXButton" || info.role == "AXCheckBox"
                || info.role == "AXRadioButton" || info.role == "AXPopUpButton"
                || info.role == "AXMenuButton" || info.role == "AXLink" || info.role == "AXTab"
            if isControl, label.isEmpty { continue }
            guard let mappedPoint else { continue }
            let x = Int(mappedPoint.x.rounded())
            let y = Int(mappedPoint.y.rounded())
            var detail = label.isEmpty ? "\"\"" : "\"\(label)\""
            if AccessibilityService.editableRoles.contains(info.role), includeEditableValues, !info.value.isEmpty {
                let value = Self.clean(info.value, limit: 220)
                detail += " value=\"\(value)\""
            }
            if includeLinks, info.role == "AXLink", !info.url.isEmpty {
                detail += " url=\(Self.clean(info.url, limit: 180))"
            }
            let key = "\(info.role)|\(detail)|\(x)|\(y)"
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            let kind = info.role.replacingOccurrences(of: "AX", with: "")
            appendLine("- \(kind) \(detail) at (\(x), \(y))")
        }
        if truncated { lines.append("- …") }
        if !texts.isEmpty {
            appendLine("Visible text: " + texts.map { "\"\($0)\"" }.joined(separator: " | "))
        }
        guard !lines.isEmpty else { return nil }
        return lines.joined(separator: "\n")
    }

    func digest(for window: AXUIElement, maxNodes: Int = 180) -> String? {
        guard a11y.isTrusted else { return nil }
        var parts: [String] = []
        let nodes = elements(in: window, maxDepth: 8, maxNodes: maxNodes)
        for (_, info) in nodes {
            switch info.role {
            case "AXStaticText", "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXWindow":
                let value = info.value.isEmpty ? info.label : info.value
                if !value.isEmpty { parts.append("\(info.role)=\(value.prefix(80))") }
            default:
                if AccessibilityService.actionableRoles.contains(info.role), !info.label.isEmpty {
                    parts.append("\(info.role)=\(info.label.prefix(40))")
                }
            }
        }
        guard !nodes.isEmpty, !parts.isEmpty else { return nil }
        let joined = parts.joined(separator: "|")
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in joined.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return "\(nodes.count)#\(String(hash, radix: 16))"
    }

    /// Find an element in a window by label/role or by a screen point.
    func findElement(
        in window: AXUIElement,
        label: String? = nil,
        role: String? = nil,
        screenPoint: CGPoint? = nil,
        maxDepth: Int = 12
    ) -> (element: AXUIElement, info: AXElementInfo)? {
        let wantedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let wantedRole = role?.trimmingCharacters(in: .whitespacesAndNewlines)
        var best: (element: AXUIElement, info: AXElementInfo, score: Int, area: CGFloat)?
        for (element, info) in elements(in: window, maxDepth: maxDepth, maxNodes: 600) {
            if let wantedRole, !wantedRole.isEmpty, info.role != wantedRole { continue }
            if let screenPoint {
                guard let frame = info.frame, frame.contains(screenPoint), frame.width > 1, frame.height > 1 else { continue }
                guard info.enabled else { continue }
                let interactive = AccessibilityService.actionableRoles.contains(info.role)
                    || AccessibilityService.editableRoles.contains(info.role)
                    || info.actions.contains("AXPress")
                let score = interactive ? 2 : 1
                let area = frame.width * frame.height
                if best == nil || score > best!.score || (score == best!.score && area < best!.area) {
                    best = (element, info, score, area)
                }
                continue
            }
            if !wantedLabel.isEmpty {
                let haystacks = [info.label, info.title, info.description, info.identifier, info.url]
                    .map { $0.lowercased() }
                guard haystacks.contains(where: { $0.contains(wantedLabel) }) else { continue }
                let exact = haystacks.contains(where: { $0 == wantedLabel })
                let interactive = AccessibilityService.actionableRoles.contains(info.role)
                    || AccessibilityService.editableRoles.contains(info.role)
                    || info.actions.contains("AXPress")
                let score = (exact ? 4 : 2) + (interactive ? 2 : 0) + (info.enabled ? 1 : 0)
                let area = info.frame.map { $0.width * $0.height } ?? .greatestFiniteMagnitude
                if best == nil || score > best!.score || (score == best!.score && area < best!.area) {
                    best = (element, info, score, area)
                }
            } else {
                let interactive = AccessibilityService.actionableRoles.contains(info.role) || info.actions.contains("AXPress")
                if interactive, info.enabled {
                    if best == nil { best = (element, info, 1, info.frame.map { $0.width * $0.height } ?? .greatestFiniteMagnitude) }
                }
            }
        }
        return best.map { ($0.element, $0.info) }
    }

    /// Find an editable element inside a window (topmost by document order).
    func firstEditable(in window: AXUIElement) -> (element: AXUIElement, info: AXElementInfo)? {
        for (element, info) in elements(in: window, maxDepth: 12, maxNodes: 500) {
            if AccessibilityService.editableRoles.contains(info.role), info.enabled {
                return (element, info)
            }
        }
        return nil
    }

    /// Try real Accessibility scrolling in a background window. Returns true
    /// when an AX scroll action was accepted by the target element.
    func scrollByPage(
        in window: AXUIElement,
        direction: String,
        screenPoint: CGPoint?,
        maxNodes: Int = 400
    ) -> (handled: Bool, detail: String) {
        let action = direction == "up" ? "AXScrollUpByPage" : "AXScrollDownByPage"
        var best: (element: AXUIElement, area: CGFloat, role: String)?
        for (element, info) in elements(in: window, maxDepth: 11, maxNodes: maxNodes) {
            let frame = info.frame
            guard let frame, frame.width > 40, frame.height > 40 else { continue }
            if let screenPoint, !frame.contains(screenPoint) { continue }
            let actions = info.actions
            guard actions.contains("AXScrollDownByPage") || actions.contains("AXScrollUpByPage") else { continue }
            guard actions.contains(action) else { continue }
            let area = frame.width * frame.height
            // Prefer the largest scrollable region containing the point.
            if best == nil || area > best!.area {
                best = (element, area, info.role)
            }
        }
        guard let best else { return (false, "no AX scroll action") }
        let error = AXUIElementPerformAction(best.element, action as CFString)
        if error == .success {
            return (true, "\(best.role) \(action)")
        }
        return (false, "no AX scroll action")
    }

    /// Focus a window for global synthetic input (raise + activate the app).
    func focusWindow(_ target: DesktopWindow, axWindow: AXUIElement?) async -> Bool {
        if let axWindow {
            AXUIElementPerformAction(axWindow, "AXRaise" as CFString)
        }
        if let app = NSRunningApplication(processIdentifier: target.pid) {
            app.activate(options: [.activateAllWindows])
        }
        // Bounded wait for the window server to report the app as frontmost.
        for _ in 0..<40 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid {
                return true
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid
    }

    static func clean(_ raw: String, limit: Int) -> String {
        let collapsed = raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(whereSeparator: { $0 == " " })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if collapsed.count <= limit { return collapsed }
        return String(collapsed.prefix(max(1, limit - 1))) + "…"
    }
}
