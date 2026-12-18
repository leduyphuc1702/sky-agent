import Foundation

struct SwarmWindowSpec: Codable, Sendable {
    var app: String?
    var title: String?
    var windowID: UInt32?
}

struct SwarmAgentSpec: Codable, Sendable {
    var id: String
    var role: String?
    var task: String
    var window: SwarmWindowSpec?
    var maxSteps: Int?
    var effort: String?
    var maxTokens: Int?
}

struct SwarmSpec: Codable, Sendable {
    var task: String?
    var agents: [SwarmAgentSpec]
}

enum SwarmAction: String, CaseIterable, Sendable {
    case click
    case doubleClick = "double_click"
    case rightClick = "right_click"
    case drag
    case scroll
    case type
    case paste
    case key
    case wait
    case send
    case collect
    case done
}

enum SwarmToolCallError: LocalizedError {
    case invalidArguments(String)

    var errorDescription: String? {
        switch self {
        case .invalidArguments(let message): return message
        }
    }
}

/// Generic computer-call schema, same family as the single-agent `computer`
/// tool, plus real-time teammate messaging (`send`/`collect`). Nothing here
/// is specific to any target application.
struct SwarmToolCall: Sendable {
    var action: SwarmAction
    var x: Double?
    var y: Double?
    var x2: Double?
    var y2: Double?
    var text: String?
    var keys: [String]?
    var modifiers: [String]?
    var replace: Bool?
    var dy: Double?
    var seconds: Double?
    var to: String?
    var kind: String?
    var data: [String: String]?
    var timeout: Double?
    var summary: String?

    static func parse(arguments: String) throws -> SwarmToolCall {
        let trimmed = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: raw),
              let dict = object as? [String: Any]
        else {
            throw SwarmToolCallError.invalidArguments("Arguments are not a JSON object")
        }
        guard let rawAction = dict["action"] as? String,
              let action = SwarmAction(rawValue: rawAction)
        else {
            throw SwarmToolCallError.invalidArguments("Unknown or missing swarm action")
        }

        func number(_ key: String) -> Double? {
            if let value = dict[key] as? NSNumber { return value.doubleValue }
            if let value = dict[key] as? String { return Double(value) }
            return nil
        }
        func string(_ key: String) -> String? {
            if let value = dict[key] as? String { return value }
            if let value = dict[key] as? NSNumber { return value.stringValue }
            return nil
        }
        func stringMap(_ key: String) -> [String: String]? {
            guard let raw = dict[key] as? [String: Any] else { return nil }
            var result: [String: String] = [:]
            for (k, v) in raw {
                if let s = v as? String {
                    result[k] = s
                } else if let n = v as? NSNumber {
                    result[k] = n.stringValue
                } else if JSONSerialization.isValidJSONObject(v),
                          let data = try? JSONSerialization.data(withJSONObject: v),
                          let s = String(data: data, encoding: .utf8) {
                    result[k] = s
                } else {
                    result[k] = String(describing: v)
                }
            }
            return result
        }

        var keys: [String]?
        if let array = dict["keys"] as? [String] {
            keys = array
        } else if let text = dict["keys"] as? String {
            keys = text.split(separator: "+").map { String($0).trimmingCharacters(in: .whitespaces) }
        } else if let single = dict["key"] as? String {
            keys = single.split(separator: "+").map { String($0).trimmingCharacters(in: .whitespaces) }
        }
        let modifiers: [String]?
        if let array = dict["modifiers"] as? [String] {
            modifiers = array
        } else if let single = dict["modifiers"] as? String {
            modifiers = [single]
        } else {
            modifiers = nil
        }

        return SwarmToolCall(
            action: action,
            x: number("x"),
            y: number("y"),
            x2: number("x2"),
            y2: number("y2"),
            text: string("text"),
            keys: keys,
            modifiers: modifiers,
            replace: dict["replace"] as? Bool,
            dy: number("dy"),
            seconds: number("seconds"),
            to: string("to"),
            kind: string("kind"),
            data: stringMap("data"),
            timeout: number("timeout"),
            summary: string("summary")
        )
    }

    static let toolSchema: [[String: Any]] = [
        [
            "type": "function",
            "function": [
                "name": "swarm",
                "description": "Control your own window with generic mouse/keyboard actions (coordinates are in your window screenshot's pixels) and exchange real-time messages with teammate subagents.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "action": [
                            "type": "string",
                            "enum": SwarmAction.allCases.map(\.rawValue),
                            "description": "Generic GUI action, or send/collect to coordinate with teammates."
                        ],
                        "x": ["type": "number", "description": "Screenshot X coordinate."],
                        "y": ["type": "number", "description": "Screenshot Y coordinate."],
                        "x2": ["type": "number", "description": "Drag end X coordinate."],
                        "y2": ["type": "number", "description": "Drag end Y coordinate."],
                        "text": ["type": "string", "description": "Text to type/paste, or message body for send."],
                        "replace": ["type": "boolean", "description": "For type: replace the field's existing contents."],
                        "keys": [
                            "type": "array",
                            "items": ["type": "string"],
                            "description": "Shortcut keys, e.g. [\"cmd\",\"c\"] or [\"down\"]."
                        ],
                        "modifiers": [
                            "type": "array",
                            "items": ["type": "string"],
                            "description": "Modifier keys held during a click/drag."
                        ],
                        "dy": ["type": "number", "description": "Scroll pixels; positive scrolls down."],
                        "seconds": ["type": "number", "description": "Wait duration."],
                        "to": ["type": "string", "description": "Recipient teammate id, or \"*\" to broadcast."],
                        "kind": ["type": "string", "description": "Message kind/label."],
                        "data": ["type": "object", "description": "Structured message fields (strings)."],
                        "timeout": ["type": "number", "description": "For collect: max seconds to wait for a new message."],
                        "summary": ["type": "string", "description": "Final summary for done."]
                    ],
                    "required": ["action"]
                ]
            ]
        ]
    ]
}
