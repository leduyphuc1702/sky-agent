import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Foundation

@MainActor
final class OnboardingModel: ObservableObject {
    enum MicrophonePhase: Equatable {
        case prompt
        case requesting
    }

    static let flow: [OnboardingStep] = [
        .welcome,
        .permissions,
        .microphone,
        .videoSearch,
        .flyerAnnotate,
        .expenseForm,
        .scheduleMeeting,
        .podcastTrim,
        .readablePoster,
        .removeDuplicates,
        .finish
    ]

    let settings: SettingsStore
    private let defaults = UserDefaults.standard

    @Published var step: OnboardingStep {
        didSet {
            defaults.set(step.rawValue, forKey: SettingsStore.Keys.onboardingStep)
        }
    }
    @Published var accessibilityGranted = false
    @Published var screenRecordingGranted = false
    @Published var microphonePhase: MicrophonePhase = .prompt
    @Published var microphoneDenied = false
    @Published var completedExercises: Set<OnboardingStep> = []
    @Published var exerciseHintShown = false

    var onFinish: (() -> Void)?

    private var permissionTimer: Timer?

    init(settings: SettingsStore) {
        self.settings = settings
        if let raw = defaults.string(forKey: SettingsStore.Keys.onboardingStep) {
            // Older builds saved an "account" step that has been removed.
            if raw == "account" {
                self.step = .microphone
            } else if let saved = OnboardingStep(rawValue: raw), Self.flow.contains(saved) {
                self.step = saved
            } else {
                self.step = .welcome
            }
        } else {
            self.step = .welcome
        }
        refreshPermissions()
    }

    deinit {
        permissionTimer?.invalidate()
    }

    // MARK: Flow

    var practiceNumber: Int? {
        guard let index = step.practiceIndex else { return nil }
        return index + 1
    }

    var canGoBack: Bool {
        guard let index = Self.flow.firstIndex(of: step) else { return false }
        return index > 0
    }

    func advance() {
        guard let index = Self.flow.firstIndex(of: step) else {
            finish()
            return
        }
        let next = index + 1
        if next >= Self.flow.count {
            finish()
        } else {
            step = Self.flow[next]
            if step == .permissions {
                refreshPermissions()
            }
        }
    }

    func back() {
        guard let index = Self.flow.firstIndex(of: step), index > 0 else { return }
        step = Self.flow[index - 1]
    }

    func goTo(_ step: OnboardingStep) {
        self.step = step
    }

    func finish() {
        stopPermissionPolling()
        step = .complete
        settings.onboardingComplete = true
        onFinish?()
    }

    func restart() {
        microphonePhase = .prompt
        microphoneDenied = false
        completedExercises = []
        exerciseHintShown = false
        defaults.removeObject(forKey: SettingsStore.Keys.onboardingStep)
        step = .welcome
        refreshPermissions()
    }

    // MARK: Permissions

    func refreshPermissions() {
        let ax = AXIsProcessTrusted()
        let screen = CGPreflightScreenCaptureAccess()
        if ax != accessibilityGranted { accessibilityGranted = ax }
        if screen != screenRecordingGranted { screenRecordingGranted = screen }
    }

    func startPermissionPolling() {
        stopPermissionPolling()
        refreshPermissions()
        let timer = Timer(timeInterval: 0.7, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPermissions()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }

    func stopPermissionPolling() {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    var canContinueFromPermissions: Bool {
        accessibilityGranted && screenRecordingGranted
    }

    func openAccessibilitySettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    func openScreenRecordingSettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    func openMicrophoneSettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    private func openSystemSettings(_ string: String) {
        refreshPermissions()
        if let url = URL(string: string) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Microphone

    func requestMicrophone() {
        guard microphonePhase != .requesting else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            microphoneDenied = false
            advance()
        case .notDetermined:
            microphonePhase = .requesting
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor in
                    guard let self else { return }
                    self.microphonePhase = .prompt
                    if granted {
                        self.microphoneDenied = false
                        self.advance()
                    } else {
                        self.microphoneDenied = true
                    }
                }
            }
        case .denied, .restricted:
            microphoneDenied = true
        @unknown default:
            microphoneDenied = true
        }
    }

    func continueWithoutVoice() {
        advance()
    }

    // MARK: Practice

    func markExerciseComplete(_ exerciseStep: OnboardingStep) {
        completedExercises.insert(exerciseStep)
    }

    func isExerciseComplete(_ exerciseStep: OnboardingStep) -> Bool {
        completedExercises.contains(exerciseStep)
    }
}
