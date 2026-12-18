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
    /// Facts the model saved with `remember`. Screenshots and old turns are
    /// dropped from the history, so this is where information it read
    /// (email contents, prices, names) survives until the task ends.
    private var rememberedFacts: [String] = []
    private var lastScrollLogAt: Date = .distantPast
    /// The keystroke or click that submits a task is itself user input; ignore
    /// input for a short grace period so it does not immediately pause the run.
    private var suppressUserActivityUntil: Date = .distantPast
    /// Most recent app other than SkyAgent that the user activated. Opening
    /// the composer activates SkyAgent, so the agent hands focus back to this
    /// app before it looks or types.
    private var lastExternalApp: NSRunningApplication?
    private var workspaceObserver: NSObjectProtocol?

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

        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() {
            lastExternalApp = front
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != getpid()
            else { return }
            MainActor.assumeIsolated {
                self?.lastExternalApp = app
            }
        }
    }

    /// Submitting from the composer makes SkyAgent the active app, so keys
    /// would land in the composer and the AX outline would be empty. Hand
    /// focus back to the app the user was working in.
    private func ensureTargetAppFrontmost() async {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid(),
              let target = lastExternalApp, !target.isTerminated
        else { return }
        NSApp.yieldActivation(to: target)
        target.activate()
        for _ in 0..<30 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier { return }
            try? await Task.sleep(for: .milliseconds(15))
        }
        onLog?(.progress, "Could not hand focus back to \(target.localizedName ?? "the target app").")
    }

    // MARK: Public control

    func start(title: String, reasoning: ReasoningEffort) {
        cancelPreview()
        cancelTaskOnly()
        ScreenAnnotationOverlay.shared.clear()
        isRunning = true
        phase = .agentActive
        lastUserActivityAt = nil
        episodeEvents = []
        typingBurstCount = 0
        pendingSummaryForModel = nil
        pendingSteering = []
        rememberedFacts = []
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
        let maxSteps = 50
        var consecutiveNoTool = 0
        var awaitingFirstScreenshot = true
        var lastBatchCount = 0
        var lastBatchAXVerified = false
        var lastBatchAllOK = true
        var lastUIChanged: Bool?
        var lastSignature = ""
        var repeatedSignatureCount = 0
        var stuckNote: String?
        var recentTurnKeys: [String] = []
        /// Compact log of every executed action. Old turns are trimmed from
        /// the message history, so this is the agent's long-term memory of
        /// what it already did.
        var progress: [String] = []
        var forcedNextEffort: String?
        var forcedNextMaxTokens: Int?
        let baseEffort = reasoning.deployReasoningEffort
        let maxBatch = 10

        while !Task.isCancelled && isRunning && step < maxSteps {
            let allowed = await waitForAgentActive()
            if !allowed || Task.isCancelled || !isRunning { return }
            await ensureTargetAppFrontmost()

            // Overlap the AX outline read (and the baseline digest used to
            // detect whether the batch changed anything) with ScreenCaptureKit
            // capture. The mapping only depends on the display bounds.
            let expectedMapping = ScreenCaptureService.expectedCoordinateMapping()
            let outlineTask: Task<(outline: String?, digest: String?), Never> = Task { @MainActor in
                guard let expectedMapping else { return (nil, nil) }
                let outline = AccessibilityService.shared.contextSummary(mapping: expectedMapping)
                return (outline, AccessibilityService.shared.stateDigest())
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
            let precomputed = await outlineTask.value
            let axOutline: String?
            if frame.coordinateMapping == expectedMapping {
                axOutline = precomputed.outline
            } else {
                axOutline = AccessibilityService.shared.contextSummary(mapping: frame.coordinateMapping)
            }
            let turnBaselineDigest = precomputed.digest

            // Adaptive effort: after a healthy batch (all calls ok and the UI
            // changed) the next step is usually a quick check, so it runs at
            // "none". Failures, an unchanged UI or repeated actions escalate
            // instead. A truncated turn with already-executed actions forces
            // an escalated next turn instead of retrying from the same state.
            let firstEffort: String
            let firstMaxTokens: Int
            if let forcedEffort = forcedNextEffort {
                firstEffort = forcedEffort
                firstMaxTokens = forcedNextMaxTokens ?? Self.maxTokens(for: forcedEffort)
                forcedNextEffort = nil
                forcedNextMaxTokens = nil
            } else if repeatedSignatureCount >= 1 || (stuckNote != nil && !lastBatchAllOK) {
                firstEffort = Self.escalatedEffort(baseEffort)
                firstMaxTokens = Self.maxTokens(for: firstEffort)
            } else {
                let isFastTurn = step > 0
                    && lastBatchAllOK
                    && lastUIChanged != false
                    && (lastBatchCount >= 2 || lastBatchAXVerified)
                    && (baseEffort == "low" || baseEffort == "medium")
                firstEffort = isFastTurn ? "none" : baseEffort
                firstMaxTokens = Self.maxTokens(for: firstEffort)
            }

            let promptText: String
            var resumedWithSummary = false
            if awaitingFirstScreenshot {
                awaitingFirstScreenshot = false
                promptText = "Task: \(title)\nTake the shortest reliable path. Batch every step you can predict from this screen; end the batch where you need to see a result first."
                onActivityTitleChange?("Looking at your screen")
            } else if let summary = pendingSummaryForModel {
                pendingSummaryForModel = nil
                promptText = summary
                resumedWithSummary = true
            } else if lastBatchCount > 1 {
                promptText = "Screenshot after your \(lastBatchCount) actions (taken once the UI settled). Check the result against the task, then continue — or call done if the task is verifiably complete."
            } else {
                promptText = "Screenshot after your last action (taken once the UI settled). Check the result against the task, then continue — or call done if the task is verifiably complete."
            }

            var promptBody = promptText
            if let note = stuckNote {
                promptBody += "\n" + note
                stuckNote = nil
            }
            if let steering = consumePendingSteeringText() {
                promptBody += steering
            }
            if step > 0 {
                promptBody += "\nTask reminder: \(title)"
            }
            // Everything after the marker is per-turn context that
            // compactHistory strips from older messages.
            promptBody += Self.axOutlineMarker
            if !rememberedFacts.isEmpty {
                promptBody += "Your notes (saved with remember; earlier screens are gone):\n"
                promptBody += Self.notesBlock(rememberedFacts) + "\n\n"
            }
            if !progress.isEmpty {
                let recent = progress.suffix(30)
                let omitted = progress.count - recent.count
                promptBody += "Progress so far (oldest first):\n"
                if omitted > 0 { promptBody += "(\(omitted) earlier actions omitted)\n" }
                promptBody += recent.joined(separator: "\n") + "\n\n"
            }
            promptBody += Self.openWindowsLine()
            if let axOutline {
                promptBody += "\n" + axOutline
            } else {
                promptBody += "\n(Accessibility outline unavailable; rely on the screenshot.)"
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
                let maxTokens = attempt == 0 ? firstMaxTokens : 4500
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
            var allOK = true
            var executedOpen = false
            // highlight / read_clipboard / remember / wait never touch the
            // target app, so a batch of only those needs no settle and no
            // "UI unchanged" hint.
            var touchedUI = false
            for entry in resultEntries {
                let ok = (entry.result["ok"] as? Bool) ?? false
                if !ok { allOK = false }
                if let parsed = try? AgentToolCall.parse(arguments: entry.call.arguments) {
                    if parsed.action == .done { continue }
                    if parsed.action == .open { executedOpen = true }
                    if ![.highlight, .readClipboard, .remember, .wait].contains(parsed.action) { touchedUI = true }
                    progress.append("\(step + 1). " + Self.progressLine(call: parsed, result: entry.result))
                }
            }
            if let summaryToFinish = batchState.summaryToFinish {
                completeTask(summary: summaryToFinish)
                return
            }

            // Let the UI finish reacting (page loads, sheets, animations) so
            // the next screenshot shows the result instead of a stale frame
            // that would cost another model turn.
            var uiChanged: Bool?
            if executedCount > 0, touchedUI, phase == .agentActive, isRunning {
                let settleStarted = Date()
                uiChanged = await executor.settleUI(
                    baseline: turnBaselineDigest,
                    maximumSeconds: executedOpen ? 0.8 : 1.5,
                    isInterrupted: { [weak self] in
                        guard let self else { return true }
                        return self.phase != .agentActive || !self.isRunning
                    }
                )
                if executedOpen { uiChanged = true }
                let settled = Date().timeIntervalSince(settleStarted)
                if settled > 0.15 {
                    onLog?(.progress, String(format: "UI settled in %.2fs%@", settled, uiChanged == false ? " · unchanged" : ""))
                }
            }

            // Stuck detection: the same plan twice, or a batch that left the
            // UI untouched, gets an explicit hint and a higher effort.
            let signature = historyCalls.map { Self.callSignature($0.arguments) }.joined(separator: "|")
            if !signature.isEmpty, signature == lastSignature {
                repeatedSignatureCount += 1
            } else {
                repeatedSignatureCount = 0
            }
            lastSignature = signature
            // Cycle detection: A→B→A→B (open item / go back) never repeats a
            // turn verbatim, so compare targets (AX element when known)
            // across a window of recent turns.
            let turnKey = Self.turnTargetKey(resultEntries.map { ($0.call.arguments, $0.result) })
            recentTurnKeys.append(turnKey)
            if recentTurnKeys.count > 8 { recentTurnKeys.removeFirst() }
            let cycleHits = turnKey.isEmpty ? 0 : recentTurnKeys.filter { $0 == turnKey }.count
            if cycleHits >= 3 {
                repeatedSignatureCount = max(repeatedSignatureCount, 1)
                onLog?(.progress, "Loop detected: same target \(cycleHits)× in the last \(recentTurnKeys.count) turns")
                stuckNote = "Warning: you are going in a loop — you have done this same action \(cycleHits) times in the last \(recentTurnKeys.count) turns. Earlier screenshots are discarded, so anything you only looked at is gone. If you are reading items, save what you learned with remember before navigating away, then move on to the next unread item or finish. Do not reopen items that are already in your notes."
            } else if repeatedSignatureCount >= 1 {
                stuckNote = "Warning: you just repeated exactly the same actions as the previous turn. They are not working — choose a different approach (another element, a keyboard shortcut, scrolling, the open action, or escape to dismiss an overlay)."
            } else if !allOK {
                stuckNote = "Some actions failed (see tool results). Do not retry them unchanged."
            } else if uiChanged == false, executedCount > 0 {
                stuckNote = "Note: the UI did not change after your last actions. Verify on the screenshot; if nothing happened, try a different approach instead of repeating."
            }

            if partialContinuation {
                pendingSummaryForModel = "Your previous response hit max_tokens after \(executedCount) action(s) executed. A fresh screenshot is attached; continue the remaining task without repeating completed actions."
                forcedNextEffort = Self.escalatedEffort(usedEffort)
                forcedNextMaxTokens = 4500
                lastBatchCount = executedCount
                lastBatchAXVerified = anyAXVerified
                lastBatchAllOK = allOK
                lastUIChanged = uiChanged
                step += 1
                continue
            }

            if executedCount > 1 || historyCalls.count > 1 {
                onLog?(.progress, "Batch: \(executedCount)/\(historyCalls.count) actions executed\(anyAXVerified ? " · AX verified" : "").")
            }
            lastBatchCount = executedCount
            lastBatchAXVerified = anyAXVerified
            lastBatchAllOK = allOK
            lastUIChanged = uiChanged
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

        if call.action == .remember {
            let fact = (call.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fact.isEmpty else {
                state.resultByIndex[item.index] = ["ok": false, "error": "remember needs text."]
                return
            }
            rememberedFacts.append(fact.count > 1_500 ? String(fact.prefix(1_500)) + "…" : fact)
            state.resultByIndex[item.index] = ["ok": true, "action": "remember", "result": "Saved note #\(rememberedFacts.count)."]
            state.executedCount += 1
            onLog?(.commands, "Remembered \(fact.count) characters (\(rememberedFacts.count) notes) · \(call.activityLabel)")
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
                let logged = call.action == .readClipboard
                    ? "Read \(outcome.detail.count) characters from the clipboard"
                    : outcome.detail
                onLog?(.commands, "\(logged) · \(label)\(unchanged)")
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
            onLog?(.progress, "User input detected (\(monitor.lastTrigger)). Paused to watch.")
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
        You are SkyAgent, a capable and fast agent that operates the user's Mac to get real work done in any app: browsers and websites, Finder and files, Mail/Messages/Zalo/Slack, Office/Pages/Numbers, Notes, System Settings, developer tools, and so on.
        Task: \(taskTitle)
        Today is \(Self.todayString()).

        Every turn you get a 1280px-wide screenshot (coordinates are screenshot pixels, origin top-left), a list of open windows, an Accessibility (AX) outline of the frontmost window (app, window title, page URL, keyboard focus, then visible controls and text with exact coordinates; open menus first), and a progress log of the actions you already took.

        ACTIONS — call the computer tool 1-10 times per turn; calls run in order:
        - open: text = app name ("Safari", "Notes", "System Settings"), bundle id, URL ("https://…", or a bare domain like "youtube.com"), or file/folder path. Optional "app" opens a URL/file in a specific app ("Google Chrome"). Launches or activates it and waits until it is frontmost. Much faster and more reliable than Spotlight, the Dock or Launchpad.
        - click / double_click / right_click at (x, y); optional modifiers ["cmd","shift","option","ctrl"] (cmd-click multi-select, shift-click range).
        - type: types text into the focused field (the field you just clicked, or the one a shortcut opened). Clicking a field then typing works in one batch. Use "\\n" inside text only when you really want Return.
        - key: one shortcut per call, e.g. ["cmd","l"], ["cmd","a"], ["return"], ["tab"], ["escape"], ["down"], ["cmd","shift","g"].
        - scroll at (x, y) by dy pixels (positive = down; ~600 ≈ one screen). Scroll over the content you want to move.
        - drag (x,y → x2,y2), hold (seconds), move (hover to reveal), wait (seconds ≤5, only for visible loading that outlasts the automatic settle).
        - highlight: draw a red mark on the user's screen to point something out — a ring around (x, y), or a box from (x, y) to (x2, y2) — with an optional short label in text. Use it when the user asks you to show, find, point out, mark up or compare things on screen; it does not touch the app. Marks stay ~20 s; you cannot see them in screenshots.
        - read_clipboard: returns the clipboard's text in the tool result. To read long content exactly (an email body, an article, a document), click into it → cmd+a → cmd+c → read_clipboard, instead of scrolling and reading screenshots.
        - remember: text = facts you will need later (who/what/when/action needed, numbers, links). Only the newest screenshot is kept and old turns are dropped, so anything you only looked at is forgotten once you navigate away; your notes are shown again every turn. Remember in the same batch as the navigation that leaves the page.
        - done: summary; must be the last call.

        HOW TO WORK
        1. Orient first: which app/window is frontmost, what has keyboard focus, what's on screen. Prefer coordinates from the AX outline (exact centers) over estimating from pixels; use the screenshot for layout, icons and anything the outline lacks.
        2. Take the shortest reliable path, and batch every step whose outcome you can predict from the current screen (e.g. open → click field → type → return; cmd+l → type URL → return). End the batch where the next step depends on something you cannot see yet: a page that must load, search results, a menu or dialog that will open, a list that will change. After each batch the UI is allowed to settle and you get a fresh screenshot — check it actually did what you expected.
        3. Keyboard first: cmd+l address bar, cmd+t new tab, cmd+w close tab, cmd+[ back, cmd+f find in page, cmd+a / c / v / x / z, cmd+s save, cmd+n new, cmd+, settings, cmd+q quit, cmd+tab switch apps, tab / shift+tab between fields, return submits, escape closes popovers. Replace text in a field: click it → cmd+a → type.
        4. Web: go to sites directly (open the URL, or cmd+l → URL → return) instead of clicking through search engines. To search the web open "https://www.google.com/search?q=<url-encoded query>". On a site, use its own search box. Click links/buttons from the AX outline. Dismiss cookie banners and popups first.
        5. Finding things: if what you need is not visible, use search (app search field, cmd+f, Finder search, Spotlight), or scroll and look again. Never click coordinates of things you cannot see.
        6. Files: Finder cmd+shift+g → path → return goes to any folder; open a file with the open action and its path. Save dialogs: cmd+shift+g sets the folder, the name field is focused.
        7. Reading: when the task needs information, read it from the AX outline text and the screenshot. Scroll for more if needed. Copy/paste (cmd+c, cmd+v) to move text between apps instead of retyping long text.
        8. Collecting from many items (emails, messages, search results): work from the list first — the AX outline of a mail list usually has sender, subject and snippet for every row, so remember the relevant rows straight from it. Open an item only when the snippet is not enough, remember its gist, then go to the next unread one; never reopen an item already in your notes. Then write the result where the task asks.
        9. Accounts: if the task names an account and the site shows another one, switch directly by URL rather than through account menus — Gmail: open "https://mail.google.com/mail/u/?authuser=<email>", then reuse the /u/N/ it lands on for searches, e.g. "https://mail.google.com/mail/u/N/#search/newer_than%3A1d" (search by URL instead of typing into the search box).

        FINISHING
        - Call done only when the result is visible on screen or confirmed by tool results, and the summary must say what you actually observed. For questions / lookups, put the answer you read in the summary. Never invent results, numbers or confirmations.
        - Put done in the same batch only for trivially certain work whose result you can compute yourself (e.g. typing an expression into Calculator and pressing return). For navigation, loading, search, saving, sending or any unknown dialog, look at the result first.
        - Blocked (login, password, 2FA, CAPTCHA, payment, missing permission, or an ambiguous request)? Call done explaining exactly what you need from the user. Never guess passwords or personal data.
        - Before irreversible or outward-facing actions the user did not clearly ask for (deleting files, purchasing, sending a message/email, posting publicly, changing security settings), stop and ask in done's summary. If the task explicitly asks for it, go ahead.

        RECOVERY
        - Tool results report ok/error, ax_fast, ax_element and state_changed; you will also be told when the UI did not change. If something failed or nothing changed, do not repeat it unchanged: try a different element, a keyboard shortcut, scrolling, the open action, or escape to close an overlay.
        - Unexpected dialogs, alerts, popups, update prompts: handle them first (usually dismiss/cancel unless they are part of the task).
        - The wrong app/window is in front: use open (or cmd+tab / click its window) before typing — keystrokes always go to the frontmost app.
        - Lost? Re-read the progress log and the current screen, then re-plan.
        - The user may take over at any time; you will be told what they did. Live voice instructions override the earlier plan.

        STYLE
        - Put a short present-participle "intent" (2-5 words, e.g. "Opening Gmail") on the first call of each batch.
        - Keep reasoning brief and decisive. Write done's summary in the user's language (Vietnamese if the task is in Vietnamese).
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
                "description": "Control the Mac desktop. Return 1-10 computer tool calls per turn to batch predictable actions (they execute in order); coordinates are in the attached screenshot's pixel space. Use open for apps, URLs and files. Call done (last) only once the result is verified or trivially certain.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "action": [
                            "type": "string",
                            "enum": [
                                "open", "click", "double_click", "right_click", "drag", "hold", "scroll",
                                "type", "key", "move", "wait", "highlight", "read_clipboard", "remember", "done"
                            ],
                            "description": "The action to perform."
                        ],
                        "app": ["type": "string", "description": "For open: app to open the URL/file with (optional)."],
                        "x": ["type": "integer", "description": "X coordinate in screenshot pixels."],
                        "y": ["type": "integer", "description": "Y coordinate in screenshot pixels."],
                        "x2": ["type": "integer", "description": "Drag end / highlight box corner X coordinate in screenshot pixels."],
                        "y2": ["type": "integer", "description": "Drag end / highlight box corner Y coordinate in screenshot pixels."],
                        "text": ["type": "string", "description": "Text to type (type), the app name / URL / path to open (open), the facts to keep (remember), or the label shown next to a highlight."],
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

    static let axOutlineMarker = "\n\nScreen context (Accessibility; coordinates in screenshot pixels):\n"

    /// Output budget per reasoning effort. Reasoning tokens count against
    /// max_tokens, and a truncated turn costs a full extra round trip, so the
    /// budget is generous; unused budget costs nothing.
    static func maxTokens(for effort: String) -> Int {
        switch effort {
        case "none": return 1200
        case "low": return 2000
        case "medium": return 3200
        default: return 4500
        }
    }

    static func todayString() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEEE, yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    /// On-screen windows of other apps, front to back, so the model knows
    /// what is open beyond the frontmost window.
    static func openWindowsLine(limit: Int = 8) -> String {
        let windows = DesktopWindowCatalog.list(includeOffscreen: false)
        guard !windows.isEmpty else { return "Open windows: none" }
        let items = windows.prefix(limit).map { window -> String in
            let title = WindowContextService.clean(window.title, limit: 60)
            return title.isEmpty ? window.appName : "\(window.appName) — \"\(title)\""
        }
        let more = windows.count > limit ? " | +\(windows.count - limit) more" : ""
        return "Open windows (front to back): " + items.joined(separator: " | ") + more
    }

    /// Identity of a call for repeat detection (ignores the intent label).
    static func callSignature(_ arguments: String) -> String {
        guard let call = try? AgentToolCall.parse(arguments: arguments) else { return arguments }
        let x = call.x.map { String(Int($0 / 8)) } ?? ""
        let y = call.y.map { String(Int($0 / 8)) } ?? ""
        return [call.action.rawValue, x, y, call.text ?? "", (call.keys ?? []).joined(separator: "+"), call.dy.map { String(Int($0)) } ?? ""]
            .joined(separator: ",")
    }

    /// What a turn navigated to, for loop detection: clicks/opens/typing by
    /// AX element (or coarse position), ignoring scrolls, keys and waits.
    /// Turns that read or saved information made progress and yield "".
    static func turnTargetKey(_ entries: [(arguments: String, result: [String: Any])]) -> String {
        var parts: [String] = []
        for entry in entries {
            guard let call = try? AgentToolCall.parse(arguments: entry.arguments) else { continue }
            switch call.action {
            case .readClipboard, .remember, .done:
                return ""
            case .click, .doubleClick, .rightClick:
                if let element = entry.result["ax_element"] as? String, !element.isEmpty {
                    parts.append("\(call.action.rawValue):\(element.prefix(80))")
                } else {
                    parts.append("\(call.action.rawValue):\(Int((call.x ?? 0) / 40)),\(Int((call.y ?? 0) / 40))")
                }
            case .open:
                parts.append("open:\(call.text ?? "")")
            case .type:
                parts.append("type:\(call.text ?? "")")
            default:
                continue
            }
        }
        return parts.joined(separator: "|")
    }

    /// The remembered notes, newest kept when they outgrow the budget.
    static func notesBlock(_ facts: [String], budget: Int = 10_000) -> String {
        var kept: [String] = []
        var used = 0
        for (index, fact) in facts.enumerated().reversed() {
            let line = "#\(index + 1) \(fact)"
            if used + line.count > budget, !kept.isEmpty { break }
            kept.append(line)
            used += line.count
        }
        let omitted = facts.count - kept.count
        return (omitted > 0 ? "(\(omitted) older notes omitted)\n" : "") + kept.reversed().joined(separator: "\n")
    }

    /// One line of the progress log, in screenshot coordinates.
    static func progressLine(call: AgentToolCall, result: [String: Any]) -> String {
        var action: String
        func at() -> String {
            guard let x = call.x, let y = call.y else { return "" }
            return " (\(Int(x)), \(Int(y)))"
        }
        switch call.action {
        case .click, .doubleClick, .rightClick, .move, .hold:
            let mods = (call.modifiers ?? []).isEmpty ? "" : " +" + (call.modifiers ?? []).joined(separator: "+")
            action = call.action.rawValue + at() + mods
        case .drag:
            action = "drag" + at() + " → (\(Int(call.x2 ?? 0)), \(Int(call.y2 ?? 0)))"
        case .scroll:
            action = "scroll dy=\(Int(call.dy ?? 0))" + at()
        case .type:
            let text = (call.text ?? "").replacingOccurrences(of: "\n", with: "⏎")
            action = "type \"\(text.count > 60 ? String(text.prefix(59)) + "…" : text)\""
        case .key:
            action = "key " + (call.keys ?? []).joined(separator: "+")
        case .open:
            action = "open \"\(call.text ?? "")\"" + (call.app.map { " in \($0)" } ?? "")
        case .highlight:
            action = "highlight" + at() + (call.text.map { " \"\($0)\"" } ?? "")
        case .readClipboard:
            let chars = (result["result"] as? String)?.count ?? 0
            action = "read_clipboard (\(chars) chars)"
        case .remember:
            let text = call.text ?? ""
            action = "remember \"\(text.count > 50 ? String(text.prefix(49)) + "…" : text)\""
        case .wait:
            action = "wait \(call.seconds ?? 0.5)s"
        case .done:
            action = "done"
        }
        if let element = result["ax_element"] as? String, !element.isEmpty {
            action += " [\(element.count > 40 ? String(element.prefix(39)) + "…" : element)]"
        }
        if let intent = call.intent?.trimmingCharacters(in: .whitespacesAndNewlines), !intent.isEmpty {
            action = "\(intent): " + action
        }
        let ok = (result["ok"] as? Bool) ?? false
        if ok {
            if call.action == .open, let detail = result["result"] as? String {
                return action + " → " + detail
            }
            if (result["state_changed"] as? Bool) == false {
                return action + " → ok (no visible change)"
            }
            return action + " → ok"
        }
        let error = (result["error"] as? String) ?? "failed"
        return action + " → FAILED: " + error
    }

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
                    updated["text"] = String(text[..<markerRange.lowerBound]) + "\n[earlier screen context omitted]"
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
