import CoreGraphics
import Foundation

// MARK: - Takeover state machine (SkyAgent-style shared control)

enum TakeoverPhase: Equatable, Sendable {
    /// No agent task is running.
    case idle
    /// The agent owns the pointer and is executing steps.
    case agentActive
    /// Physical user input was detected. The agent observes and records what
    /// the user does while waiting for the pointer and keyboard to go quiet.
    case watchingUser
    /// The user has been idle long enough; a short visible countdown runs
    /// before the agent takes over again. Can be skipped with "Resume now".
    case countdown(Int)

    var isWaitingForUser: Bool {
        switch self {
        case .watchingUser, .countdown: true
        case .idle, .agentActive: false
        }
    }

    var isAgentActive: Bool {
        self == .agentActive
    }

    var debugName: String {
        switch self {
        case .idle: "Idle"
        case .agentActive: "Agent active"
        case .watchingUser: "Watching user"
        case .countdown(let seconds): "Resuming in \(seconds)s"
        }
    }
}

// MARK: - Tool call model

enum AgentAction: String, CaseIterable, Sendable {
    case click
    case doubleClick = "double_click"
    case rightClick = "right_click"
    case drag
    case hold
    case scroll
    case type
    case key
    case move
    case wait
    case open
    case highlight
    case readClipboard = "read_clipboard"
    case remember
    case done
}

struct AgentToolCall: Equatable, Sendable {
    var action: AgentAction
    var x: Double?
    var y: Double?
    var x2: Double?
    var y2: Double?
    var text: String?
    var keys: [String]?
    var modifiers: [String]?
    var dy: Double?
    var seconds: Double?
    var summary: String?
    var intent: String?
    /// Application used by `open` for a URL or file (optional).
    var app: String?

    static func parse(arguments: String) throws -> AgentToolCall {
        let trimmed = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any]
        else {
            throw AgentToolCallError.invalidArguments("Arguments are not a JSON object")
        }
        guard let rawAction = dict["action"] as? String,
              let action = AgentAction(rawValue: rawAction)
        else {
            throw AgentToolCallError.invalidArguments("Unknown or missing action")
        }

        func number(_ key: String) -> Double? {
            if let value = dict[key] as? NSNumber { return value.doubleValue }
            if let value = dict[key] as? String { return Double(value) }
            return nil
        }

        var keys: [String]?
        if let array = dict["keys"] as? [String] {
            keys = array
        } else if let string = dict["keys"] as? String {
            keys = string
                .split(whereSeparator: { $0 == "+" || $0 == " " })
                .map(String.init)
        } else if let single = dict["key"] as? String {
            keys = [single]
        }

        var modifiers: [String]?
        if let array = dict["modifiers"] as? [String] {
            modifiers = array
        } else if let string = dict["modifiers"] as? String {
            modifiers = string
                .split(whereSeparator: { $0 == "+" || $0 == " " })
                .map(String.init)
        }

        return AgentToolCall(
            action: action,
            x: number("x"),
            y: number("y"),
            x2: number("x2"),
            y2: number("y2"),
            text: dict["text"] as? String,
            keys: keys,
            modifiers: modifiers,
            dy: number("dy"),
            seconds: number("seconds"),
            summary: dict["summary"] as? String,
            intent: dict["intent"] as? String,
            app: dict["app"] as? String
        )
    }

    var activityLabel: String {
        if let intent = intent?.trimmingCharacters(in: .whitespacesAndNewlines), !intent.isEmpty {
            return intent
        }
        if let summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            return summary
        }
        switch action {
        case .click, .doubleClick, .rightClick: return "Clicking"
        case .drag: return "Dragging"
        case .hold: return "Holding mouse"
        case .scroll: return "Scrolling"
        case .type: return "Typing"
        case .key: return "Pressing keys"
        case .move: return "Moving the pointer"
        case .wait: return "Waiting"
        case .open: return "Opening \(text ?? "app")"
        case .highlight: return "Pointing it out"
        case .readClipboard: return "Reading the clipboard"
        case .remember: return "Taking notes"
        case .done: return "Finishing up"
        }
    }
}

enum AgentToolCallError: LocalizedError {
    case invalidArguments(String)
    case outOfBounds(String)

    var errorDescription: String? {
        switch self {
        case .invalidArguments(let message): message
        case .outOfBounds(let message): message
        }
    }
}

// MARK: - Screen capture / coordinate mapping

struct ScreenCaptureFrame: Sendable {
    let jpegData: Data
    /// Pixel dimensions of the JPEG attached to the model request.
    let pixelSize: CGSize
    /// macOS global display bounds in points (top-left origin).
    let screenBounds: CGRect
    let capturedAt: Date

    var coordinateMapping: CoordinateMapping {
        CoordinateMapping(
            screenshotSize: pixelSize,
            screenBounds: screenBounds
        )
    }
}

struct CoordinateMapping: Equatable, Sendable {
    let screenshotSize: CGSize
    let screenBounds: CGRect

    /// Convert a point in screenshot pixel coordinates to macOS screen points.
    func screenPoint(x: Double, y: Double) -> CGPoint {
        let nx = min(max(x, 0), Double(screenshotSize.width))
        let ny = min(max(y, 0), Double(screenshotSize.height))
        let px = screenBounds.minX + CGFloat(nx / Double(screenshotSize.width)) * screenBounds.width
        let py = screenBounds.minY + CGFloat(ny / Double(screenshotSize.height)) * screenBounds.height
        return CGPoint(x: px, y: py)
    }

    static func clamp(_ point: CGPoint, to bounds: CGRect) -> CGPoint {
        CGPoint(
            x: min(max(point.x, bounds.minX), bounds.maxX - 1),
            y: min(max(point.y, bounds.minY), bounds.maxY - 1)
        )
    }
}

// MARK: - Physical user input events

struct UserInputEvent: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case leftClick(count: Int)
        case rightClick
        case drag(start: CGPoint, end: CGPoint)
        case scroll(dy: Double)
        case typing(count: Int)
        case keyCombo(String)
    }

    var kind: Kind
    var location: CGPoint
    var timestamp: Date = .now
}

// MARK: - Network log channel text helpers

extension LogEntry.Channel {
    static let agentCommands = LogEntry.Channel.commands
}
