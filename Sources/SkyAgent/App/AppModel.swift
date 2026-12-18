import AppKit
import ApplicationServices
import AVFoundation
import Combine
import CoreGraphics
import Foundation
import SwiftUI

enum AppWindowKind: Sendable {
    case settings
    case notes
    case connectionLog
    case feedback
}

@MainActor
final class AppModel: ObservableObject {
    // MARK: Dependencies

    let settings: SettingsStore
    let voiceCues: VoiceCuePlayer
    let audioMeter: AudioMeter
    let speechRecognition: SpeechRecognitionService
    let speechSynthesis: SpeechSynthesisService
    let hotKeys: GlobalHotKeyCenter
    let agent: AgentRuntime

    // MARK: Published UI state

    @Published var composer = ComposerState()
    @Published var isComposerVisible = false
    @Published var isWorking = false
    @Published var activityTitle: String?
    @Published var activityState: ActivityState = .none
    @Published var notice: ComposerNotice?
    @Published var isReconnecting = false
    @Published var reconnectingSeconds = 0
    @Published var speechLevel: Double = 0
    @Published var isSpeaking = false
    @Published var voiceTranscript: String = ""
    @Published var isVoiceResponding = false
    @Published var focusRequest = 0
    @Published var isHovered = false
    @Published var isMenuOpen = false
    @Published var logs: [LogEntry] = []
    @Published var tasks: [TaskItem] = []
    @Published var takeoverPhase: TakeoverPhase = .idle
    @Published var launcherShortcutAvailable = true

    // MARK: Window callbacks (wired by AppDelegate)

    var presentComposer: (() -> Void)?
    var dismissComposer: (() -> Void)?
    var presentOnboarding: (() -> Void)?
    var presentWindow: ((AppWindowKind) -> Void)?

    // MARK: Private state

    private var demoTimer: Task<Void, Never>?
    private var reconnectTimer: Task<Void, Never>?
    private var lastEscapeAt: Date?
    private var escapeResetTask: Task<Void, Never>?
    private var didBootstrap = false
    private var liveThoughtID: UUID?
    private var liveThoughtIndex: Int?
    private var lastStreamTitleAt: Date = .distantPast
    private var bargeInTask: Task<Void, Never>?

    init(
        settings: SettingsStore? = nil,
        voiceCues: VoiceCuePlayer? = nil,
        audioMeter: AudioMeter? = nil,
        hotKeys: GlobalHotKeyCenter? = nil
    ) {
        let settings = settings ?? SettingsStore.shared
        self.settings = settings
        self.voiceCues = voiceCues ?? VoiceCuePlayer()
        let meter = audioMeter ?? AudioMeter()
        self.audioMeter = meter
        self.speechRecognition = SpeechRecognitionService(audioMeter: meter)
        self.speechSynthesis = SpeechSynthesisService()
        self.hotKeys = hotKeys ?? GlobalHotKeyCenter()
        let agent = AgentRuntime(settings: settings)
        self.agent = agent
        self.composer.reasoning = ReasoningEffort(rawValue: settings.reasoningValue) ?? .low
        installObservers()
        installVoiceCallbacks()
        registerHotKeys()
        installAgentCallbacks(agent)
    }

    private func installAgentCallbacks(_ agent: AgentRuntime) {
        agent.onPhaseChange = { [weak self] phase in
            guard let self else { return }
            self.takeoverPhase = phase
            let work: ActivityState = switch phase {
            case .agentActive: .working
            case .idle: .none
            case .watchingUser, .countdown: .paused
            }
            self.activityState = work
            self.composer.work = work
        }
        agent.onActivityTitleChange = { [weak self] title in
            guard let self else { return }
            withAnimation(SkyMotion.platter) {
                self.activityTitle = title
            }
        }
        agent.onLog = { [weak self] channel, text in
            self?.appendLog(channel, text)
        }
        agent.onFinish = { [weak self] summary in
            self?.finishTask(summary: summary)
        }
        agent.onNotice = { [weak self] notice in
            self?.notice = notice
        }
        agent.onUserTyping = { [weak self] count in
            self?.logUserTyping(count: count)
        }
        agent.onStreamUpdate = { [weak self] snapshot in
            self?.handleStreamUpdate(snapshot)
        }
        agent.onStreamEnd = { [weak self] in
            self?.finishLiveThought()
        }
    }

    // MARK: Streaming activity (live thinking log + platter title)

    private func handleStreamUpdate(_ snapshot: AgentStreamSnapshot) {
        let logText = snapshot.logText
        if !logText.isEmpty {
            if let index = liveThoughtIndex, logs.indices.contains(index), logs[index].id == liveThoughtID {
                logs[index].text = logText
            } else {
                let entry = LogEntry(channel: .thinking, text: logText)
                logs.append(entry)
                liveThoughtID = entry.id
                liveThoughtIndex = logs.count - 1
                if logs.count > 200 {
                    logs.removeFirst(logs.count - 200)
                    liveThoughtIndex = logs.firstIndex(where: { $0.id == liveThoughtID })
                }
            }
        }
        guard isWorking, takeoverPhase == .agentActive else { return }
        let intent = snapshot.intent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let contentLine = snapshot.content
            .split(whereSeparator: \.isNewline)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title: String
        if !intent.isEmpty {
            title = intent
        } else if !contentLine.isEmpty {
            title = String(contentLine.prefix(64))
        } else {
            title = "Thinking…"
        }
        guard title != activityTitle else { return }
        let now = Date()
        let intentChanged = !intent.isEmpty
        if intentChanged || activityTitle == "Looking at your screen" || activityTitle == "Continuing…" || now.timeIntervalSince(lastStreamTitleAt) > 0.12 {
            lastStreamTitleAt = now
            withAnimation(SkyMotion.platter) {
                activityTitle = title
            }
        }
    }

    private func finishLiveThought() {
        liveThoughtID = nil
        liveThoughtIndex = nil
    }

    private func installVoiceCallbacks() {
        speechRecognition.onPartial = { [weak self] text in
            self?.handleVoicePartial(text)
        }
        speechRecognition.onFinal = { [weak self] text in
            self?.handleVoiceFinal(text)
        }
        speechSynthesis.onFinish = { [weak self] in
            guard let self else { return }
            if self.composer.voiceInput.status == .listening {
                self.speechRecognition.resume()
            }
        }
    }

    private func installObservers() {
        audioMeter.$level
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                self?.speechLevel = value
            }
            .store(in: &cancellables)

        audioMeter.$isSpeaking
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                self?.isSpeaking = value
                if value {
                    self?.handleVoiceBargeIn()
                }
            }
            .store(in: &cancellables)

        speechSynthesis.$isSpeaking
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                self?.isVoiceResponding = value
            }
            .store(in: &cancellables)
    }

    private var cancellables = Set<AnyCancellable>()

    // MARK: Lifecycle

    func bootstrap() {
        guard !didBootstrap else { return }
        didBootstrap = true

        if settings.onboardingComplete {
            showComposer(expanded: true)
        } else {
            presentOnboarding?()
        }
    }

    private func registerHotKeys() {
        settings.$launcherShortcut
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] label in
                self?.registerLauncherHotKey(LauncherShortcut.named(label))
            }
            .store(in: &cancellables)

        hotKeys.register(
            id: GlobalHotKeyCenter.HotKey.stopID,
            keyCode: GlobalHotKeyCenter.HotKey.stopKeyCode,
            modifiers: GlobalHotKeyCenter.HotKey.stopModifiers
        ) { [weak self] in
            Task { @MainActor in
                self?.stopAndHide(reason: "Stop shortcut pressed")
            }
        }
    }

    private func registerLauncherHotKey(_ shortcut: LauncherShortcut) {
        let ok = hotKeys.register(
            id: GlobalHotKeyCenter.HotKey.launcherID,
            keyCode: shortcut.keyCode,
            modifiers: shortcut.modifiers
        ) { [weak self] in
            Task { @MainActor in
                self?.toggleComposerFromShortcut()
            }
        }
        launcherShortcutAvailable = ok
        if !ok {
            appendLog(.client, "Launcher shortcut \(shortcut.label) is taken by another app.")
        }
    }

    // MARK: Composer presentation

    func showComposer(expanded: Bool) {
        composer.surface = .launcher
        if !isWorking && composer.voiceInput.status == .off {
            composer.form = expanded ? .expanded : .collapsed
        }
        isComposerVisible = true
        presentComposer?()
        if expanded {
            focusRequest += 1
        }
    }

    func hideComposer() {
        isComposerVisible = false
        dismissComposer?()
    }

    func toggleComposerFromShortcut() {
        guard isComposerVisible else {
            showComposer(expanded: true)
            return
        }
        if isWorking || composer.form == .orb {
            hideComposer()
        } else if composer.form == .expanded {
            withAnimation(SkyMotion.glassMorph) {
                composer.form = .collapsed
            }
        } else {
            hideComposer()
        }
    }

    func handleComposerAction(_ action: ComposerAction) {
        switch action {
        case .returnPressed:
            submit()
        case .selectReasoning(let effort):
            selectReasoning(effort)
        case .edit:
            if !isWorking { composer.form = .expanded; focusRequest += 1 }
        case .setSurfaceHovered(let hovered):
            withAnimation(SkyMotion.hover) {
                isHovered = hovered
            }
        case .glassPresentation(let form):
            withAnimation(SkyMotion.glassMorph) {
                composer.form = form
            }
        case .toggleVoice:
            toggleVoice()
        case .cancelVoiceStartup:
            cancelVoiceStartup()
        case .toggleMicrophoneMute:
            toggleMicrophoneMute()
        case .stop:
            stopAndHide(reason: "Stopped from composer")
        case .openTextInput:
            composer.form = .expanded
            focusRequest += 1
        case .escapePressed:
            handleEscape()
        case .closePressed:
            handleClose()
        }
    }

    /// The composer lost keyboard focus (the user clicked elsewhere): shrink
    /// the editor back to the pill, keeping any draft text.
    func composerLostFocus() {
        guard composer.form == .expanded, !isWorking, composer.voiceInput.status == .off else { return }
        withAnimation(SkyMotion.glassMorph) {
            composer.form = .collapsed
        }
    }

    func handleClose() {
        if composer.form == .expanded && !isWorking {
            withAnimation(SkyMotion.glassMorph) {
                composer.form = .collapsed
            }
        } else {
            hideComposer()
        }
    }

    func handleEscape() {
        if composer.voiceInput.isConnecting || composer.voiceInput.status == .starting {
            cancelVoiceStartup()
            return
        }
        if isReconnecting {
            cancelReconnect()
            return
        }
        if !notices.isEmpty {
            notice = nil
            return
        }

        if isWorking {
            let now = Date()
            if let last = lastEscapeAt, now.timeIntervalSince(last) < 0.65 {
                lastEscapeAt = nil
                escapeResetTask?.cancel()
                stopAndHide(reason: "Escape pressed twice")
                return
            }
            lastEscapeAt = now
            escapeResetTask?.cancel()
            escapeResetTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self?.lastEscapeAt = nil
                }
            }
            return
        }

        if composer.form == .orb {
            expandVoiceInput()
        } else if composer.form == .expanded {
            handleClose()
        } else if notice == nil {
            hideComposer()
        }
    }

    // MARK: Submitting and task simulation

    private var notices: [ComposerNotice] {
        get { notice.map { [$0] } ?? [] }
        set { notice = newValue.last }
    }

    func submit() {
        let request = composer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }

        appendLog(.progress, "Submitted: \(request)")
        composer.text = ""
        composer.form = .collapsed
        composer.surface = .composer
        startTask(title: request)
    }

    func startTask(title: String, demoSequence: Bool = false) {
        demoTimer?.cancel()
        notice = nil
        takeoverPhase = .idle
        isWorking = true
        activityState = .working
        activityTitle = title
        composer.work = .working
        composer.canStop = true
        composer.form = .collapsed
        composer.surface = .composer
        tasks = [TaskItem(id: 1, title: title, state: .active)]

        guard demoSequence else {
            guard ensureAgentPermissions() else {
                isWorking = false
                activityState = .none
                composer.work = .none
                composer.canStop = false
                tasks = tasks.map { var item = $0; item.state = .done; return item }
                withAnimation(SkyMotion.platter) {
                    activityTitle = nil
                }
                return
            }
            agent.start(title: title, reasoning: composer.reasoning)
            return
        }

        let phases = [
            "Modeling a prop plane",
            "Painting the plane",
            "Making the door slide open",
            "Animating the flight"
        ]
        demoTimer = Task { [weak self] in
            for (index, phase) in phases.enumerated() {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.isWorking else { return }
                    withAnimation(SkyMotion.platter) {
                        self.activityTitle = phase
                    }
                    self.appendLog(.thinking, "Step: \(phase)")
                }
                if index == phases.count - 1 {
                    try? await Task.sleep(for: .milliseconds(3200))
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        self?.finishTask()
                    }
                } else {
                    try? await Task.sleep(for: .milliseconds(2400))
                }
            }
        }
    }

    private func ensureAgentPermissions() -> Bool {
        var missing: [String] = []
        if !AXIsProcessTrusted() || !CGPreflightPostEventAccess() {
            missing.append("Accessibility permission is required")
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        if !CGPreflightScreenCaptureAccess() {
            missing.append("Screen Recording permission is required")
            _ = CGRequestScreenCaptureAccess()
        }
        guard missing.isEmpty else {
            let label = missing.joined(separator: " and ")
            notice = ComposerNotice(
                icon: "exclamationmark.triangle.fill",
                label: label,
                actionTitle: "Open Settings",
                isDismissible: true,
                style: .error
            )
            appendLog(.progress, "Cannot start task: \(label)")
            return false
        }
        return true
    }

    func finishTask(summary: String? = nil) {
        demoTimer?.cancel()
        demoTimer = nil
        isWorking = false
        activityState = .idle
        composer.work = .none
        composer.canStop = false
        takeoverPhase = .idle
        tasks = tasks.map { var item = $0; item.state = .done; return item }
        withAnimation(SkyMotion.platter) {
            activityTitle = nil
        }
        if isComposerVisible {
            if composer.voiceInput.status == .off {
                withAnimation(SkyMotion.glassMorph) {
                    composer.form = .expanded
                }
                focusRequest += 1
            } else if composer.voiceInput.isLive {
                withAnimation(SkyMotion.glassMorph) {
                    composer.form = .orb
                }
            }
        }
        if let summary, !summary.isEmpty, composer.voiceInput.status == .listening {
            appendLog(.progress, "Speaking task summary.")
            speechRecognition.pause()
            speechSynthesis.speak(summary)
        }
    }

    func stopAndHide(reason: String) {
        guard isWorking || composer.voiceInput.isLive || composer.voiceInput.isConnecting else {
            hideComposer()
            return
        }
        stopTask(reason: reason)
        hideComposer()
    }

    func stopTask(reason: String) {
        demoTimer?.cancel()
        demoTimer = nil
        cancelReconnect()
        agent.stop()
        takeoverPhase = .idle
        if composer.voiceInput.isLive || composer.voiceInput.isConnecting {
            stopVoice()
        }
        guard isWorking || composer.voiceInput.isLive || composer.voiceInput.isConnecting else { return }
        isWorking = false
        activityState = .none
        composer.work = .none
        composer.canStop = false
        tasks = tasks.map { var item = $0; item.state = .done; return item }
        appendLog(.progress, reason)
        withAnimation(SkyMotion.platter) {
            activityTitle = nil
            notice = nil
        }
    }

    func resumeNowFromUser() {
        guard agent.isRunning else { return }
        agent.resumeNow()
    }

    func previewAgentCursor() {
        agent.previewCursor()
    }

    func shutdown() {
        demoTimer?.cancel()
        demoTimer = nil
        bargeInTask?.cancel()
        bargeInTask = nil
        speechRecognition.stop()
        speechSynthesis.stop()
        audioMeter.stop()
        agent.shutdown()
    }

    // MARK: Reasoning

    func selectReasoning(_ effort: ReasoningEffort) {
        composer.reasoning = effort
        settings.reasoningValue = effort.rawValue
        appendLog(.thinking, "Reasoning effort: \(effort.title)")
    }

    // MARK: Voice

    func toggleVoice() {
        switch composer.voiceInput.status {
        case .off, .unavailable:
            startVoice()
        case .starting:
            cancelVoiceStartup()
        case .listening, .muted, .paused:
            toggleMicrophoneMute()
        }
    }

    func startVoice() {
        guard !composer.voiceInput.isConnecting else { return }
        composer.voiceInput.isConnecting = true
        composer.voiceInput.status = .starting
        composer.voiceInput.problem = nil
        composer.voiceInput.enabled = true
        voiceCues.playStart()

        Task { @MainActor [weak self] in
            guard let self else { return }
            let granted = await self.requestMicrophoneAccess()
            guard self.composer.voiceInput.isConnecting else { return }

            guard granted else {
                self.composer.voiceInput.isConnecting = false
                self.composer.voiceInput.status = .unavailable
                self.composer.voiceInput.problem = "Microphone access is off"
                self.notice = ComposerNotice(
                    icon: "mic.slash.fill",
                    label: "Microphone access is off",
                    actionTitle: "Open Settings",
                    style: .error
                )
                return
            }

            do {
                try self.audioMeter.start()
                self.composer.voiceInput.isConnecting = false
                self.composer.voiceInput.status = .listening
                self.composer.voiceInput.hasStarted = true
                self.composer.voiceInput.isReconnecting = false
                self.appendLog(.progress, "Audio input active.")
                self.beginSpeechRecognitionIfAuthorized()
                if !self.isWorking {
                    withAnimation(SkyMotion.glassMorph) {
                        self.composer.form = .orb
                    }
                } else {
                    withAnimation(SkyMotion.glassMorph) {
                        self.composer.form = .collapsed
                    }
                }
            } catch {
                self.audioMeter.stop()
                self.composer.voiceInput.isConnecting = false
                self.composer.voiceInput.status = .unavailable
                self.composer.voiceInput.problem = "Couldn’t start voice"
                self.voiceCues.playEnd()
            }
        }
    }

    func cancelVoiceStartup() {
        guard composer.voiceInput.isConnecting || composer.voiceInput.status == .starting else { return }
        composer.voiceInput.isConnecting = false
        composer.voiceInput.status = .off
        composer.voiceInput.enabled = false
        speechRecognition.stop()
        stopAudioMeter()
        voiceCues.playEnd()
    }

    func toggleMicrophoneMute() {
        switch composer.voiceInput.status {
        case .listening:
            composer.voiceInput.status = .muted
            composer.voiceInput.enabled = false
            speechRecognition.pause()
            speechSynthesis.stop()
            stopAudioMeter()
            appendLog(.progress, "Audio input inactive.")
        case .muted:
            composer.voiceInput.status = .listening
            composer.voiceInput.enabled = true
            try? audioMeter.start()
            if speechRecognition.isListening {
                speechRecognition.resume()
            } else {
                beginSpeechRecognitionIfAuthorized()
            }
            appendLog(.progress, "Audio input active.")
        case .paused:
            composer.voiceInput.status = .listening
            composer.voiceInput.enabled = true
            try? audioMeter.start()
            if speechRecognition.isListening {
                speechRecognition.resume()
            } else {
                beginSpeechRecognitionIfAuthorized()
            }
            appendLog(.progress, "Audio input active.")
        case .off, .starting, .unavailable:
            break
        }
    }

    func expandVoiceInput() {
        composer.form = .expanded
        focusRequest += 1
    }

    func stopVoice() {
        bargeInTask?.cancel()
        bargeInTask = nil
        speechSynthesis.stop()
        speechRecognition.stop()
        audioMeter.stop()
        voiceTranscript = ""
        if composer.voiceInput.status != .off {
            voiceCues.playEnd()
        }
        composer.voiceInput = VoiceInputState()
        composer.form = isWorking ? .collapsed : .expanded
        appendLog(.progress, "Audio input inactive.")
    }

    // MARK: Continuous voice (STT -> request / steering, TTS summary)

    private func beginSpeechRecognitionIfAuthorized() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let granted = await SpeechRecognitionService.requestAuthorization()
            guard self.composer.voiceInput.status == .listening else { return }
            if granted {
                self.speechRecognition.start()
                self.appendLog(.progress, "Speech recognition active (\(self.speechRecognition.languageIdentifier)).")
            } else {
                self.appendLog(.progress, "Speech recognition permission is off — voice capture is level-only.")
            }
        }
    }

    private func handleVoicePartial(_ text: String) {
        voiceTranscript = text
        guard !isWorking else { return }
        if composer.voiceInput.status == .listening {
            composer.text = text
        }
    }

    private func handleVoiceFinal(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        voiceTranscript = ""
        guard !trimmed.isEmpty else { return }
        let command = trimmed
            .lowercased()
            .trimmingCharacters(in: CharacterSet.punctuationCharacters)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if isWorking {
            appendLog(.progress, "Voice captured: \(trimmed)")
            if ["stop", "stop skyagent", "cancel", "cancel the task", "dừng", "dừng lại", "dừng ngay", "dừng lại ngay", "hủy", "hủy bỏ"].contains(command) {
                stopTask(reason: "Stopped by voice")
                return
            }
            if ["resume", "resume now", "continue", "tiếp tục", "tiếp tục đi", "làm tiếp"].contains(command) {
                resumeNowFromUser()
                return
            }
            agent.steer(trimmed)
            return
        }
        guard composer.voiceInput.status == .listening, !composer.voiceInput.isConnecting else { return }
        composer.text = trimmed
        appendLog(.progress, "Voice request: \(trimmed)")
        submit()
    }

    private func handleVoiceBargeIn() {
        guard speechSynthesis.isSpeaking, composer.voiceInput.status == .listening else { return }
        bargeInTask?.cancel()
        bargeInTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard let self, !Task.isCancelled, self.speechSynthesis.isSpeaking, self.isSpeaking, self.speechLevel > 0.35 else { return }
            self.speechSynthesis.stop()
            self.speechRecognition.resume()
            self.appendLog(.progress, "Voice barge-in: stopped speaking.")
        }
    }

    private func stopAudioMeter() {
        audioMeter.stop()
        speechLevel = 0
        isSpeaking = false
    }

    private func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    // MARK: Reconnecting (reproduced from SkyAgent copy/state)

    func beginReconnect(seconds: Int = 5) {
        reconnectTimer?.cancel()
        isReconnecting = true
        reconnectingSeconds = seconds
        composer.hasSlowConnection = true
        reconnectTimer = Task { [weak self] in
            while let self, self.isReconnecting, self.reconnectingSeconds > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.reconnectingSeconds -= 1
                    if self.reconnectingSeconds <= 0 {
                        self.isReconnecting = false
                        self.composer.hasSlowConnection = false
                    }
                }
            }
        }
    }

    func cancelReconnect() {
        reconnectTimer?.cancel()
        reconnectTimer = nil
        isReconnecting = false
        composer.hasSlowConnection = false
    }

    // MARK: Demo actions

    func showDemoNotice() {
        notice = ComposerNotice(
            icon: "hand.raised.fill",
            label: "Checking this action for safety…",
            actionTitle: "Send approval for this action immediately",
            style: .safety
        )
    }

    func dismissNotice() {
        notice = nil
        composer.voiceInput.problem = nil
    }

    func performNoticeAction() {
        if notice?.style == .safety {
            notice = ComposerNotice(
                icon: "checkmark.shield.fill",
                label: "Approved. Continuing…",
                actionTitle: nil,
                isDismissible: true,
                style: .notice
            )
            return
        }
        guard let label = notice?.label else { return }
        if label == "Microphone access is off" {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
        } else if label.contains("Accessibility") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        } else if label.contains("Screen Recording") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    private func logUserTyping(count: Int) {
        let text = "User typed \(count) key\(count == 1 ? "" : "s")"
        if let last = logs.indices.last, logs[last].channel == .progress, logs[last].text.hasPrefix("User typed ") {
            logs[last].text = text
        } else {
            logs.append(LogEntry(channel: .progress, text: text))
        }
    }

    private func appendLog(_ channel: LogEntry.Channel, _ text: String) {
        logs.append(LogEntry(channel: channel, text: text))
        if logs.count > 200 {
            logs.removeFirst(logs.count - 200)
        }
        Self.fileLog.write(channel: channel.rawValue, text: text)
    }

    private static let fileLog = AgentFileLog()
}

/// Mirrors the connection log to ~/Library/Logs/SkyAgent/agent.log so real
/// runs can be inspected after the fact.
final class AgentFileLog: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.skyagent.filelog")
    private let handle: FileHandle?
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    init() {
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/SkyAgent", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("agent.log")
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
    }

    func write(channel: String, text: String) {
        let line = "\(formatter.string(from: Date())) [\(channel)] \(text.replacingOccurrences(of: "\n", with: " | "))\n"
        queue.async { [handle] in
            if let data = line.data(using: .utf8) {
                try? handle?.write(contentsOf: data)
            }
        }
    }
}

// MARK: - Settings convenience

extension SettingsStore {
    var reasoningValue: String {
        get { UserDefaults.standard.string(forKey: Keys.reasoning) ?? "low" }
        set { UserDefaults.standard.set(newValue, forKey: Keys.reasoning) }
    }
}
