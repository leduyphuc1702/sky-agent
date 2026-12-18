import AppKit
import ApplicationServices
import CoreGraphics
import SwiftUI

enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case general
    case model
    case input
    case localMac
    case recording
    case remote
    case developer
    case appearance

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .model: "Model"
        case .input: "Input"
        case .localMac: "Local Mac"
        case .recording: "Recording"
        case .remote: "Remote"
        case .developer: "Developer"
        case .appearance: "Appearance"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .model: "brain"
        case .input: "keyboard"
        case .localMac: "laptopcomputer"
        case .recording: "record.circle"
        case .remote: "display"
        case .developer: "hammer"
        case .appearance: "paintpalette"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var selection: SettingsPane = .general

    var body: some View {
        NavigationSplitView {
            List(SettingsPane.allCases, selection: $selection) { pane in
                Label(pane.title, systemImage: pane.symbol)
                    .tag(pane)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 172, ideal: 188, max: 220)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 840, idealWidth: 880, minHeight: 580, idealHeight: 620)
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .general:
            GeneralSettingsPane(model: model)
        case .model:
            ModelSettingsPane(model: model)
        case .input:
            InputSettingsPane(model: model)
        case .localMac:
            LocalMacSettingsPane()
        case .recording:
            RecordingSettingsPane()
        case .remote:
            RemoteSettingsPane()
        case .developer:
            DeveloperSettingsPane(model: model)
        case .appearance:
            AppearanceSettingsPane()
        }
    }
}

// MARK: - General

struct GeneralSettingsPane: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var settings = SettingsStore.shared
    @AppStorage("skydive.composerTopOffset") private var composerTopOffset = 12.0
    @AppStorage("keepSessionWhenComposerHidden") private var keepSession = true

    var body: some View {
        Form {
            Section {
                Picker("Open SkyAgent", selection: $settings.launcherShortcut) {
                    ForEach(LauncherShortcut.presets) { shortcut in
                        Text(shortcut.keycaps.joined(separator: " ")).tag(shortcut.label)
                    }
                }
                if !model.launcherShortcutAvailable {
                    Label("This shortcut is used by another app. Pick a different one.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                }
                HStack {
                    Text("Stop SkyAgent")
                    Spacer()
                    HStack(spacing: 5) {
                        KeycapView(text: "⌘")
                        KeycapView(text: "⇧")
                        KeycapView(text: ".")
                    }
                }
            } header: {
                Text("Shortcuts")
            } footer: {
                Text("Shortcuts work in any app. ⌘Space is reserved for Spotlight. SkyAgent is also in the menu bar.")
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Composer Top Offset") {
                    HStack {
                        Slider(value: $composerTopOffset, in: 0...120, step: 1)
                        Text("\(Int(composerTopOffset)) pt")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                    .frame(width: 280)
                }
                HStack {
                    Text("Reset position")
                    Spacer()
                    Button("Center") {
                        composerTopOffset = 12
                    }
                }
            } header: {
                Text("Composer")
            } footer: {
                Text("Composer Top Offset controls how far the glass composer sits below the menu bar. Default: 12 pt.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Keep session when composer is hidden", isOn: $keepSession)
                HStack {
                    Button("Connection Log") {
                        model.presentWindow?(.connectionLog)
                    }
                    Button("Send Feedback…") {
                        model.presentWindow?(.feedback)
                    }
                    Spacer()
                    Button("Show Onboarding") {
                        model.settings.onboardingComplete = false
                        model.presentOnboarding?()
                    }
                }
            } header: {
                Text("Session")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Model

struct ModelSettingsPane: View {
    enum ConnectionTestState: Equatable {
        case idle
        case testing
        case success(String)
        case failure(String)
    }

    @ObservedObject var model: AppModel
    @AppStorage("skydive.llmBaseURL") private var llmBaseURL = LLMConfiguration.defaultBaseURL
    @AppStorage("skydive.llmAPIKey") private var llmAPIKey = LLMConfiguration.defaultAPIKey
    @AppStorage("skydive.llmModel") private var llmModel = LLMConfiguration.defaultModel
    @State private var connectionState: ConnectionTestState = .idle
    @AppStorage("skydive.systemPrompt") private var systemPrompt = ""
    @AppStorage("skydive.reasoning") private var reasoning = "low"
    @AppStorage("skydive.notesPerTask") private var notesPerTask = 8.0
    @AppStorage("skydive.wordsPerNote") private var wordsPerNote = 300.0
    @AppStorage("skydive.permanentMemoryWords") private var permanentMemoryWords = 1500.0

    var body: some View {
        Form {
            Section {
                TextField("Endpoint", text: $llmBaseURL)
                    .textFieldStyle(.roundedBorder)
                SecureField("API key", text: $llmAPIKey)
                    .textFieldStyle(.roundedBorder)
                TextField("Model", text: $llmModel)
                    .textFieldStyle(.roundedBorder)
                HStack(spacing: 10) {
                    Button("Test Connection") {
                        testConnection()
                    }
                    .disabled(connectionState == .testing)
                    statusView
                    Spacer()
                }
            } header: {
                Text("Deploy LLM")
            } footer: {
                Text("Chat-completions endpoint used for real agent tasks. Defaults to deepseek-ai/deepseek-v4.1-flash-1214.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Reasoning effort", selection: $reasoning) {
                    ForEach(ReasoningEffort.allCases) { effort in
                        Text(effort.title).tag(effort.rawValue)
                    }
                }
                .onChange(of: reasoning) { _, newValue in
                    if let effort = ReasoningEffort(rawValue: newValue) {
                        model.composer.reasoning = effort
                    }
                }
            } header: {
                Text("Reasoning")
            } footer: {
                Text("Higher effort gives SkyAgent more time to think before acting.")
                    .foregroundStyle(.secondary)
            }

            Section {
                TextEditor(text: $systemPrompt)
                    .font(.system(size: 13))
                    .frame(minHeight: 110)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(nsColor: .textBackgroundColor).opacity(0.6))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.08), lineWidth: 1)
                    )
            } header: {
                Text("System Prompt")
            } footer: {
                Text("Instructions SkyAgent keeps in mind for every task.")
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Notes per task") {
                    HStack {
                        Slider(value: $notesPerTask, in: 1...20, step: 1)
                        Text("\(Int(notesPerTask))")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 30, alignment: .trailing)
                    }
                    .frame(width: 220)
                }
                LabeledContent("Words per note") {
                    HStack {
                        Slider(value: $wordsPerNote, in: 50...600, step: 10)
                        Text("\(Int(wordsPerNote))")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 36, alignment: .trailing)
                    }
                    .frame(width: 220)
                }
                LabeledContent("Permanent memory words") {
                    HStack {
                        Slider(value: $permanentMemoryWords, in: 250...4000, step: 50)
                        Text("\(Int(permanentMemoryWords))")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                    .frame(width: 220)
                }
            } header: {
                Text("Notes")
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var statusView: some View {
        switch connectionState {
        case .idle:
            EmptyView()
        case .testing:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Testing…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        case .success(let message):
            Label(message, systemImage: "checkmark.circle.fill")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color(red: 0.16, green: 0.72, blue: 0.44))
        case .failure(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.red)
                .lineLimit(2)
        }
    }

    private func testConnection() {
        let configuration = LLMConfiguration(baseURL: llmBaseURL, apiKey: llmAPIKey, model: llmModel)
        connectionState = .testing
        Task { @MainActor in
            do {
                let models = try await DeployLLMClient(configuration: configuration).listModels()
                if models.contains(configuration.model) {
                    connectionState = .success("Connected · \(models.count) models")
                } else {
                    connectionState = .success("Connected · model not listed")
                }
            } catch {
                connectionState = .failure(error.localizedDescription)
            }
        }
    }
}

// MARK: - Input

struct InputSettingsPane: View {
    @ObservedObject var model: AppModel
    @AppStorage("skydive.userIdleDelaySeconds") private var userIdleDelay = 6.0
    @AppStorage("skydive.takeoverCountdownSeconds") private var takeoverCountdown = 3.0
    @AppStorage("skydive.pointerQuietPeriodMilliseconds") private var pointerQuiet = 350.0
    @AppStorage("skydive.keyboardQuietPeriodMilliseconds") private var keyboardQuiet = 350.0
    @AppStorage("skydive.clickQuietPeriodMilliseconds") private var clickQuiet = 350.0
    @AppStorage("skydive.textEventMilliseconds") private var textEventDelay = 0.25
    @AppStorage("skydive.includeSkyAgentUI") private var includeSkyAgentUI = false
    @AppStorage("skydive.compositeVideoCursor") private var compositeVideoCursor = false
    @AppStorage("skydive.virtualMouseInput") private var virtualMouseInput = false
    @AppStorage("skydive.showInputStatusHUD") private var showInputStatusHUD = false
    @AppStorage("skydive.voiceLanguage") private var voiceLanguage = VoiceLanguage.vietnamese.rawValue

    var body: some View {
        Form {
            Section {
                takeoverSlider("Idle before resuming", value: $userIdleDelay, range: 1...20)
                takeoverSlider("Countdown before resuming", value: $takeoverCountdown, range: 0...10)
            } header: {
                Text("Shared Control")
            } footer: {
                Text("When you click, type, or move the pointer, SkyAgent pauses and watches what you do. After this idle delay it counts down, then takes back control. You can also choose Resume now at any time.")
                    .foregroundStyle(.secondary)
            }

            Section {
                quietSlider("Pointer quiet period", value: $pointerQuiet)
                quietSlider("Keyboard quiet period", value: $keyboardQuiet)
                quietSlider("Click quiet period", value: $clickQuiet)
            } header: {
                Text("Quiet Periods")
            } footer: {
                Text("How long SkyAgent waits after pointer, keyboard, or click activity before taking its next step.")
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Text event delay") {
                    HStack {
                        Slider(value: $textEventDelay, in: 0...2, step: 0.05)
                        Text(String(format: "%.2f ms", textEventDelay))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 70, alignment: .trailing)
                    }
                    .frame(width: 250)
                }
            } header: {
                Text("Timing")
            }

            Section {
                Picker("Speech recognition language", selection: $voiceLanguage) {
                    ForEach(VoiceLanguage.allCases) { language in
                        Text(language.title).tag(language.rawValue)
                    }
                }
            } header: {
                Text("Voice")
            } footer: {
                Text("Used for continuous voice input. Spoken task summaries automatically use a Vietnamese or English system voice to match the text.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Include SkyAgent UI in captures", isOn: $includeSkyAgentUI)
                Toggle("Composite video cursor", isOn: $compositeVideoCursor)
                Toggle("Virtual mouse input", isOn: $virtualMouseInput)
                Toggle("Show input status HUD", isOn: $showInputStatusHUD)
            } header: {
                Text("Input")
            }
        }
        .formStyle(.grouped)
        .onChange(of: voiceLanguage) { _, newValue in
            model.speechRecognition.setLanguage(newValue)
        }
    }

    private func quietSlider(_ title: String, value: Binding<Double>) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: 0...1500, step: 50)
                Text("\(Int(value.wrappedValue)) ms")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 58, alignment: .trailing)
            }
            .frame(width: 250)
        }
    }

    private func takeoverSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: range, step: 1)
                Text("\(Int(value.wrappedValue)) s")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)
            }
            .frame(width: 250)
        }
    }
}

// MARK: - Local Mac

struct LocalMacSettingsPane: View {
    @AppStorage("keepSessionWhenComposerHidden") private var keepSession = true
    @State private var accessibilityGranted = false
    @State private var screenRecordingGranted = false

    var body: some View {
        Form {
            Section {
                permissionRow(
                    title: "Allow Accessibility to control your Mac",
                    subtitle: "Let SkyAgent click and type when you ask.",
                    granted: accessibilityGranted,
                    symbol: "accessibility",
                    action: { open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") }
                )
                permissionRow(
                    title: "Allow Screen Recording to see your screen",
                    subtitle: "Let SkyAgent see your screen while it is working.",
                    granted: screenRecordingGranted,
                    symbol: "rectangle.dashed.badge.record",
                    action: { open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") }
                )
            } header: {
                Text("Permissions")
            }

            Section {
                Toggle("Keep session when composer is hidden", isOn: $keepSession)
                Button("Refresh Permission Status") {
                    refresh()
                }
            } header: {
                Text("Local Mac")
            } footer: {
                Text("SkyAgent runs locally on this Mac and uses macOS Accessibility and Screen Recording to see and control your apps.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { refresh() }
    }

    private func refresh() {
        accessibilityGranted = AXIsProcessTrusted()
        screenRecordingGranted = CGPreflightScreenCaptureAccess()
    }

    private func open(_ string: String) {
        refresh()
        if let url = URL(string: string) {
            NSWorkspace.shared.open(url)
        }
    }

    private func permissionRow(
        title: String,
        subtitle: String,
        granted: Bool,
        symbol: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.skyAccent)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.skyAccent.opacity(0.10)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(red: 0.12, green: 0.60, blue: 0.36))
            } else {
                Button("Open System Settings", action: action)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Recording

struct RecordingSettingsPane: View {
    @AppStorage("skydive.saveVideo") private var saveVideo = false
    @AppStorage("skydive.saveVoiceAudio") private var saveVoiceAudio = false
    @AppStorage("skydive.videoFolder") private var videoFolder = ""
    @AppStorage("skydive.fps") private var captureFPS = 12.0
    @AppStorage("skydive.displayFrameRate") private var displayFrameRate = false
    @AppStorage("skydive.singleDisplay") private var singleDisplay = false
    @AppStorage("skydive.videoQuality") private var videoQuality = 1.0

    var body: some View {
        Form {
            Section {
                Toggle("Save video", isOn: $saveVideo)
                Toggle("Save voice audio", isOn: $saveVoiceAudio)
                HStack {
                    Text("Video folder")
                    Spacer()
                    Text(videoFolder.isEmpty ? "Default" : videoFolder)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 240, alignment: .trailing)
                    Button("Choose…") {
                        chooseFolder()
                    }
                    .controlSize(.small)
                }
            } header: {
                Text("Saving")
            }

            Section {
                LabeledContent("Capture frame rate") {
                    HStack {
                        Slider(value: $captureFPS, in: 2...30, step: 1)
                        Text("\(Int(captureFPS)) fps")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .trailing)
                    }
                    .frame(width: 250)
                }
                LabeledContent("Video quality") {
                    HStack {
                        Slider(value: $videoQuality, in: 0.2...1.0, step: 0.05)
                        Text("\(Int(videoQuality * 100))%")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 46, alignment: .trailing)
                    }
                    .frame(width: 250)
                }
                Toggle("Single display", isOn: $singleDisplay)
                Toggle("Display frame rate", isOn: $displayFrameRate)
            } header: {
                Text("Capture")
            }
        }
        .formStyle(.grouped)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            videoFolder = url.path
        }
    }
}

// MARK: - Remote

struct RemoteSettingsPane: View {
    @AppStorage("skydive.remoteAlwaysOnTop") private var remoteAlwaysOnTop = false
    @AppStorage("skydive.selectedRemote") private var selectedRemote = ""

    var body: some View {
        Form {
            Section {
                Picker("Remote", selection: $selectedRemote) {
                    Text("No remote connected").tag("")
                }
                Toggle("Remote always on top", isOn: $remoteAlwaysOnTop)
            } header: {
                Text("Remote Desktop")
            } footer: {
                Text("Connect to another Mac to let SkyAgent work there. Remote sessions are not available in this build.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Developer

struct DeveloperSettingsPane: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Button("Run Demo Task") {
                    model.startTask(title: "Make a prop plane animation", demoSequence: true)
                }
                Button("Preview Agent Cursor") {
                    model.previewAgentCursor()
                }
                Button("Show Safety Review Notice") {
                    model.showDemoNotice()
                }
                Button("Simulate Reconnect") {
                    model.beginReconnect(seconds: 5)
                }
                Button("Show Voice Orb") {
                    model.composer.voiceInput.status = .listening
                    model.composer.voiceInput.enabled = true
                    model.composer.form = .orb
                    model.showComposer(expanded: false)
                }
                Button("Switch to Collapsed Composer") {
                    model.composer.form = .collapsed
                    model.showComposer(expanded: false)
                }
            } header: {
                Text("Demos")
            } footer: {
                Text("Milestone 1 connects the Deploy LLM, ScreenCaptureKit snapshots, Quartz input execution, the custom agent cursor, and shared-control takeover with user input detection.")
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Bundle", value: Bundle.main.bundleIdentifier ?? "SkyAgent")
                LabeledContent("Version", value: (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0")
                LabeledContent("Composer surface", value: model.composer.form.debugName)
                LabeledContent("Takeover", value: model.takeoverPhase.debugName)
                LabeledContent("Reasoning", value: model.composer.reasoning.title)
                LabeledContent("Model", value: LLMConfiguration(defaults: .standard).model)
                LabeledContent("Accessibility", value: AXIsProcessTrusted() ? "Granted" : "Not granted")
                LabeledContent("Screen Recording", value: CGPreflightScreenCaptureAccess() ? "Granted" : "Not granted")
                LabeledContent("Input tap", value: model.agent.monitor.isRunning ? "Running" : "Stopped")
                Button("Copy Diagnostics") {
                    let config = LLMConfiguration(defaults: .standard)
                    let text = "SkyAgent \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0") · \(model.composer.form.debugName) · \(config.model)"
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            } header: {
                Text("State")
            }
        }
        .formStyle(.grouped)
    }
}

extension GlassForm {
    var debugName: String {
        switch self {
        case .collapsed: "Collapsed"
        case .expanded: "Expanded"
        case .orb: "Orb"
        }
    }
}

// MARK: - Appearance

struct AppearanceSettingsPane: View {
    @AppStorage("skydive.appearance") private var appearance = "system"

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $appearance) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Appearance")
            }

            Section {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.skyGradient)
                            .frame(width: 96, height: 68)
                        BrandMarkView(size: 38, tint: .white)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Liquid Glass Composer")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("The launcher uses macOS 26 Liquid Glass with the SkyAgent Blossom accent #3566F0.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Brand")
            }
        }
        .formStyle(.grouped)
        .onAppear { applyAppearance() }
        .onChange(of: appearance) { _, _ in applyAppearance() }
    }

    private func applyAppearance() {
        switch appearance {
        case "light":
            NSApp.appearance = NSAppearance(named: .aqua)
        case "dark":
            NSApp.appearance = NSAppearance(named: .darkAqua)
        default:
            NSApp.appearance = nil
        }
    }
}
