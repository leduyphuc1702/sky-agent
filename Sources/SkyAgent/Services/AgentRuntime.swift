import AppKit
import CoreGraphics
import Foundation

/// Live snapshot of the model's streamed output for the current turn.
struct AgentStreamSnapshot: Equatable, Sendable {
    var reasoning: String = ""
    var content: String = ""
    var intent: String?
    var isStreaming: Bool = true

    var logText: String {
        var parts: [String] = []
        let reasoning = reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        let content = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reasoning.isEmpty { parts.append(reasoning) }
        if !content.isEmpty { parts.append(content) }
        return parts.joined(separator: "\n")
    }
}

/// One complete tool call released from the SSE stream so the local executor
/// can start before the model has finished the rest of the batch.
private struct StreamedToolEvent: Sendable {
    let index: Int
    let call: LLMToolCall
}

@MainActor
private final class StreamedBatchState {
    var resultByIndex: [Int: [String: Any]] = [:]
    var seenCount = 0
    var executedCount = 0
    var anyAXVerified = false
    var summaryToFinish: String?
    var skipReason: String?
    var aborted = false
}

/// Runs a real agent task: screenshot → Deploy model tool call → visible
/// pointer action → verify → repeat. Shares the Mac with the user by pausing
/// on physical input, watching until the user has been idle for the configured
/// delay, showing a 3-second countdown, then resuming (or resuming immediately
/// when the user asks).
@MainActor
final class AgentRuntime {
    let monitor: UserActivityMonitor
    let cursor: AgentCursorController
    let captureService: ScreenCaptureService
    let executor: AgentActionExecutor
    let settings: SettingsStore

    // MARK: UI callbacks (wired by AppModel)

    var onPhaseChange: ((TakeoverPhase) -> Void)?
    var onActivityTitleChange: ((String?) -> Void)?
    var onLog: ((LogEntry.Channel, String) -> Void)?
    var onFinish: ((String?) -> Void)?
    var onNotice: ((ComposerNotice) -> Void)?
    var onUserTyping: ((Int) -> Void)?
    /// Live streamed reasoning / content / partial action intent for the
    /// current model turn (called on the main actor).
    var onStreamUpdate: ((AgentStreamSnapshot) -> Void)?
    /// The current streamed turn ended (completed, failed, or cancelled).
    var onStreamEnd: (() -> Void)?

    var ignoredRectsProvider: (() -> [CGRect])? {
        didSet { monitor.ignoredRectsProvider = ignoredRectsProvider }
    }

    /// Optional model override (used by the CLI harness for A/B benchmarks).
    var configurationOverride: LLMConfiguration?

    // MARK: State

    private(set) var isRunning = false
    private(set) var phase: TakeoverPhase = .idle

    private var task: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var previewToken = UUID()

    private var lastUserActivityAt: Date?
    private var episodeEvents: [UserInputEvent] = []
    private var typingBurstCount = 0
    private var pendingSummaryForModel: String?
    private var pendingSteering: [String] = []
    private var lastScrollLogAt: Date = .distantPast
    /// The keystroke or click that submits a task is itself user input; ignore
    /// input for a short grace period so it does not immediately pause the run.
    private var suppressUserActivityUntil: Date = .distantPast

    init(settings: SettingsStore? = nil) {
        let settings = settings ?? SettingsStore.shared
        self.settings = settings
        let cursor = AgentCursorController()
        self.cursor = cursor
        self.executor = AgentActionExecutor(cursor: cursor)
        self.captureService = ScreenCaptureService()
        let monitor = UserActivityMonitor()
        self.monitor = monitor
        monitor.onActivity = { [weak self] in
            self?.handleUserActivity()
        }
        monitor.onEvent = { [weak self] event in
            self?.handleUserInputEvent(event)
        }
        monitor.start()
    }

    // MARK: Public control

    func start(title: String, reasoning: ReasoningEffort) {
        cancelPreview()
        cancelTaskOnly()
        isRunning = true
        phase = .agentActive
        lastUserActivityAt = nil
        episodeEvents = []
        typingBurstCount = 0
        pendingSummaryForModel = nil
        pendingSteering = []
        lastScrollLogAt = .distantPast
        suppressUserActivityUntil = Date().addingTimeInterval(0.6)
        onPhaseChange?(phase)
        onActivityTitleChange?("Looking at your screen")
        monitor.retryStartIfNeeded()

        let configuration = configurationOverride ?? LLMConfiguration(defaults: .standard)
        let client = DeployLLMClient(configuration: configuration)
        task = Task { @MainActor [weak self] in
            await self?.runLoop(title: title, reasoning: reasoning, client: client)
        }
    }

    func stop() {
        let wasActive = isRunning || phase != .idle
        cancelTaskOnly()
        isRunning = false
        phase = .idle
        if wasActive {
            onPhaseChange?(.idle)
        }
        episodeEvents = []
        typingBurstCount = 0
        pendingSummaryForModel = nil
        pendingSteering = []
        lastUserActivityAt = nil
    }

    /// Queue a live voice instruction from the user. It is attached to the
    /// next model turn (steering while the agent works).
    func steer(_ instruction: String) {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isRunning else { return }
        pendingSteering.append(trimmed)
        if pendingSteering.count > 5 {
            pendingSteering.removeFirst(pendingSteering.count - 5)
        }
        onLog?(.progress, "Voice instruction queued: \(trimmed)")
    }

    func resumeNow() {
        guard isRunning else { return }
        switch phase {
        case .watchingUser, .countdown:
            onLog?(.progress, "Resume requested by user.")
            resumeAutomatically()
        case .idle, .agentActive:
            break
        }
    }

    func previewCursor() {
        guard !isRunning else {
            onLog?(.progress, "Preview Agent Cursor is only available while no task is running.")
            return
        }
        cancelPreview()
        let token = UUID()
        previewToken = token
        let cursor = self.cursor
        previewTask = Task { @MainActor [weak self] in
            await cursor.preview { [weak self] in
                self?.previewToken != token
            }
            guard let self, self.previewToken == token else { return }
            self.previewTask = nil
        }
    }

    func cancelPreview() {
        previewToken = UUID()
        previewTask?.cancel()
        previewTask = nil
    }

    func shutdown() {
        cancelPreview()
        cancelTaskOnly()
        isRunning = false
        phase = .idle
        cursor.cleanup()
        monitor.stop()
    }

    // MARK: Task lifecycle

    private func cancelTaskOnly() {
        task?.cancel()
        task = nil
        idleTask?.cancel()
        idleTask = nil
        countdownTask?.cancel()
        countdownTask = nil
        executor.releaseAllButtons()
        cursor.cleanup()
    }

    private func completeTask(summary: String?) {
        task = nil
        idleTask?.cancel()
        idleTask = nil
        countdownTask?.cancel()
        countdownTask = nil
        isRunning = false
        phase = .idle
        pendingSteering = []
        onPhaseChange?(.idle)
        executor.releaseAllButtons()
        cursor.cleanup()
        if let summary, !summary.isEmpty {
            onLog?(.progress, "Task complete: \(summary)")
        }
        onFinish?(summary)
    }

    private func failTask(message: String, notice: ComposerNotice?) {
        onLog?(.progress, message)
        if let notice {
            onNotice?(notice)
        }
        completeTask(summary: nil)
    }

    // MARK: Agent loop

    private func runLoop(title: String, reasoning: ReasoningEffort, client: DeployLLMClient) async {
        let configuration = client.configuration
        var messages = buildInitialMessages(taskTitle: title)
        let tools = Self.computerTools
        var step = 0
        let maxSteps = 30
        var consecutiveNoTool = 0
        var awaitingFirstScreenshot = true
        var lastBatchCount = 0
        var lastBatchAXVerified = false
        var forcedNextEffort: String?
        var forcedNextMaxTokens: Int?
        let baseEffort = reasoning.deployReasoningEffort
        let maxBatch = 10

        while !Task.isCancelled && isRunning && step < maxSteps {
            let allowed = await waitForAgentActive()
            if !allowed || Task.isCancelled || !isRunning { return }

            // Overlap the AX outline read with ScreenCaptureKit capture. The
            // mapping only depends on the display bounds and target width.
            let expectedMapping = ScreenCaptureService.expectedCoordinateMapping()
            let outlineTask: Task<String?, Never> = Task { @MainActor in
                guard let expectedMapping else { return nil }
                return AccessibilityService.shared.contextSummary(mapping: expectedMapping)
            }
            let frame: ScreenCaptureFrame
            do {
                frame = try await captureService.capture(excludingOwnWindows: true, showsCursor: false)
            } catch {
                outlineTask.cancel()
                if Task.isCancelled || !isRunning { return }
                let notice = permissionNotice(for: error)
                failTask(message: "Screen capture failed: \(error.localizedDescription)", notice: notice)
                return
            }
            if Task.isCancelled || !isRunning {
                outlineTask.cancel()
                return
            }
            if phase != .agentActive {
                outlineTask.cancel()
                continue
            }
            let precomputedOutline = await outlineTask.value
            let axOutline: String?
            if frame.coordinateMapping == expectedMapping {
                axOutline = precomputedOutline
            } else {
                axOutline = AccessibilityService.shared.contextSummary(mapping: frame.coordinateMapping)
            }

            // Adaptive fast turn: after a batch (or an AX-verified action) the
            // next step is usually a simple verify/done; run it at "none"
            // reasoning effort with fewer max_tokens and escalate on truncation.
            // A truncated turn with already-executed actions forces an
            // escalated next turn instead of retrying from the same state.
            let firstEffort: String
            let firstMaxTokens: Int
            if let forcedEffort = forcedNextEffort {
                firstEffort = forcedEffort
                firstMaxTokens = forcedNextMaxTokens ?? 1400
                forcedNextEffort = nil
                forcedNextMaxTokens = nil
            } else {
                let isFastTurn = step > 0
                    && (lastBatchCount >= 2 || lastBatchAXVerified)
                    && (baseEffort == "low" || baseEffort == "medium")
                firstEffort = isFastTurn ? "none" : baseEffort
                firstMaxTokens = isFastTurn ? 900 : 1400
            }

            let promptText: String
            var resumedWithSummary = false
            if awaitingFirstScreenshot {
                awaitingFirstScreenshot = false
                promptText = "Task: \(title)\nIf every step is determinable from this screen, return the complete sequence of actions with done as the last call in this one batch."
                onActivityTitleChange?("Looking at your screen")
            } else if let summary = pendingSummaryForModel {
                pendingSummaryForModel = nil
                promptText = summary
                resumedWithSummary = true
            } else if lastBatchCount > 1 {
                promptText = "Screenshot and results after your \(lastBatchCount) actions. Continue the task, or call done if it is complete."
            } else {
                promptText = "Screenshot after your last action. Continue the task, or call done if it is complete."
            }

            var promptBody = promptText
            if let steering = consumePendingSteeringText() {
                promptBody += steering
            }
            if let axOutline {
                promptBody += "\n\nAccessibility outline of the frontmost app (coordinates in screenshot pixels):\n" + axOutline
            }
            if resumedWithSummary {
                onActivityTitleChange?("Continuing…")
            }

            Self.trimHistory(&messages)
            Self.compactHistory(&messages)
            messages.append(Self.userMessage(text: promptBody, jpegData: frame.jpegData))

            onLog?(
                .client,
                "POST /chat/completions · step \(step + 1) · \(configuration.model) · \(Int(frame.pixelSize.width))×\(Int(frame.pixelSize.height)) JPEG · effort \(firstEffort) · \(messages.count - 1) history msgs"
            )
            onActivityTitleChange?("Thinking…")

            var streamReasoning = ""
            var streamContent = ""
            var streamIntent: String?
            var streamToolName: String?
            var streamArgs: [Int: String] = [:]
            var didStream = false
            var lastEmitAt: TimeInterval = 0

            func emitStream(force: Bool = false) {
                let now = Date().timeIntervalSinceReferenceDate
                guard force || now - lastEmitAt > 0.07 else { return }
                lastEmitAt = now
                didStream = true
                onStreamUpdate?(AgentStreamSnapshot(
                    reasoning: streamReasoning,
                    content: streamContent,
                    intent: streamIntent,
                    isStreaming: true
                ))
            }

            var streamedCallsByIndex: [Int: LLMToolCall] = [:]
            let (toolEventStream, toolEventContinuation) = AsyncStream<StreamedToolEvent>.makeStream()
            let batchState = StreamedBatchState()
            let batchConsumer = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.consumeStreamedBatch(
                    toolEventStream,
                    state: batchState,
                    mapping: frame.coordinateMapping,
                    maxBatch: maxBatch
                )
            }
            var partialContinuation = false

            var attempt = 0
            var completion: LLMCompletion
            var usedEffort = firstEffort
            var usedMaxTokens = firstMaxTokens
            while true {
                let effort = attempt == 0 ? firstEffort : Self.escalatedEffort(firstEffort)
                let maxTokens = attempt == 0 ? firstMaxTokens : 2400
                usedEffort = effort
                usedMaxTokens = maxTokens
                if attempt > 0 {
                    streamReasoning = ""
                    streamContent = ""
                    streamIntent = nil
                    streamToolName = nil
                    streamArgs = [:]
                    didStream = false
                    lastEmitAt = 0
                    onStreamEnd?()
                    onLog?(.progress, "Step \(step + 1) response was truncated at max_tokens; retrying with effort \(effort), max_tokens \(maxTokens).")
                }
                do {
                    completion = try await client.complete(
                        messages: messages,
                        tools: tools,
                        reasoningEffort: effort,
                        maxTokens: maxTokens,
                        onToolCallReady: { index, call in
                            streamedCallsByIndex[index] = call
                            toolEventContinuation.yield(StreamedToolEvent(index: index, call: call))
                        }
                    ) { progress in
                        switch progress.kind {
                        case .reasoning:
                            streamReasoning += progress.delta
                            emitStream()
                        case .content:
                            streamContent += progress.delta
                            emitStream()
                        case .toolCall(let index, let name):
                            if let name, streamToolName == nil {
                                streamToolName = name
                            }
                            if !progress.delta.isEmpty {
                                streamArgs[index, default: ""] += progress.delta
                            }
                            let previousIntent = streamIntent
                            if streamIntent == nil,
                               let firstArgs = streamArgs[0] ?? streamArgs.keys.sorted().first.flatMap({ streamArgs[$0] }) {
                                streamIntent = Self.partialToolIntent(from: firstArgs)
                            }
                            emitStream(force: streamIntent != previousIntent)
                        }
                    }
                } catch is CancellationError {
                    batchState.aborted = true
                    toolEventContinuation.finish()
                    await batchConsumer.value
                    onStreamEnd?()
                    return
                } catch {
                    batchState.aborted = true
                    toolEventContinuation.finish()
                    await batchConsumer.value
                    onStreamEnd?()
                    if Task.isCancelled || !isRunning { return }
                    let message = error.localizedDescription
                    failTask(
                        message: "Model request failed: \(message)",
                        notice: ComposerNotice(
                            icon: "exclamationmark.triangle.fill",
                            label: "Model request failed: \(message)",
                            actionTitle: nil,
                            isDismissible: true,
                            style: .error
                        )
                    )
                    return
                }
                if Task.isCancelled || !isRunning {
                    batchState.aborted = true
                    toolEventContinuation.finish()
                    await batchConsumer.value
                    onStreamEnd?()
                    return
                }

                let truncated = completion.finishReason == "length"
                    && (completion.toolCalls.isEmpty || completion.toolCalls.contains { !Self.isJSONObject($0.arguments) })
                if truncated && attempt == 0 && streamedCallsByIndex.isEmpty {
                    attempt += 1
                    continue
                }
                if truncated && !streamedCallsByIndex.isEmpty {
                    // Some complete calls already started executing while the
                    // response streamed. Keep those effects and continue on a
                    // fresh screen instead of replaying from the old state.
                    partialContinuation = true
                    onLog?(.progress, "Step \(step + 1) hit max_tokens after \(streamedCallsByIndex.count) complete tool call(s); keeping their results and escalating the next turn.")
                } else if truncated {
                    onLog?(.progress, "Step \(step + 1) is still truncated after retry; continuing with the partial response.")
                }
                break
            }

            onStreamEnd?()
            toolEventContinuation.finish()
            await batchConsumer.value
            if let usage = completion.usage {
                let ttft = completion.firstTokenLatency.map { String(format: "TTFT %.2fs · ", $0) } ?? ""
                let cached = usage.cachedTokens > 0 ? ", \(usage.cachedTokens) cached" : ""
                onLog?(
                    .progress,
                    "Step \(step + 1): \(usage.totalTokens) tokens (\(usage.promptTokens) prompt\(cached) / \(usage.completionTokens) completion, \(usage.reasoningTokens) reasoning) · \(ttft)\(String(format: "%.2f", completion.latency))s · effort \(usedEffort) · max_tokens \(usedMaxTokens)"
                )
            } else {
                let ttft = completion.firstTokenLatency.map { String(format: "TTFT %.2fs · ", $0) } ?? ""
                onLog?(.progress, "Step \(step + 1): response in \(String(format: "%.2f", completion.latency))s · \(ttft)effort \(usedEffort)")
            }

            let reasoningText = completion.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
            let contentText = completion.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !didStream {
                // Fallback when nothing was streamed (e.g. non-streaming proxy).
                if !reasoningText.isEmpty {
                    onLog?(.thinking, reasoningText)
                }
                if !contentText.isEmpty {
                    onLog?(.thinking, contentText)
                }
            }

            if completion.toolCalls.isEmpty {
                if !contentText.isEmpty {
                    messages.append(["role": "assistant", "content": contentText])
                    if consecutiveNoTool >= 1 {
                        completeTask(summary: contentText)
                        return
                    }
                }
                consecutiveNoTool += 1
                messages.append([
                    "role": "user",
                    "content": "Please respond with a computer tool call (or action \"done\" with a summary if the task is complete)."
                ])
                step += 1
                continue
            }
            consecutiveNoTool = 0

            let emittedCalls = streamedCallsByIndex.sorted { $0.key < $1.key }
            let historyCalls: [LLMToolCall]
            var resultEntries: [(call: LLMToolCall, result: [String: Any])] = []
            if partialContinuation {
                historyCalls = emittedCalls.map(\.value)
                for (index, call) in emittedCalls {
                    resultEntries.append((
                        call,
                        batchState.resultByIndex[index] ?? ["ok": false, "error": "Skipped: model stream was incomplete."]
                    ))
                }
            } else {
                historyCalls = completion.toolCalls
                var emittedByID: [String: Int] = [:]
                for (index, call) in emittedCalls {
                    emittedByID[call.id] = index
                }
                for raw in completion.toolCalls {
                    if let index = emittedByID[raw.id] ?? emittedCalls.first(where: {
                        $0.value.name == raw.name && $0.value.arguments == raw.arguments
                    })?.key, let result = batchState.resultByIndex[index] {
                        resultEntries.append((raw, result))
                        continue
                    }
                    if phase != .agentActive || Task.isCancelled || !isRunning {
                        resultEntries.append((raw, ["ok": false, "error": "Blocked or interrupted by user input."]))
                    } else {
                        do {
                            _ = try AgentToolCall.parse(arguments: raw.arguments)
                            resultEntries.append((raw, ["ok": false, "error": "Skipped: model stream ended before this call was complete."]))
                        } catch {
                            resultEntries.append((raw, ["ok": false, "error": error.localizedDescription]))
                        }
                    }
                }
            }

            let assistantMessage: [String: Any] = [
                "role": "assistant",
                "content": completion.content,
                "tool_calls": historyCalls.map { call -> [String: Any] in
                    [
                        "id": call.id,
                        "type": "function",
                        "function": [
                            "name": call.name,
                            "arguments": call.arguments
                        ]
                    ]
                }
            ]
            messages.append(assistantMessage)
            for entry in resultEntries {
                appendToolResult(&messages, id: entry.call.id, content: entry.result)
            }

            let executedCount = batchState.executedCount
            let anyAXVerified = batchState.anyAXVerified
            if let summaryToFinish = batchState.summaryToFinish {
                completeTask(summary: summaryToFinish)
                return
            }

            if partialContinuation {
                pendingSummaryForModel = "Your previous response hit max_tokens after \(executedCount) action(s) executed. A fresh screenshot is attached; continue the remaining task without repeating completed actions."
                forcedNextEffort = Self.escalatedEffort(usedEffort)
                forcedNextMaxTokens = 2400
                lastBatchCount = executedCount
                lastBatchAXVerified = anyAXVerified
                step += 1
                continue
            }

            if executedCount > 1 || historyCalls.count > 1 {
                onLog?(.progress, "Batch: \(executedCount)/\(historyCalls.count) actions executed\(anyAXVerified ? " · AX verified" : "").")
            }
            lastBatchCount = executedCount
            lastBatchAXVerified = anyAXVerified
            step += 1
        }

        if step >= maxSteps, !Task.isCancelled, isRunning {
            failTask(
                message: "Agent stopped after \(maxSteps) steps.",
                notice: ComposerNotice(
                    icon: "exclamationmark.triangle.fill",
                    label: "Stopped after \(maxSteps) steps",
                    actionTitle: nil,
                    isDismissible: true,
                    style: .notice
                )
            )
        }
    }

    /// Consume tool calls released from the SSE stream in order. A single-call
    /// turn waits for the stream to close so it keeps full-glide / digest
    /// behavior; once a second call proves this is a batch, calls execute
    /// immediately while the rest of the plan is still streaming.
    private func consumeStreamedBatch(
        _ stream: AsyncStream<StreamedToolEvent>,
        state: StreamedBatchState,
        mapping: CoordinateMapping,
        maxBatch: Int
    ) async {
        var pending: [StreamedToolEvent] = []
        var batchStarted = false
        for await event in stream {
            if !batchStarted {
                pending.append(event)
                guard pending.count >= 2 else { continue }
                batchStarted = true
                for item in pending {
                    state.seenCount += 1
                    await executeStreamedCall(
                        item,
                        state: state,
                        mapping: mapping,
                        maxBatch: maxBatch,
                        fastBatch: true
                    )
                }
                pending.removeAll()
            } else {
                state.seenCount += 1
                await executeStreamedCall(
                    event,
                    state: state,
                    mapping: mapping,
                    maxBatch: maxBatch,
                    fastBatch: true
                )
            }
        }
        if !batchStarted {
            for item in pending {
                state.seenCount += 1
                await executeStreamedCall(
                    item,
                    state: state,
                    mapping: mapping,
                    maxBatch: maxBatch,
                    fastBatch: false
                )
            }
        }
    }

    private func executeStreamedCall(
        _ item: StreamedToolEvent,
        state: StreamedBatchState,
        mapping: CoordinateMapping,
        maxBatch: Int,
        fastBatch: Bool
    ) async {
        if state.seenCount > maxBatch {
            let reason = state.skipReason.map { "Skipped: \($0)." }
                ?? "Skipped: batch limit is \(maxBatch) actions per turn."
            state.resultByIndex[item.index] = ["ok": false, "error": reason]
            return
        }
        if state.aborted {
            state.resultByIndex[item.index] = ["ok": false, "error": "Skipped: model stream failed."]
            state.skipReason = "model stream failed"
            return
        }
        if let reason = state.skipReason {
            state.resultByIndex[item.index] = ["ok": false, "error": "Skipped: \(reason)."]
            return
        }
        if phase != .agentActive || Task.isCancelled || !isRunning {
            state.resultByIndex[item.index] = ["ok": false, "error": "Blocked or interrupted by user input."]
            state.skipReason = "interrupted by user input"
            return
        }

        let raw = item.call
        let call: AgentToolCall
        do {
            call = try AgentToolCall.parse(arguments: raw.arguments)
        } catch {
            state.resultByIndex[item.index] = ["ok": false, "error": error.localizedDescription]
            onLog?(.commands, "Invalid action: \(error.localizedDescription)")
            state.skipReason = "previous action was invalid"
            return
        }

        if call.action == .done {
            let summary = call.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            state.resultByIndex[item.index] = ["ok": true, "action": "done"]
            state.summaryToFinish = summary.isEmpty ? "Task complete." : summary
            state.skipReason = "task finished"
            return
        }

        let label = call.activityLabel
        onActivityTitleChange?(label)
        do {
            let outcome = try await executor.perform(
                call,
                mapping: mapping,
                isInterrupted: { [weak self] in
                    guard let self else { return true }
                    return self.phase != .agentActive || !self.isRunning || state.aborted
                },
                fastBatch: fastBatch
            )
            if outcome.interrupted {
                state.resultByIndex[item.index] = ["ok": false, "error": "Blocked or interrupted by user input."]
                onLog?(.commands, "Blocked or interrupted by user input.")
                state.skipReason = "interrupted by user input"
            } else {
                var result: [String: Any] = [
                    "ok": true,
                    "action": call.action.rawValue,
                    "result": outcome.detail
                ]
                result["ax_fast"] = outcome.axFastPath
                if let changed = outcome.stateChanged {
                    result["state_changed"] = changed
                }
                if let element = outcome.axElement {
                    result["ax_element"] = element
                }
                state.resultByIndex[item.index] = result
                state.executedCount += 1
                if outcome.axFastPath { state.anyAXVerified = true }
                let unchanged = outcome.stateChanged == false ? " (AX state unchanged)" : ""
                onLog?(.commands, "\(outcome.detail) · \(label)\(unchanged)")
            }
        } catch {
            state.resultByIndex[item.index] = ["ok": false, "error": error.localizedDescription]
            onLog?(.commands, "Action failed: \(error.localizedDescription)")
            state.skipReason = "previous action failed"
        }
    }

    private func waitForAgentActive() async -> Bool {
        while !Task.isCancelled && isRunning {
            if phase == .agentActive { return true }
            try? await Task.sleep(for: .milliseconds(80))
        }
        return false
    }

    // MARK: Shared-control / takeover state machine

    private func handleUserActivity() {
        guard isRunning else { return }
        let now = Date()
        if now < suppressUserActivityUntil { return }
        lastUserActivityAt = now
        switch phase {
        case .agentActive:
            phase = .watchingUser
            countdownTask?.cancel()
            countdownTask = nil
            cursor.yieldToUser()
            onPhaseChange?(phase)
            onActivityTitleChange?("Watching what you do")
            onLog?(.progress, "User input detected. Paused to watch.")
            startIdleMonitor()
        case .countdown:
            countdownTask?.cancel()
            countdownTask = nil
            phase = .watchingUser
            onPhaseChange?(phase)
            onActivityTitleChange?("Watching what you do")
            onLog?(.progress, "Resume cancelled by user input.")
            startIdleMonitor()
        case .watchingUser:
            break
        case .idle:
            break
        }
    }

    private func handleUserInputEvent(_ event: UserInputEvent) {
        guard isRunning else { return }
        if Date() < suppressUserActivityUntil { return }
        let x = Int(event.location.x.rounded())
        let y = Int(event.location.y.rounded())
        switch event.kind {
        case .leftClick(let count):
            typingBurstCount = 0
            if count >= 2 {
                onLog?(.progress, "User double-clicked at (\(x), \(y))")
            } else {
                onLog?(.progress, "User clicked at (\(x), \(y))")
            }
        case .rightClick:
            typingBurstCount = 0
            onLog?(.progress, "User right-clicked at (\(x), \(y))")
        case .drag(let start, let end):
            typingBurstCount = 0
            onLog?(
                .progress,
                "User dragged from (\(Int(start.x.rounded())), \(Int(start.y.rounded()))) to (\(Int(end.x.rounded())), \(Int(end.y.rounded())))"
            )
        case .scroll:
            typingBurstCount = 0
            let now = Date()
            if now.timeIntervalSince(lastScrollLogAt) > 0.6 {
                lastScrollLogAt = now
                onLog?(.progress, "User scrolled at (\(x), \(y))")
            }
        case .typing(let count):
            typingBurstCount += count
            onUserTyping?(typingBurstCount)
        case .keyCombo(let combo):
            typingBurstCount = 0
            onLog?(.progress, "User pressed \(combo)")
        }
        episodeEvents.append(event)
        if episodeEvents.count > 400 {
            episodeEvents.removeFirst(episodeEvents.count - 400)
        }
    }

    private func startIdleMonitor() {
        guard idleTask == nil else { return }
        idleTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isRunning, self.phase == .watchingUser else { return }
                let delay = Self.userIdleDelaySeconds()
                let anchor = self.lastUserActivityAt ?? Date()
                let remaining = delay - Date().timeIntervalSince(anchor)
                if remaining <= 0 {
                    self.idleTask = nil
                    self.beginCountdown()
                    return
                }
                let slice = min(max(remaining, 0.05), 0.25)
                try? await Task.sleep(for: .milliseconds(Int(slice * 1000)))
            }
        }
    }

    private func beginCountdown() {
        guard isRunning, phase == .watchingUser else { return }
        let seconds = Self.takeoverCountdownSeconds()
        if seconds <= 0 {
            resumeAutomatically()
            return
        }
        countdownTask?.cancel()
        phase = .countdown(seconds)
        onPhaseChange?(phase)
        onLog?(.progress, "Resuming in \(seconds)s…")
        countdownTask = Task { @MainActor [weak self] in
            var remaining = seconds
            while remaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.isRunning else { return }
                guard case .countdown = self.phase else { return }
                remaining -= 1
                if remaining > 0 {
                    self.phase = .countdown(remaining)
                    self.onPhaseChange?(self.phase)
                    self.onLog?(.progress, "Resuming in \(remaining)s…")
                } else {
                    self.resumeAutomatically()
                }
            }
        }
    }

    private func resumeAutomatically() {
        guard isRunning else { return }
        countdownTask?.cancel()
        countdownTask = nil
        idleTask?.cancel()
        idleTask = nil
        if let summary = buildEpisodeSummary() {
            pendingSummaryForModel = summary
        }
        episodeEvents.removeAll()
        typingBurstCount = 0
        phase = .agentActive
        onPhaseChange?(phase)
        onActivityTitleChange?("Continuing…")
        onLog?(.progress, "Agent resumed.")
    }

    private func buildEpisodeSummary() -> String? {
        guard !episodeEvents.isEmpty else { return nil }
        var lines: [String] = []
        var typingTotal = 0
        var scrollTotal = 0.0
        var scrollLocation: CGPoint?
        var extraActions = 0

        func append(_ line: String) {
            if lines.count < 12 {
                lines.append(line)
            } else {
                extraActions += 1
            }
        }
        func flushTyping() {
            guard typingTotal > 0 else { return }
            append("- typed \(typingTotal) character\(typingTotal == 1 ? "" : "s")")
            typingTotal = 0
        }
        func flushScroll() {
            guard abs(scrollTotal) > 0.01 else { return }
            let x = Int((scrollLocation?.x ?? 0).rounded())
            let y = Int((scrollLocation?.y ?? 0).rounded())
            append("- scrolled \(Int(scrollTotal.rounded())) at (\(x), \(y))")
            scrollTotal = 0
            scrollLocation = nil
        }

        for event in episodeEvents {
            let x = Int(event.location.x.rounded())
            let y = Int(event.location.y.rounded())
            switch event.kind {
            case .leftClick(let count):
                flushTyping()
                flushScroll()
                append(count >= 2 ? "- double-clicked at (\(x), \(y))" : "- clicked at (\(x), \(y))")
            case .rightClick:
                flushTyping()
                flushScroll()
                append("- right-clicked at (\(x), \(y))")
            case .drag(let start, let end):
                flushTyping()
                flushScroll()
                append("- dragged from (\(Int(start.x.rounded())), \(Int(start.y.rounded()))) to (\(Int(end.x.rounded())), \(Int(end.y.rounded())))")
            case .scroll(let dy):
                flushTyping()
                scrollTotal += dy
                scrollLocation = event.location
            case .typing(let count):
                flushScroll()
                typingTotal += count
            case .keyCombo(let combo):
                flushTyping()
                flushScroll()
                append("- pressed \(combo)")
            }
        }
        flushTyping()
        flushScroll()

        guard !lines.isEmpty || extraActions > 0 else { return nil }
        if extraActions > 0 {
            lines.append("- …and \(extraActions) more action\(extraActions == 1 ? "" : "s")")
        }
        return """
        The user interacted with the Mac while you were paused. What the user did:
        \(lines.joined(separator: "\n"))
        The current screen is attached. Continue the task, adapting to what the user changed.
        """
    }

    // MARK: Defaults helpers

    private static func userIdleDelaySeconds() -> Double {
        let value = (UserDefaults.standard.object(forKey: SettingsStore.Keys.userIdleDelaySeconds) as? NSNumber)?.doubleValue ?? 6.0
        return max(0.5, value)
    }

    private static func takeoverCountdownSeconds() -> Int {
        let value = (UserDefaults.standard.object(forKey: SettingsStore.Keys.takeoverCountdownSeconds) as? NSNumber)?.intValue ?? 3
        return max(0, min(30, value))
    }

    // MARK: Prompt / tools

    private func buildInitialMessages(taskTitle: String) -> [[String: Any]] {
        var system = """
        You are SkyAgent, a fast desktop agent that controls the user's Mac from screenshots and the computer tool.
        Task: \(taskTitle)
        Each turn you receive a 1280px-wide screenshot JPEG plus, when available, an Accessibility outline of the frontmost app (labelled controls with coordinates in screenshot pixels, display values and visible text). Coordinates are screenshot pixels, origin top-left.

        Actions (return 1-10 computer calls per turn):
        - click / double_click / right_click: click at (x, y); optional "modifiers": ["cmd" | "shift" | "option" | "ctrl"] for modifier-clicks.
        - drag: press at (x, y) and drag smoothly to (x2, y2); optional seconds (default 0.55, max 2.5) and modifiers.
        - hold: hold the left mouse button at (x, y) for seconds (default 0.8, max 5).
        - scroll: smooth scroll at (x, y) by dy pixels; positive dy scrolls down.
        - type: type text into the focused field; the executor focuses the field you just clicked or waits for the field a shortcut opened.
        - key: press a keyboard shortcut, e.g. ["cmd", "space"], ["cmd", "a"], ["cmd", "c"], ["cmd", "v"], ["return"], ["tab"], ["escape"].
        - move: move the pointer to (x, y).
        - wait: wait for the UI to settle (seconds, max 5); use only when the UI is visibly loading.
        - done: finish the task with a short summary; must be the last call.

        Speed rules — finish in as few turns as possible:
        - Keyboard first: prefer shortcuts and typing over menu clicks. cmd+space opens Spotlight, then type the app name and press return. cmd+a selects all, so a following type replaces it. cmd+c/cmd+v copy/paste, cmd+z undo, cmd+s save, cmd+f find, cmd+n new, cmd+tab switch apps, tab moves between fields, return confirms.
        - Type instead of clicking many controls: when the task is entering a short expression/text and confirming (e.g. Calculator: click the window once if needed, type "12*34", press return), do that instead of pressing individual on-screen buttons. After clicking any text field you can immediately type or send shortcuts; batch click → key → type → return when predictable. Use modifier-clicks (cmd-click to multi-select, shift-click for a range, option-drag to copy).
        - Fast single-shot: your batch MUST end with done whenever every target is visible or in the AX outline and the remaining steps are deterministic (replacing text and saving, arithmetic, toggling a known control, clicking a visible app icon). Do not spend a second turn confirming deterministic work: compute the result yourself and put it in done's summary in the same batch. Only omit done when a genuinely unknown screen or result must be inspected first.
        - Predictable sheets: standard macOS sheets opened by a shortcut have a fixed follow-up (new folder cmd+shift+n → type name → return, save cmd+s, go-to-folder cmd+shift+g → type path → return). Include that follow-up and done in the same batch instead of waiting to inspect the sheet.
        - Otherwise batch 1-5 predictable calls without done, then inspect the next screenshot/outline. Do not add wait between click/key/type: focus synchronization is automatic. Use wait only for real loading transitions.
        - Put "intent" (2-5 words) on the first call of a batch; omit it on repeated calls to save tokens.

        Rules:
        - Prefer the Accessibility outline's labels and coordinates for exact targets; use the screenshot for context.
        - Results include ax_fast, ax_element and (for single actions) state_changed. state_changed:false can simply mean focus or selection changed; check the new screenshot before repeating an action. Batched calls are verified together on the next screenshot/AX digest.
        - Do not repeat a failing action; try another approach.
        - The user may interrupt at any time; you will pause, see what they did, and resume on the updated screen. Adapt your plan.
        - Live voice instructions override the earlier plan if they conflict.
        - If the user speaks or writes in Vietnamese, write the done summary in Vietnamese.
        - When the task is complete, call the computer tool with action "done" and a short summary.
        """
        let defaults = UserDefaults.standard
        if let custom = defaults.string(forKey: SettingsStore.Keys.systemPrompt)?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            system += "\n\nAdditional user instructions:\n\(custom)"
        }
        if let memory = defaults.string(forKey: SettingsStore.Keys.permanentMemoryText)?.trimmingCharacters(in: .whitespacesAndNewlines), !memory.isEmpty {
            system += "\n\nPermanent memory about the user:\n\(memory)"
        }
        return [["role": "system", "content": system]]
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

    private static let computerTools: [[String: Any]] = [
        [
            "type": "function",
            "function": [
                "name": "computer",
                "description": "Control the Mac desktop. Return 1-10 computer tool calls per turn to batch predictable actions (they execute in order); coordinates are in the attached screenshot's pixel space. For deterministic tasks, include done as the last call of the same batch instead of waiting for another turn.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "action": [
                            "type": "string",
                            "enum": [
                                "click", "double_click", "right_click", "drag", "hold", "scroll",
                                "type", "key", "move", "wait", "done"
                            ],
                            "description": "The action to perform."
                        ],
                        "x": ["type": "integer", "description": "X coordinate in screenshot pixels."],
                        "y": ["type": "integer", "description": "Y coordinate in screenshot pixels."],
                        "x2": ["type": "integer", "description": "Drag end X coordinate in screenshot pixels."],
                        "y2": ["type": "integer", "description": "Drag end Y coordinate in screenshot pixels."],
                        "text": ["type": "string", "description": "Text to type for the type action."],
                        "keys": [
                            "type": "array",
                            "items": ["type": "string"],
                            "description": "Keys for a shortcut, e.g. [\"cmd\", \"space\"] or [\"return\"]."
                        ],
                        "modifiers": [
                            "type": "array",
                            "items": ["type": "string"],
                            "description": "Optional modifier keys held during click/drag, e.g. [\"cmd\"] or [\"shift\"]."
                        ],
                        "dy": ["type": "integer", "description": "Pixels to scroll; positive scrolls down, negative scrolls up."],
                        "seconds": ["type": "number", "description": "Seconds for wait (only when UI is loading), drag duration, or hold duration."],
                        "summary": ["type": "string", "description": "Short task summary for the done action."],
                        "intent": ["type": "string", "description": "Short present-participle activity label, 2-5 words, e.g. 'Opening Settings'. Optional on repeated batch calls."]
                    ],
                    "required": ["action"]
                ]
            ]
        ]
    ]

    // MARK: History compaction / streaming helpers

    static let axOutlineMarker = "\n\nAccessibility outline of the frontmost app (coordinates in screenshot pixels):\n"

    /// Keep only the newest screenshot and Accessibility outline in the
    /// request: older user messages keep their text/task summary but swap the
    /// base64 image and stale AX outline for short placeholders.
    static func compactHistory(_ messages: inout [[String: Any]]) {
        for index in messages.indices where (messages[index]["role"] as? String) == "user" {
            guard let content = messages[index]["content"] as? [[String: Any]] else { continue }
            let hasImage = content.contains(where: { ($0["type"] as? String) == "image_url" })
            let hasOutline = content.contains { item in
                (item["type"] as? String) == "text"
                    && ((item["text"] as? String)?.contains(axOutlineMarker) ?? false)
            }
            guard hasImage || hasOutline else { continue }
            let compacted = content.map { item -> [String: Any] in
                if (item["type"] as? String) == "image_url" {
                    return ["type": "text", "text": "[earlier screenshot omitted]"]
                }
                if (item["type"] as? String) == "text",
                   let text = item["text"] as? String,
                   let markerRange = text.range(of: Self.axOutlineMarker) {
                    var updated = item
                    updated["text"] = String(text[..<markerRange.lowerBound]) + "\n[earlier accessibility outline omitted]"
                    return updated
                }
                return item
            }
            messages[index]["content"] = compacted
        }
    }

    /// Trim old turns while preserving assistant tool-call / tool-result
    /// pairing: the kept window always starts at an assistant message.
    static func trimHistory(_ messages: inout [[String: Any]], maxNonSystem: Int = 24) {
        let nonSystemCount = messages.reduce(0) { $0 + (($1["role"] as? String) == "system" ? 0 : 1) }
        guard nonSystemCount > maxNonSystem else { return }
        var dropCount = nonSystemCount - maxNonSystem
        var cut = 0
        while cut < messages.count, dropCount > 0 || (messages[cut]["role"] as? String) == "system" {
            if (messages[cut]["role"] as? String) != "system" {
                dropCount -= 1
            }
            cut += 1
        }
        // Never start the kept window with a tool result or a placeholder user
        // message: advance to the next assistant turn boundary.
        while cut < messages.count, (messages[cut]["role"] as? String) != "assistant" {
            cut += 1
        }
        guard cut > 0, cut < messages.count else { return }
        let systemMessages = messages.filter { ($0["role"] as? String) == "system" }
        messages = systemMessages + Array(messages[cut...])
    }

    static func isJSONObject(_ string: String) -> Bool {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data)
        else { return false }
        return object is [String: Any]
    }

    static func escalatedEffort(_ effort: String) -> String {
        switch effort {
        case "none": return "medium"
        case "low": return "medium"
        case "medium": return "high"
        default: return "high"
        }
    }

    static func partialToolIntent(from arguments: String) -> String? {
        for key in ["intent", "summary"] {
            if let value = partialJSONString(key: key, in: arguments) {
                return value
            }
        }
        return nil
    }

    /// Extract a (possibly still streaming) JSON string value for `key`.
    static func partialJSONString(key: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "\"\(key)\"\\s*:\\s*\"") else { return nil }
        let nsText = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: nsText.length)) else {
            return nil
        }
        let rest = nsText.substring(from: match.range.location + match.range.length)
        var result = ""
        var escaped = false
        for character in rest {
            if escaped {
                switch character {
                case "n", "r", "t": result.append(" ")
                default: result.append(character)
                }
                escaped = false
                continue
            }
            if character == "\\" {
                escaped = true
                continue
            }
            if character == "\"" {
                break
            }
            result.append(character)
        }
        let cleaned = result
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(48))
    }

    private func consumePendingSteeringText() -> String? {
        guard !pendingSteering.isEmpty else { return nil }
        let lines = pendingSteering.map { "- \($0)" }.joined(separator: "\n")
        pendingSteering.removeAll()
        return "\n\nLive voice instruction from the user (follow it now; it overrides the earlier plan if in conflict):\n\(lines)"
    }

    private func permissionNotice(for error: Error) -> ComposerNotice? {
        if let captureError = error as? ScreenCaptureService.CaptureError {
            switch captureError {
            case .permissionDenied:
                return ComposerNotice(
                    icon: "exclamationmark.triangle.fill",
                    label: "Screen Recording permission is required",
                    actionTitle: "Open Settings",
                    isDismissible: true,
                    style: .error
                )
            default:
                return nil
            }
        }
        return nil
    }
}
