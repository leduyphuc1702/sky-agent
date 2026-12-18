import AppKit
import Foundation

struct SwarmAgentOutcome: Sendable {
    var id: String
    var status: String
    var summary: String
    var steps: Int
    var toolCalls: Int
    var duration: TimeInterval
    var error: String?
}

/// Runs all subagents concurrently on the MainActor. Each agent has its own
/// model history, window capture, AX outline, and executor. Network/vision
/// waits overlap across agents; foreground mouse/keyboard is serialized by
/// InputArbiter, while background AX actions never take focus.
@MainActor
final class SwarmRunner {
    let spec: SwarmSpec
    let configuration: LLMConfiguration
    let log: (String) -> Void

    init(spec: SwarmSpec, configuration: LLMConfiguration = LLMConfiguration(defaults: .standard), log: @escaping (String) -> Void) {
        self.spec = spec
        self.configuration = configuration
        self.log = log
    }

    func run() async -> [SwarmAgentOutcome] {
        let ids = spec.agents.map(\.id)
        let bus = SwarmBus(agentIDs: ids)
        let arbiter = InputArbiter()

        var seen = Set<String>()
        for agent in spec.agents {
            if !seen.insert(agent.id).inserted {
                return [SwarmAgentOutcome(id: agent.id, status: "error", summary: "", steps: 0, toolCalls: 0, duration: 0, error: "Duplicate agent id \(agent.id)")]
            }
        }
        guard !spec.agents.isEmpty else { return [] }

        let runtimes = spec.agents.enumerated().map { index, agentSpec in
            SwarmAgentRuntime(
                spec: agentSpec,
                allSpecs: spec.agents,
                colorIndex: index,
                client: DeployLLMClient(configuration: configuration),
                bus: bus,
                arbiter: arbiter,
                log: log
            )
        }
        var tasks: [Task<SwarmAgentOutcome, Never>] = []
        tasks.reserveCapacity(runtimes.count)
        for runtime in runtimes {
            tasks.append(Task { @MainActor in
                await runtime.run()
            })
        }
        var outcomes: [SwarmAgentOutcome] = []
        outcomes.reserveCapacity(tasks.count)
        for task in tasks {
            outcomes.append(await task.value)
        }
        return outcomes
    }
}

@MainActor
final class SwarmAgentRuntime {
    private let spec: SwarmAgentSpec
    private let allSpecs: [SwarmAgentSpec]
    private let colorIndex: Int
    private let client: DeployLLMClient
    private let bus: SwarmBus
    private let arbiter: InputArbiter
    private let log: (String) -> Void
    private let context = WindowContextService.shared

    private var target: DesktopWindow?
    private var executor: SwarmWindowExecutor?
    private var history: [[String: Any]] = []
    private var cursor = 0
    private var steps = 0
    private var totalToolCalls = 0
    private let startedAt = Date()

    init(
        spec: SwarmAgentSpec,
        allSpecs: [SwarmAgentSpec],
        colorIndex: Int,
        client: DeployLLMClient,
        bus: SwarmBus,
        arbiter: InputArbiter,
        log: @escaping (String) -> Void
    ) {
        self.spec = spec
        self.allSpecs = allSpecs
        self.colorIndex = colorIndex
        self.client = client
        self.bus = bus
        self.arbiter = arbiter
        self.log = log
    }

    private var id: String { spec.id }

    private func emit(_ message: String) {
        log("[\(id)] \(message)")
    }

    func run() async -> SwarmAgentOutcome {
        defer { bus.markFinished(agent: id) }
        do {
            try await prepare()
        } catch {
            emit("ERROR \(error.localizedDescription)")
            return outcome(status: "error", summary: "", error: error.localizedDescription)
        }

        let maxSteps = max(1, spec.maxSteps ?? 14)
        let effort = spec.effort ?? "low"
        let maxTokens = spec.maxTokens ?? 1800
        var consecutiveNoTool = 0
        var summaryText = ""
        var status = "max_steps"
        var lastError: String?

        while steps < maxSteps {
            if Task.isCancelled {
                status = "cancelled"
                lastError = "Cancelled"
                break
            }

            // Fresh window screenshot; only this agent's window is captured.
            let frame: ScreenCaptureFrame
            let axOutline: String?
            if let executor {
                do {
                    frame = try await executor.capture()
                    axOutline = executor.outline(mapping: frame.coordinateMapping)
                } catch {
                    status = "error"
                    lastError = "Capture failed: \(error.localizedDescription)"
                    emit("ERROR \(lastError ?? "")")
                    break
                }
            } else {
                // Coordinator-only agent (no window): text-only turn.
                frame = ScreenCaptureFrame(jpegData: Data(), pixelSize: .zero, screenBounds: .zero, capturedAt: Date())
                axOutline = nil
            }
            let mapping = frame.coordinateMapping

            let unread = bus.unread(for: id, after: cursor)
            if let last = unread.last {
                cursor = max(cursor, last.seq)
            }
            let promptBody = buildPrompt(
                step: steps + 1,
                unread: unread,
                outline: axOutline,
                othersFinished: bus.allOthersFinished(for: id)
            )
            compactImages(in: &history, keepRecent: 2)
            if !frame.jpegData.isEmpty {
                history.append(Self.userMessage(text: promptBody, jpegData: frame.jpegData))
            } else {
                history.append(["role": "user", "content": promptBody])
            }

            var request: [[String: Any]] = [["role": "system", "content": systemPrompt()]]
            request.append(contentsOf: history)

            emit("STEP \(steps + 1) model start\(frame.jpegData.isEmpty ? "" : " window=\(frame.pixelSize.width)x\(frame.pixelSize.height)")")
            let modelStart = Date()
            let completion: LLMCompletion
            do {
                completion = try await client.complete(
                    messages: request,
                    tools: SwarmToolCall.toolSchema,
                    reasoningEffort: effort,
                    maxTokens: maxTokens
                )
            } catch {
                status = "error"
                lastError = error.localizedDescription
                emit("ERROR model: \(error.localizedDescription)")
                break
            }
            let modelElapsed = Date().timeIntervalSince(modelStart)
            let ttft = completion.firstTokenLatency.map { String(format: "%.2f", $0) } ?? "nil"
            emit(String(
                format: "STEP %d model done in %.2fs ttft=%@ calls=%d finish=%@",
                steps + 1, modelElapsed, ttft, completion.toolCalls.count, completion.finishReason ?? "?"
            ))
            steps += 1

            if completion.toolCalls.isEmpty {
                let content = completion.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !content.isEmpty {
                    emit("TEXT \(content.replacingOccurrences(of: "\n", with: " | ").prefix(240))")
                    history.append(["role": "assistant", "content": content])
                    if consecutiveNoTool >= 1 {
                        summaryText = content
                        status = "done"
                        break
                    }
                }
                consecutiveNoTool += 1
                history.append([
                    "role": "user",
                    "content": "Respond with the swarm tool. Use action \"done\" with a summary when your task is complete, or \"collect\" if you are waiting for teammates."
                ])
                continue
            }
            consecutiveNoTool = 0

            history.append([
                "role": "assistant",
                "content": completion.content,
                "tool_calls": completion.toolCalls.map { call -> [String: Any] in
                    [
                        "id": call.id,
                        "type": "function",
                        "function": ["name": call.name, "arguments": call.arguments]
                    ]
                }
            ])

            var finishedNow = false
            var skippedAfterDone = false
            for (offset, rawCall) in completion.toolCalls.enumerated() {
                totalToolCalls += 1
                if skippedAfterDone {
                    appendToolResult(&history, id: rawCall.id, content: ["ok": false, "error": "Skipped: agent already finished in this batch."])
                    continue
                }
                let parsed: SwarmToolCall
                do {
                    parsed = try SwarmToolCall.parse(arguments: rawCall.arguments)
                    if ProcessInfo.processInfo.environment["SKY_SWARM_DEBUG"] == "1" {
                        emit("ARGS \(rawCall.arguments.replacingOccurrences(of: "\n", with: "\\n").prefix(320))")
                    }
                } catch {
                    emit("TOOL[\(offset + 1)] invalid: \(error.localizedDescription)")
                    appendToolResult(&history, id: rawCall.id, content: ["ok": false, "error": error.localizedDescription])
                    continue
                }

                if parsed.action == .done {
                    summaryText = parsed.summary ?? completion.content
                    status = "done"
                    finishedNow = true
                    skippedAfterDone = true
                    appendToolResult(&history, id: rawCall.id, content: ["ok": true, "detail": "Agent finished."])
                    emit("DONE \(summaryText.replacingOccurrences(of: "\n", with: " | ").prefix(240))")
                    continue
                }

                let result = await execute(parsed, mapping: mapping, hasWindow: executor != nil)
                appendToolResult(&history, id: rawCall.id, content: result)
            }
            if finishedNow { break }
        }

        if steps >= maxSteps && status == "max_steps" {
            lastError = "Reached max steps (\(maxSteps)) without done."
        }
        return outcome(status: status, summary: summaryText, error: lastError)
    }

    // MARK: Setup

    private func prepare() async throws {
        guard let windowSpec = spec.window else {
            emit("ROLE no window (coordination-only agent)")
            return
        }
        var resolved: DesktopWindow?
        // A window launched at the same time as the swarm may appear shortly.
        for attempt in 0..<40 {
            resolved = DesktopWindowCatalog.resolve(
                app: windowSpec.app,
                title: windowSpec.title,
                windowID: windowSpec.windowID
            )
            if resolved != nil { break }
            if attempt == 0 { emit("WAIT resolving window app=\(windowSpec.app ?? "*") title=\(windowSpec.title ?? "*")") }
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard let target = resolved else {
            throw SwarmToolCallError.invalidArguments(
                "Window not found for app=\(windowSpec.app ?? "*") title=\(windowSpec.title ?? "*") windowID=\(windowSpec.windowID.map(String.init) ?? "*")"
            )
        }
        self.target = target
        let executor = SwarmWindowExecutor(target: target, agentID: id, arbiter: arbiter, colorIndex: colorIndex) { [weak self] line in
            self?.emit(line)
        }
        self.executor = executor
        let axWindow = context.axWindow(for: target)
        emit("READY window=\(target.label) axWindow=\(axWindow == nil ? "unavailable" : "ok")")
    }

    // MARK: Prompting

    private func systemPrompt() -> String {
        let otherAgents = allSpecs.filter { $0.id != id }
        let team = allSpecs.map { member -> String in
            let role = member.role ?? "agent"
            let marker = member.id == id ? " [YOU]" : ""
            return "- \(member.id) (\(role))\(marker): \(member.task)"
        }.joined(separator: "\n")

        let windowLine: String
        if let target {
            windowLine = "Your window: \(target.label), frame \(Int(target.bounds.minX)),\(Int(target.bounds.minY)) \(Int(target.bounds.width))x\(Int(target.bounds.height)). You ONLY see and operate this window."
        } else {
            windowLine = "You have no target window; you only coordinate via messages."
        }

        let peers = otherAgents.isEmpty
            ? "No teammates."
            : "Teammates: " + otherAgents.map { "\($0.id) (\($0.role ?? "agent"))" }.joined(separator: ", ") + ". Send with to=\"<id>\" or \"*\". Teammates can be spelled by id."

        return """
        You are subagent "\(id)" (\(spec.role ?? "agent")) inside a parallel multi-window computer-use swarm. Multiple independent agents think and act at the same time on separate macOS windows. You are one of them.

        Your task: \(spec.task)

        Team roster:
        \(team)

        \(windowLine)
        \(peers)

        Generic computer control (no app-specific APIs or tools):
        - You receive a screenshot of your own window each turn plus an Accessibility outline when available. Coordinates (x, y) are in that screenshot's pixel space.
        - Actions: click, double_click, right_click, drag, scroll (dy>0 reveals content below), type, paste, key (shortcut tokens like ["cmd","s"], ["tab"], ["return"], ["down"]), wait, done.
        - Your window is automatically focused before foreground input actions. Because the machine has a single hardware pointer, another agent may use the machine between your actions; always re-read the latest screenshot and never assume focus or selection persisted.
        - Click the target field/cell first, then type or paste. Use replace:true to select-all-replace. Use key ["tab"]/["return"] to commit and move. `paste` inserts clipboard text (including multi-line TSV) using the normal paste shortcut.
        - Prefer background actions when the runtime reports them (ax:true or background:true); otherwise actions run briefly in the foreground.
        - `scroll` already waits for the viewport to settle (background AX, background arrow keys, or foreground smooth scroll). Do not add a separate wait after scroll unless you specifically need to wait for content that loads asynchronously after the scroll.

        Real-time coordination:
        - Send findings to teammates immediately with action "send": {action:"send", to:"<id or *>", kind:"short label", text:"concise message", data:{key:"value"}}. Do not wait until your whole task is done to share work a teammate can start now.
        - When you need work from a teammate or are idle, call {action:"collect", timeout:15}. It blocks until a new message addressed to you arrives or all other agents finish, and returns messages plus finished:true/false. Unread messages are also injected automatically before your next turn.
        - Do not call collect while you still have independent work to do. Keep messages short and structured. Deduplicate work using data you receive.
        - Only operate your own window. Never act on a teammate's window or send keys to another app.

        Efficiency:
        - Batch multiple predictable tool calls in ONE assistant turn (up to 12 calls). They execute in order and their results come back together.
        - For repeated structured work, group a batch before waiting on slow teammate updates; send updates as you get them.
        - For incremental tables or lists, write each new row/item exactly once at the next empty position as it arrives (append-only); do not re-paste or rewrite earlier rows every turn.
        - When your part is complete, call {action:"done", summary:"..."} with a concise summary (counts, what you sent/wrote, any unresolved items). If teammates are still working on parts you depend on, collect until finished:true before done.
        """
    }

    private func buildPrompt(step: Int, unread: [SwarmMessage], outline: String?, othersFinished: Bool) -> String {
        var parts: [String] = []
        if step == 1 {
            parts.append("Begin your task now. Your window screenshot is attached.")
        } else {
            parts.append("Step \(step). Fresh screenshot of your own window after the previous actions is attached.")
        }
        if !unread.isEmpty {
            let lines = unread.map { "seq=\($0.seq) from=\($0.from) kind=\($0.kind) text=\($0.text)" + ($0.data.isEmpty ? "" : " data=\($0.data)") }
            parts.append("New messages from teammates:\n" + lines.joined(separator: "\n"))
        } else if step > 1 {
            parts.append("No new teammate messages since your last turn.")
        }
        if othersFinished {
            parts.append("All other agents have finished. Complete any remaining actions and call done.")
        }
        if !outlineIsPresent(outline) {
            parts.append("Accessibility outline unavailable for this window; rely on the screenshot.")
        } else if let outline {
            parts.append("Accessibility outline of your window (coordinates in screenshot pixels):\n" + outline)
        }
        return parts.joined(separator: "\n\n")
    }

    private func outlineIsPresent(_ outline: String?) -> Bool {
        guard let outline else { return false }
        return !outline.isEmpty
    }

    // MARK: Tool execution

    private func execute(_ call: SwarmToolCall, mapping: CoordinateMapping, hasWindow: Bool) async -> [String: Any] {
        switch call.action {
        case .send:
            let to = call.to ?? "*"
            let text = call.text ?? ""
            let data = call.data ?? [:]
            if text.isEmpty && data.isEmpty {
                return ["ok": false, "error": "send requires text or data"]
            }
            let message = bus.send(from: id, to: to, kind: call.kind ?? "message", text: text, data: data)
            emit("SEND seq=\(message.seq) to=\(message.to) kind=\(message.kind) \(message.text.replacingOccurrences(of: "\n", with: " ").prefix(160))")
            var result = message.jsonObject
            result["ok"] = true
            return result

        case .collect:
            let timeout = min(max(call.timeout ?? 10, 0.1), 60)
            emit("COLLECT wait timeout=\(String(format: "%.1f", timeout))s")
            await bus.waitForActivity(agent: id, after: cursor, timeout: timeout)
            let unread = bus.unread(for: id, after: cursor)
            if let last = unread.last {
                cursor = max(cursor, last.seq)
            }
            let timedOut = unread.isEmpty && !bus.allOthersFinished(for: id)
            emit("COLLECT got=\(unread.count) timedOut=\(timedOut) finished=\(bus.allOthersFinished(for: id))")
            return [
                "ok": true,
                "messages": unread.map(\.jsonObject),
                "timed_out": timedOut,
                "finished": bus.allOthersFinished(for: id)
            ]

        case .wait:
            let seconds = min(max(call.seconds ?? 0.5, 0.05), 10.0)
            try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
            return ["ok": true, "detail": "Waited \(String(format: "%.2f", seconds))s"]

        case .done:
            return ["ok": true]

        default:
            guard hasWindow, let executor else {
                return ["ok": false, "error": "This agent has no target window for GUI actions."]
            }
            do {
                let result = try await executor.perform(call, mapping: mapping)
                if let ok = result["ok"] as? Bool, !ok {
                    emit("TOOL \(call.action.rawValue) FAILED \(result["detail"] ?? "")")
                } else if let detail = result["detail"] as? String {
                    let isAX = (result["ax"] as? Bool) == true
                    let isBackground = isAX || (result["background"] as? Bool) == true
                    let tag = isAX ? " [background AX]" : (isBackground ? " [background key]" : "")
                    emit("TOOL \(call.action.rawValue)\(tag) \(detail)")
                }
                return result
            } catch {
                emit("TOOL \(call.action.rawValue) ERROR \(error.localizedDescription)")
                return ["ok": false, "error": error.localizedDescription]
            }
        }
    }

    // MARK: History helpers

    private func appendToolResult(_ messages: inout [[String: Any]], id: String, content: [String: Any]) {
        let json: String
        if let data = try? JSONSerialization.data(withJSONObject: content),
           let string = String(data: data, encoding: .utf8) {
            json = string
        } else {
            json = "{\"ok\":false}"
        }
        messages.append([
            "role": "tool",
            "tool_call_id": id,
            "content": json
        ])
    }

    /// Replace old screenshot payloads with a short placeholder so long
    /// multi-turn runs do not grow image tokens without bound.
    private func compactImages(in messages: inout [[String: Any]], keepRecent: Int) {
        var imageMessageIndices: [Int] = []
        for (index, message) in messages.enumerated() {
            guard let content = message["content"] as? [[String: Any]] else { continue }
            if content.contains(where: { ($0["type"] as? String) == "image_url" }) {
                imageMessageIndices.append(index)
            }
        }
        let toCompact = imageMessageIndices.dropLast(max(0, keepRecent))
        for index in toCompact {
            guard var content = messages[index]["content"] as? [[String: Any]] else { continue }
            for itemIndex in content.indices {
                if (content[itemIndex]["type"] as? String) == "image_url" {
                    content[itemIndex] = ["type": "text", "text": "[earlier window screenshot omitted]"]
                }
            }
            messages[index]["content"] = content
        }
    }

    private static func userMessage(text: String, jpegData: Data) -> [String: Any] {
        [
            "role": "user",
            "content": [
                ["type": "text", "text": text],
                [
                    "type": "image_url",
                    "image_url": ["url": "data:image/jpeg;base64,\(jpegData.base64EncodedString())"]
                ]
            ]
        ]
    }

    private func outcome(status: String, summary: String, error: String? = nil) -> SwarmAgentOutcome {
        let duration = Date().timeIntervalSince(startedAt)
        return SwarmAgentOutcome(
            id: id,
            status: status,
            summary: summary,
            steps: steps,
            toolCalls: totalToolCalls,
            duration: duration,
            error: error
        )
    }
}
