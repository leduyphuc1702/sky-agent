import Foundation

/// UserDefaults keys mirror the ones found in SkyAgent.app.
@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()
    private let defaults = UserDefaults.standard

    @Published var onboardingComplete: Bool {
        didSet { defaults.set(onboardingComplete, forKey: Keys.onboardingComplete) }
    }

    @Published var composerTopOffset: Double {
        didSet { defaults.set(composerTopOffset, forKey: Keys.composerTopOffset) }
    }

    @Published var notesAlwaysOnTop: Bool {
        didSet { defaults.set(notesAlwaysOnTop, forKey: Keys.notesAlwaysOnTop) }
    }

    @Published var launcherShortcut: String {
        didSet { defaults.set(launcherShortcut, forKey: Keys.launcherShortcut) }
    }

    enum Keys {
        static let onboardingComplete = "skydive.onboardingComplete"
        static let onboardingStep = "skydive.onboardingStep"
        static let composerTopOffset = "skydive.composerTopOffset"
        static let notesAlwaysOnTop = "skydive.notesAlwaysOnTop"
        static let launcherShortcut = "skydive.shortcut"
        static let stopShortcut = "skydive.stopShortcut"
        static let systemPrompt = "skydive.systemPrompt"
        static let reasoning = "skydive.reasoning"
        static let pointerQuiet = "skydive.pointerQuietPeriodMilliseconds"
        static let keyboardQuiet = "skydive.keyboardQuietPeriodMilliseconds"
        static let clickQuiet = "skydive.clickQuietPeriodMilliseconds"
        static let textEventDelay = "skydive.textEventMilliseconds"
        static let includeSkyAgentUI = "skydive.includeSkyAgentUI"
        static let compositeVideoCursor = "skydive.compositeVideoCursor"
        static let virtualMouseInput = "skydive.virtualMouseInput"
        static let showInputStatusHUD = "skydive.showInputStatusHUD"
        static let saveVideo = "skydive.saveVideo"
        static let saveVoiceAudio = "skydive.saveVoiceAudio"
        static let videoFolder = "skydive.videoFolder"
        static let remoteAlwaysOnTop = "skydive.remoteAlwaysOnTop"
        static let selectedRemote = "skydive.selectedRemote"
        static let keepSessionWhenComposerHidden = "keepSessionWhenComposerHidden"
        static let captureFPS = "skydive.fps"
        static let displayFrameRate = "skydive.displayFrameRate"
        static let singleDisplay = "skydive.singleDisplay"
        static let videoQuality = "skydive.videoQuality"
        static let notesPerTask = "skydive.notesPerTask"
        static let wordsPerNote = "skydive.wordsPerNote"
        static let permanentMemoryWords = "skydive.permanentMemoryWords"
        static let permanentMemoryText = "skydive.permanentMemoryText"
        static let llmBaseURL = LLMConfiguration.baseURLKey
        static let llmAPIKey = LLMConfiguration.apiKeyKey
        static let llmModel = LLMConfiguration.modelKey
        static let userIdleDelaySeconds = "skydive.userIdleDelaySeconds"
        static let takeoverCountdownSeconds = "skydive.takeoverCountdownSeconds"
        static let agentCursorEnabled = "skydive.agentCursorEnabled"
        static let voiceLanguage = VoiceLanguage.defaultsKey
    }

    private init() {
        defaults.register(defaults: [
            Keys.onboardingComplete: false,
            Keys.composerTopOffset: 12.0,
            Keys.notesAlwaysOnTop: false,
            Keys.launcherShortcut: "⌥Space",
            Keys.stopShortcut: "⌘⇧.",
            Keys.systemPrompt: "",
            Keys.reasoning: "low",
            Keys.pointerQuiet: 350.0,
            Keys.keyboardQuiet: 350.0,
            Keys.clickQuiet: 350.0,
            Keys.textEventDelay: 0.25,
            Keys.includeSkyAgentUI: false,
            Keys.compositeVideoCursor: false,
            Keys.virtualMouseInput: false,
            Keys.showInputStatusHUD: false,
            Keys.saveVideo: false,
            Keys.saveVoiceAudio: false,
            Keys.videoFolder: "",
            Keys.remoteAlwaysOnTop: false,
            Keys.selectedRemote: "",
            Keys.keepSessionWhenComposerHidden: true,
            Keys.captureFPS: 12.0,
            Keys.displayFrameRate: false,
            Keys.singleDisplay: false,
            Keys.videoQuality: 1.0,
            Keys.notesPerTask: 8.0,
            Keys.wordsPerNote: 300.0,
            Keys.permanentMemoryWords: 1500.0,
            Keys.llmBaseURL: LLMConfiguration.defaultBaseURL,
            Keys.llmAPIKey: LLMConfiguration.defaultAPIKey,
            Keys.llmModel: LLMConfiguration.defaultModel,
            Keys.userIdleDelaySeconds: 6.0,
            Keys.takeoverCountdownSeconds: 3.0,
            Keys.agentCursorEnabled: true,
            Keys.voiceLanguage: VoiceLanguage.vietnamese.rawValue
        ])

        onboardingComplete = defaults.bool(forKey: Keys.onboardingComplete)
        composerTopOffset = defaults.double(forKey: Keys.composerTopOffset)
        notesAlwaysOnTop = defaults.bool(forKey: Keys.notesAlwaysOnTop)
        launcherShortcut = LauncherShortcut.named(defaults.string(forKey: Keys.launcherShortcut)).label
    }

    func resetOnboarding() {
        onboardingComplete = false
        defaults.removeObject(forKey: Keys.onboardingStep)
    }
}
