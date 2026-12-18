import AVFoundation
import Foundation
import Speech

/// Recognition language for continuous voice input. Vietnamese is the default
/// because the dictation is meant for Vietnamese-speaking users; English and
/// system-default are also available in Settings → Input.
enum VoiceLanguage: String, CaseIterable, Identifiable {
    case vietnamese = "vi-VN"
    case english = "en-US"
    case system = "auto"

    static let defaultsKey = "skydive.voiceLanguage"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vietnamese: "Tiếng Việt"
        case .english: "English"
        case .system: "System default"
        }
    }
}

/// Continuous one-way speech-to-text layered on the shared microphone tap in
/// `AudioMeter`. A fresh `SFSpeechAudioBufferRecognitionRequest` is created
/// for each utterance while the audio engine keeps running, so listening never
/// stops between phrases.
@MainActor
final class SpeechRecognitionService: ObservableObject {
    @Published private(set) var isListening = false
    @Published private(set) var isAuthorized = false
    @Published private(set) var lastError: String?

    /// Partial transcription of the utterance currently being spoken.
    var onPartial: ((String) -> Void)?
    /// A finalized utterance (emitted after a natural pause or silence).
    var onFinal: ((String) -> Void)?

    private let audioMeter: AudioMeter
    private var recognizer: SFSpeechRecognizer?
    private let lock = NSLock()
    private var activeRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var restartTask: Task<Void, Never>?
    private var silenceTask: Task<Void, Never>?
    private var isPaused = false
    private var currentPartial = ""
    private var lastPartialAt: Date?
    private var didFinalizeCurrent = false
    private var generation = 0

    init(audioMeter: AudioMeter) {
        self.audioMeter = audioMeter
        self.recognizer = Self.makeRecognizer(for: Self.storedLanguageCode())
    }

    /// BCP-47 identifier of the recognizer currently in use (e.g. `vi-VN`).
    var languageIdentifier: String {
        recognizer?.locale.identifier ?? "vi-VN"
    }

    static func storedLanguageCode() -> String {
        UserDefaults.standard.string(forKey: VoiceLanguage.defaultsKey) ?? VoiceLanguage.vietnamese.rawValue
    }

    /// Resolve a supported locale for the chosen setting. Explicit choices
    /// match their exact locale (falling back to the same language), while
    /// `auto` follows the system preferred-language order.
    static func resolvedLocale(for code: String) -> Locale {
        let supported = SFSpeechRecognizer.supportedLocales()
        func normalized(_ identifier: String) -> String {
            identifier.lowercased().replacingOccurrences(of: "_", with: "-")
        }
        func match(_ code: String) -> Locale? {
            let target = normalized(code)
            if let exact = supported.first(where: { normalized($0.identifier) == target }) {
                return exact
            }
            let prefix = String(target.prefix(2))
            return supported.first(where: { normalized($0.identifier).hasPrefix(prefix) })
        }
        if code != VoiceLanguage.system.rawValue, let exact = match(code) {
            return exact
        }
        if code == VoiceLanguage.system.rawValue {
            for preferred in Locale.preferredLanguages {
                if let found = match(preferred) { return found }
            }
        }
        return Locale(identifier: "en-US")
    }

    static func makeRecognizer(for code: String) -> SFSpeechRecognizer? {
        let locale = resolvedLocale(for: code)
        return SFSpeechRecognizer(locale: locale)
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }

    /// Change the recognition language and restart the current utterance if
    /// voice capture is active.
    func setLanguage(_ code: String) {
        UserDefaults.standard.set(code, forKey: VoiceLanguage.defaultsKey)
        guard let updated = Self.makeRecognizer(for: code) else { return }
        recognizer = updated
        if isListening, !isPaused {
            beginNewRequest()
        }
    }

    static func requestAuthorization() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    // MARK: Lifecycle

    func start() {
        guard !isListening else { return }
        if let latest = Self.makeRecognizer(for: Self.storedLanguageCode()) {
            recognizer = latest
        }
        guard let recognizer, recognizer.isAvailable else {
            lastError = "Speech recognition is unavailable."
            return
        }
        isListening = true
        isAuthorized = true
        isPaused = false
        lastError = nil
        audioMeter.bufferHandler = { [weak self] buffer in
            self?.append(buffer)
        }
        beginNewRequest()
        startSilenceTimer()
    }

    func stop() {
        isListening = false
        isAuthorized = false
        isPaused = false
        restartTask?.cancel()
        restartTask = nil
        silenceTask?.cancel()
        silenceTask = nil
        audioMeter.bufferHandler = nil
        endCurrentRequest()
        currentPartial = ""
        lastPartialAt = nil
        didFinalizeCurrent = true
    }

    /// Temporarily stop feeding the recognizer (used while TTS is speaking).
    func pause() {
        guard isListening else { return }
        isPaused = true
        restartTask?.cancel()
        restartTask = nil
        endCurrentRequest()
        currentPartial = ""
        lastPartialAt = nil
    }

    func resume() {
        guard isListening, isPaused else { return }
        isPaused = false
        beginNewRequest()
    }

    // MARK: Request lifecycle

    private func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let request = activeRequest
        lock.unlock()
        request?.append(buffer)
    }

    private func beginNewRequest() {
        guard isListening, !isPaused, let recognizer else { return }
        endCurrentRequest()
        generation += 1
        let token = generation
        currentPartial = ""
        lastPartialAt = nil
        didFinalizeCurrent = false

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        lock.lock()
        activeRequest = request
        lock.unlock()

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString ?? ""
            let isFinal = result?.isFinal ?? false
            Task { @MainActor [weak self] in
                self?.handle(resultText: text, isFinal: isFinal, error: error, token: token)
            }
        }
    }

    private func handle(resultText: String, isFinal: Bool, error: Error?, token: Int) {
        guard isListening, !isPaused, token == generation else { return }
        if let error {
            lastError = error.localizedDescription
            if currentPartial.isEmpty {
                scheduleRestart(after: 0.35)
            } else {
                finalizeUtterance()
            }
            return
        }
        if !resultText.isEmpty {
            currentPartial = resultText
            lastPartialAt = Date()
            onPartial?(resultText)
        }
        if isFinal {
            finalizeUtterance()
        }
    }

    private func finalizeUtterance() {
        guard !didFinalizeCurrent else { return }
        didFinalizeCurrent = true
        let text = currentPartial.trimmingCharacters(in: .whitespacesAndNewlines)
        endCurrentRequest()
        currentPartial = ""
        lastPartialAt = nil
        if !text.isEmpty {
            onFinal?(text)
        }
        scheduleRestart(after: 0.12)
    }

    private func endCurrentRequest() {
        lock.lock()
        let request = activeRequest
        activeRequest = nil
        lock.unlock()
        request?.endAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
    }

    private func scheduleRestart(after delay: TimeInterval) {
        restartTask?.cancel()
        restartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(delay * 1000)))
            guard let self, !Task.isCancelled, self.isListening, !self.isPaused else { return }
            self.beginNewRequest()
        }
    }

    private func startSilenceTimer() {
        silenceTask?.cancel()
        silenceTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                guard let self, !Task.isCancelled, self.isListening else { return }
                guard !self.isPaused, !self.currentPartial.isEmpty, let last = self.lastPartialAt else { continue }
                // The recognizer sometimes keeps a partial result alive; end
                // the utterance after ~1.1 s of silence so it gets submitted.
                if Date().timeIntervalSince(last) > 1.1 {
                    self.finalizeUtterance()
                }
            }
        }
    }
}
