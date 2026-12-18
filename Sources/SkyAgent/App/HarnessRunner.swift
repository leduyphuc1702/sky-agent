import AppKit
import CoreGraphics
import Foundation

/// Developer CLI harness for repeatable end-to-end task measurements:
/// `SkyAgent --run-task "Open Calculator and compute 17 * 23"`.
@MainActor
enum HarnessRunner {
    static func shouldRun(arguments: [String]) -> Bool {
        arguments.contains("--run-task")
    }

    static func shouldRunSpeakTest(arguments: [String]) -> Bool {
        arguments.contains("--speak-test")
    }

    static func shouldRunAction(arguments: [String]) -> Bool {
        arguments.contains("--run-action")
    }

    static func shouldRunActions(arguments: [String]) -> Bool {
        arguments.contains("--run-actions")
    }

    static func shouldRunAXState(arguments: [String]) -> Bool {
        arguments.contains("--ax-state")
    }

    static func shouldRunAXOutline(arguments: [String]) -> Bool {
        arguments.contains("--ax-outline")
    }

    /// Read-only: print the model's screen context for the frontmost window
    /// with timings, plus how `open` would resolve each extra argument:
    /// `SkyAgent --ax-outline Safari youtube.com`.
    static func runAXOutline(arguments: [String]) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let a11y = AccessibilityService.shared
        print("AX_OUTLINE trusted=\(a11y.isTrusted) targetPID=\(a11y.targetPID ?? -1)")
        print(AgentRuntime.openWindowsLine())
        if let mapping = ScreenCaptureService.expectedCoordinateMapping() {
            for pass in 1...2 {
                let started = Date()
                let outline = a11y.contextSummary(mapping: mapping)
                let outlineTime = Date().timeIntervalSince(started)
                let digestStarted = Date()
                let digest = a11y.stateDigest()
                let digestTime = Date().timeIntervalSince(digestStarted)
                print(String(format: "PASS %d outline=%.3fs chars=%d digest=%.3fs %@", pass, outlineTime, outline?.count ?? 0, digestTime, digest ?? "nil"))
                if pass == 2 { print(outline ?? "(nil)") }
            }
        }
        if let index = arguments.firstIndex(of: "--ax-outline") {
            for target in arguments[(index + 1)...] where !target.hasPrefix("-") {
                let resolved = AgentActionExecutor.explicitURL(from: target)?.absoluteString
                    ?? AgentActionExecutor.applicationURL(named: target)?.path
                    ?? AgentActionExecutor.domainURL(from: target)?.absoluteString
                    ?? "NOT FOUND"
                print("OPEN \(target) -> \(resolved)")
            }
        }
        exit(0)
    }

    static func shouldRunComposerLayout(arguments: [String]) -> Bool {
        arguments.contains("--composer-layout")
    }

    /// Lay out the composer in an invisible panel, type into it, and print the
    /// geometry of the glass, editor and panel after each step.
    static func runComposerLayout() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let model = AppModel()
        let controller = ComposerPanelController(model: model)
        controller.configure()
        model.composer.form = .expanded
        controller.panel.alphaValue = 0
        controller.panel.orderFrontRegardless()

        func pump(_ seconds: TimeInterval = 0.4) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
            controller.panel.contentView?.layoutSubtreeIfNeeded()
        }
        func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for sub in view.subviews { if let found = scrollView(in: sub) { return found } }
            return nil
        }
        // SKY_SNAPSHOT_DIR=/tmp/x briefly shows the panel and captures it per step.
        let snapshotDir = ProcessInfo.processInfo.environment["SKY_SNAPSHOT_DIR"]
        if snapshotDir != nil { controller.panel.alphaValue = 1 }
        func report(_ label: String) {
            pump()
            let panel = controller.panel
            let host = panel.contentView!
            if let snapshotDir {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                process.arguments = ["-x", "-o", "-l\(panel.windowNumber)", "\(snapshotDir)/\(label).png"]
                try? process.run()
                process.waitUntilExit()
            }
            guard let scroll = scrollView(in: host), let text = scroll.documentView else {
                print("\(label): no editor")
                return
            }
            let scrollInHost = scroll.convert(scroll.bounds, to: host)
            let textInHost = text.convert(text.bounds, to: host)
            print(String(
                format: "%@ panel=%.0fx%.0f host=%.0fx%.0f editor=(y%.0f h%.0f) text=(y%.0f h%.0f) clips=%d",
                label, panel.frame.width, panel.frame.height, host.frame.width, host.frame.height,
                scrollInHost.minY, scrollInHost.height, textInHost.minY, textInHost.height,
                scroll.contentView.clipsToBounds ? 1 : 0
            ))
        }

        report("empty")
        guard let editor = scrollView(in: controller.panel.contentView!)?.documentView as? NSTextView else { exit(1) }
        controller.panel.makeFirstResponder(editor)
        for (index, line) in ["4", "23", "34", "#@%", "five", "six", "seven"].enumerated() {
            if index > 0 { editor.insertNewlineIgnoringFieldEditor(nil) }
            editor.insertText(line, replacementRange: editor.selectedRange())
            report("lines=\(index + 1)")
        }
        editor.insertText(String(repeating: "long words wrap ", count: 12), replacementRange: editor.selectedRange())
        report("wrapped")
        controller.panel.resignKey()
        pump()
        print("after resignKey form=\(model.composer.form) draftChars=\(model.composer.text.count)")
        report("collapsed")
        exit(0)
    }

    static func shouldRunSwarm(arguments: [String]) -> Bool {
        arguments.contains("--run-swarm")
    }

    /// Run concurrent multi-window subagents from a JSON spec:
    /// `SkyAgent --run-swarm spec.json`.
    static func runSwarm(arguments: [String]) {
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }

        guard let path = value(after: "--run-swarm") else {
            print("SWARM_ERROR missing spec path")
            exit(2)
        }
        let spec: SwarmSpec
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            spec = try JSONDecoder().decode(SwarmSpec.self, from: data)
        } catch {
            print("SWARM_ERROR could not read spec: \(error.localizedDescription)")
            fflush(stdout)
            exit(2)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let started = Date()
        var lines: [String] = []
        func record(_ line: String) {
            let full = String(format: "SWARM T+%6.2f %@", Date().timeIntervalSince(started), line)
            print(full)
            fflush(stdout)
            lines.append(full)
        }

        var configuration = LLMConfiguration(defaults: .standard)
        if let model = value(after: "--model"), !model.isEmpty {
            configuration.model = model
        }
        var warmed = false
        Task { @MainActor in
            await DeployLLMClient.prewarm(configuration: configuration)
            warmed = true
        }
        let warmDeadline = Date().addingTimeInterval(2.5)
        while !warmed && Date() < warmDeadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }

        let maxSeconds = Double(value(after: "--max-seconds") ?? "240") ?? 240
        let logPath = value(after: "--harness-log")
        let finished = Box(false)
        var timeoutTask: Task<Void, Never>?

        func finish(_ code: Int32) {
            guard !finished.value else { return }
            finished.value = true
            timeoutTask?.cancel()
            if let logPath {
                try? lines.joined(separator: "\n").write(toFile: logPath, atomically: true, encoding: .utf8)
            }
            exit(code)
        }

        record("START agents=\(spec.agents.map(\.id).joined(separator: ",")) model=\(configuration.model)")
        let runner = SwarmRunner(spec: spec, configuration: configuration) { line in
            record(line)
        }
        Task { @MainActor in
            let outcomes = await runner.run()
            for outcome in outcomes {
                let summary = outcome.summary.replacingOccurrences(of: "\n", with: " | ")
                let error = outcome.error.map { " error=\($0)" } ?? ""
                record(String(
                    format: "AGENT %@ status=%@ steps=%d calls=%d duration=%.2fs summary=%@%@",
                    outcome.id, outcome.status, outcome.steps, outcome.toolCalls, outcome.duration, summary, error
                ))
            }
            let allDone = outcomes.allSatisfy { $0.status == "done" }
            record(String(format: "DONE elapsed=%.2fs allDone=%@", Date().timeIntervalSince(started), String(allDone)))
            finish(allDone ? 0 : 1)
        }
        timeoutTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(maxSeconds * 1000)))
            guard !Task.isCancelled else { return }
            record("TIMEOUT after \(maxSeconds)s")
            finish(2)
        }
        app.run()
    }

    private final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    /// Print focused text element state for debugging input coordination.
    static func runAXState() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let a11y = AccessibilityService.shared
        let front = a11y.frontmostPID ?? -1
        print("AX_STATE trusted=\(a11y.isTrusted) frontPID=\(front) ownPID=\(a11y.ownPID)")
        if let focused = a11y.focusedElement() {
            let info = a11y.info(of: focused)
            let value = a11y.valueString(of: focused) ?? ""
            let range = a11y.selectedTextRange(of: focused).map { "(\($0.location),\($0.length))" } ?? "nil"
            print("FOCUSED role=\(info.role) desc=\(info.description) value=\(value.prefix(80)) range=\(range) settable=\(a11y.isValueSettable(focused))")
        } else {
            print("FOCUSED nil")
        }
        if let editable = a11y.focusedEditableElement() {
            let range = a11y.selectedTextRange(of: editable.element).map { "(\($0.location),\($0.length))" } ?? "nil"
            print("EDITABLE role=\(editable.info.role) label=\(editable.info.label) range=\(range)")
        } else {
            print("EDITABLE nil")
        }
        exit(0)
    }

    /// Execute one raw computer action in logical screen points, without the
    /// model: `SkyAgent --run-action '{"action":"scroll","x":600,"y":400,"dy":300}'`.
    static func runAction(arguments: [String]) {
        guard let index = arguments.firstIndex(of: "--run-action"), index + 1 < arguments.count else {
            print("ACTION_ERROR missing JSON argument")
            exit(2)
        }
        let raw = arguments[index + 1]
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let cursor = AgentCursorController()
        let executor = AgentActionExecutor(cursor: cursor)
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let mapping = CoordinateMapping(screenshotSize: bounds.size, screenBounds: bounds)
        Task { @MainActor in
            do {
                let call = try AgentToolCall.parse(arguments: raw)
                let outcome = try await executor.perform(call, mapping: mapping, isInterrupted: { false })
                let changed = outcome.stateChanged.map(String.init) ?? "nil"
                print("ACTION \(call.action.rawValue) interrupted=\(outcome.interrupted) ax=\(outcome.axFastPath) changed=\(changed) detail=\(outcome.detail)")
                fflush(stdout)
                exit(0)
            } catch {
                print("ACTION_ERROR \(error.localizedDescription)")
                fflush(stdout)
                exit(2)
            }
        }
        app.run()
    }


    /// Execute a JSON array of actions in one process with batch timing:
    /// `SkyAgent --run-actions '[{"action":"click","x":400,"y":300},{"action":"type","text":"hi"}]'`.
    static func runActions(arguments: [String]) {
        guard let index = arguments.firstIndex(of: "--run-actions"), index + 1 < arguments.count else {
            print("ACTIONS_ERROR missing JSON argument")
            exit(2)
        }
        let raw = arguments[index + 1]
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let cursor = AgentCursorController()
        let executor = AgentActionExecutor(cursor: cursor)
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let mapping = CoordinateMapping(screenshotSize: bounds.size, screenBounds: bounds)
        Task { @MainActor in
            do {
                guard let data = raw.data(using: .utf8),
                      let objects = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
                else {
                    throw AgentToolCallError.invalidArguments("Expected a JSON array of action objects")
                }
                let calls = try objects.map { object -> AgentToolCall in
                    let item = try JSONSerialization.data(withJSONObject: object)
                    guard let text = String(data: item, encoding: .utf8) else {
                        throw AgentToolCallError.invalidArguments("Could not encode action")
                    }
                    return try AgentToolCall.parse(arguments: text)
                }
                let fastBatch = calls.count > 1
                let started = Date()
                for (offset, call) in calls.enumerated() {
                    let stepStarted = Date()
                    let outcome = try await executor.perform(
                        call,
                        mapping: mapping,
                        isInterrupted: { false },
                        fastBatch: fastBatch
                    )
                    let elapsed = Date().timeIntervalSince(stepStarted)
                    let changed = outcome.stateChanged.map(String.init) ?? "nil"
                    print(String(
                        format: "ACTION[%d] %.3fs %@ interrupted=%@ ax=%@ changed=%@ detail=%@",
                        offset + 1,
                        elapsed,
                        call.action.rawValue,
                        String(outcome.interrupted),
                        String(outcome.axFastPath),
                        changed,
                        outcome.detail
                    ))
                    fflush(stdout)
                    if outcome.interrupted { break }
                }
                print(String(format: "ACTIONS_TOTAL %.3fs count=%d", Date().timeIntervalSince(started), calls.count))
                fflush(stdout)
                exit(0)
            } catch {
                print("ACTIONS_ERROR \(error.localizedDescription)")
                fflush(stdout)
                exit(2)
            }
        }
        app.run()
    }

    static func runSpeakTest(arguments: [String]) {
        let index = arguments.firstIndex(of: "--speak-test") ?? 0
        let text = index + 1 < arguments.count ? arguments[index + 1] : "SkyAgent voice test complete."
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let synthesizer = SpeechSynthesisService()
        synthesizer.onFinish = {
            print("SPEAK_FINISHED")
            fflush(stdout)
            exit(0)
        }
        print("SPEAK_START text=\(text)")
        fflush(stdout)
        synthesizer.speak(text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
            print("SPEAK_TIMEOUT")
            fflush(stdout)
            exit(2)
        }
        app.run()
    }

    static func run(arguments: [String]) {
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }

        let task = value(after: "--run-task") ?? "Open Calculator and compute 17 * 23. Tell me the result."
        let reasoning = ReasoningEffort(rawValue: value(after: "--reasoning") ?? "low") ?? .low
        let maxSeconds = Double(value(after: "--max-seconds") ?? "120") ?? 120
        let logPath = value(after: "--harness-log")
        let modelOverride = value(after: "--model")

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        // Warm DNS/TCP/TLS the way the running app does at launch.
        if let modelOverride {
            var warmConfig = LLMConfiguration(defaults: .standard)
            warmConfig.model = modelOverride
            var warmed = false
            Task { @MainActor in
                await DeployLLMClient.prewarm(configuration: warmConfig)
                warmed = true
            }
            let deadline = Date().addingTimeInterval(2.5)
            while !warmed && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
        }

        let started = Date()
        func stamp() -> String {
            String(format: "T+%6.2f", Date().timeIntervalSince(started))
        }
        var lines: [String] = []
        func record(_ line: String) {
            let full = "\(stamp()) \(line)"
            print(full)
            fflush(stdout)
            lines.append(full)
        }

        let runtime = AgentRuntime(settings: SettingsStore.shared)
        if let modelOverride, !modelOverride.isEmpty {
            var configuration = LLMConfiguration(defaults: .standard)
            configuration.model = modelOverride
            runtime.configurationOverride = configuration
        }
        var firstStreamAt: TimeInterval?
        var streamUpdates = 0
        var reasoningChars = 0
        var contentChars = 0
        var lastIntent = ""
        var finished = false
        var timeoutTask: Task<Void, Never>?

        func finish(_ code: Int32) {
            guard !finished else { return }
            finished = true
            timeoutTask?.cancel()
            if let logPath {
                try? lines.joined(separator: "\n").write(toFile: logPath, atomically: true, encoding: .utf8)
            }
            runtime.stop()
            exit(code)
        }

        runtime.onPhaseChange = { phase in
            record("PHASE \(phase.debugName)")
        }
        runtime.onActivityTitleChange = { title in
            if let title {
                record("TITLE \(title)")
            }
        }
        runtime.onLog = { channel, text in
            let flattened = text.replacingOccurrences(of: "\n", with: " | ")
            record("LOG [\(channel.rawValue)] \(flattened)")
        }
        runtime.onNotice = { notice in
            record("NOTICE \(notice.label)")
        }
        runtime.onFinish = { summary in
            record("FINISH summary=\(summary ?? "")")
            let first = firstStreamAt.map { String(format: "%.2f", $0) } ?? "nil"
            record("METRICS first_stream=\(first) stream_updates=\(streamUpdates) reasoning_chars=\(reasoningChars) content_chars=\(contentChars) last_intent=\(lastIntent)")
            finish(0)
        }
        runtime.onStreamUpdate = { snapshot in
            if firstStreamAt == nil {
                firstStreamAt = Date().timeIntervalSince(started)
                record("STREAM_FIRST")
            }
            streamUpdates += 1
            reasoningChars = snapshot.reasoning.count
            contentChars = snapshot.content.count
            if let intent = snapshot.intent, intent != lastIntent {
                lastIntent = intent
                record("STREAM_INTENT \(intent)")
            }
            if streamUpdates == 1 || streamUpdates == 2 {
                let r = snapshot.reasoning.prefix(40).replacingOccurrences(of: "\n", with: " ")
                let c = snapshot.content.prefix(40).replacingOccurrences(of: "\n", with: " ")
                record("STREAM_SAMPLE n=\(streamUpdates) r=\(snapshot.reasoning.count) c=\(snapshot.content.count) intent=\(snapshot.intent ?? "") r_head=\(r) c_head=\(c)")
            }
        }
        runtime.onStreamEnd = {}
        runtime.ignoredRectsProvider = { [] }

        record("START task=\(task) reasoning=\(reasoning.rawValue) axTrusted=\(AccessibilityService.shared.isTrusted)")
        runtime.start(title: task, reasoning: reasoning)

        timeoutTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(maxSeconds * 1000)))
            guard !Task.isCancelled else { return }
            record("TIMEOUT after \(maxSeconds)s")
            finish(2)
        }
        app.run()
    }
}
