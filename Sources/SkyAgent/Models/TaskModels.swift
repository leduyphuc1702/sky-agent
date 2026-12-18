import Foundation

enum TaskState: String, CaseIterable, Sendable {
    case active
    case queued
    case paused
    case inactive
    case done
}

struct TaskItem: Identifiable, Equatable, Sendable {
    let id: Int
    var title: String
    var state: TaskState
    var createdAt: Date = .now
}

struct LogEntry: Identifiable, Equatable, Sendable {
    enum Channel: String, CaseIterable, Sendable {
        case thinking = "Model (thinking)"
        case client = "Client & Network"
        case progress = "Response progress"
        case commands = "Acknowledged commands"
    }

    let id = UUID()
    var time: Date = .now
    var channel: Channel
    var text: String
}

struct NoteFile: Identifiable, Equatable, Sendable {
    let id = UUID()
    var name: String
    var contents: String
    var isPermanentMemory: Bool = false
}

struct FeedbackDraft: Equatable, Sendable {
    var rating: Int? = nil
    var note: String = ""
    var sessionID: String? = nil
    var includeDiagnostics: Bool = true
}
