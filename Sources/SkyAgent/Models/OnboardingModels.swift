import Foundation

enum OnboardingStep: String, CaseIterable, Identifiable, Sendable {
    case welcome
    case permissions
    case microphone
    case videoSearch = "video_search"
    case flyerAnnotate = "flyer_annotate"
    case expenseForm = "expense_form"
    case scheduleMeeting = "schedule_meeting"
    case podcastTrim = "podcast_trim"
    case readablePoster = "readable_poster"
    case removeDuplicates = "remove_duplicates"
    case finish
    case openingLauncher
    case complete

    var id: String { rawValue }

    var isPractice: Bool {
        switch self {
        case .videoSearch, .flyerAnnotate, .expenseForm, .scheduleMeeting,
             .podcastTrim, .readablePoster, .removeDuplicates:
            true
        default:
            false
        }
    }

    var practiceIndex: Int? {
        switch self {
        case .videoSearch: 0
        case .flyerAnnotate: 1
        case .expenseForm: 2
        case .scheduleMeeting: 3
        case .podcastTrim: 4
        case .readablePoster: 5
        case .removeDuplicates: 6
        default: nil
        }
    }
}

struct PracticeExercise: Identifiable, Sendable {
    let id: String
    let step: OnboardingStep
    let title: String
    let capability: String

    static let all: [PracticeExercise] = [
        .init(
            id: "video_search",
            step: .videoSearch,
            title: "Find and circle the video title",
            capability: "SkyAgent can figure out any interface to accomplish a task."
        ),
        .init(
            id: "flyer_annotate",
            step: .flyerAnnotate,
            title: "Mark up all the issues on this flyer",
            capability: "SkyAgent can draw on your screen to call attention to details."
        ),
        .init(
            id: "expense_form",
            step: .expenseForm,
            title: "Fill out the expense form",
            capability: "SkyAgent can handle tedious tasks so you don’t have to."
        ),
        .init(
            id: "schedule_meeting",
            step: .scheduleMeeting,
            title: "Schedule 30 minutes when we’re all free",
            capability: "SkyAgent can work out the steps from what’s on your screen."
        ),
        .init(
            id: "podcast_trim",
            step: .podcastTrim,
            title: "Trim the silence and save",
            capability: "SkyAgent can make precise edits with the tools in your apps."
        ),
        .init(
            id: "readable_poster",
            step: .readablePoster,
            title: "Make this more readable",
            capability: "SkyAgent has visual understanding and judgment."
        ),
        .init(
            id: "remove_duplicates",
            step: .removeDuplicates,
            title: "Remove the duplicate charges",
            capability: "SkyAgent can handle tedious tasks so you don’t have to."
        )
    ]

    static func exercise(for step: OnboardingStep) -> PracticeExercise? {
        all.first { $0.step == step }
    }
}

nonisolated struct OnboardingCopy {
    static let welcomeTitle = "Welcome to SkyAgent"
    static let welcomeSubtitle = "Control your computer at the speed of thought,\njust by speaking or typing."

    static let permissionsTitle = "SkyAgent works with macOS"
    static let permissionsSubtitle = "Allow both in System Settings to use your Mac with SkyAgent."
    static let accessibilityTitle = "Allow Accessibility to control your Mac"
    static let accessibilitySubtitle = "Let SkyAgent click and type when you ask."
    static let screenRecordingTitle = "Allow Screen Recording to see your screen"
    static let screenRecordingSubtitle = "Let SkyAgent see your screen while it is working."

    static let microphoneTitle = "SkyAgent is better with voice"
    static let microphoneSubtitle = "Use your computer entirely hands-free."
    static let continueWithoutVoice = "Continue without voice"

    static let finishTitle = "SkyAgent is ready"
    static let finishSubtitle = "Press ⌥Space anywhere to call SkyAgent, ⌘⇧. to stop it."
}
