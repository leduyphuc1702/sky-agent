import Foundation
import SwiftUI

// MARK: - Composer state (mirrors SkyAgent's GlassForm / ComposerState / ComposerAction)

enum GlassForm: Equatable, Sendable {
    case collapsed
    case expanded
    case orb
}

enum ComposerDockState: Equatable, Sendable {
    case hidden
    case idle
    case running
}

enum ComposerSurface: Equatable, Sendable {
    case launcher
    case composer
}

enum ReasoningEffort: String, CaseIterable, Identifiable, Sendable {
    case instant
    case low
    case medium
    case high
    case extraHigh = "extra-high"
    case max
    case pro

    var id: String { rawValue }

    var title: String {
        switch self {
        case .instant: "Instant"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .extraHigh: "Extra High"
        case .max: "Max"
        case .pro: "Pro"
        }
    }

    /// Template asset from SkyAgent's SkyAgent_SkyAgent bundle.
    var assetName: String { "composer-gauge-\(rawValue)" }

    var fallbackSymbol: String {
        switch self {
        case .instant: "bolt.fill"
        case .low: "gauge.with.dots.needle.0percent"
        case .medium: "gauge.with.dots.needle.33percent"
        case .high: "gauge.with.dots.needle.50percent"
        case .extraHigh: "gauge.with.dots.needle.67percent"
        case .max: "gauge.with.dots.needle.100percent"
        case .pro: "gauge.with.dots.needle.100percent"
        }
    }
}

enum ComposerAction: Equatable, Sendable {
    case returnPressed
    case selectReasoning(ReasoningEffort)
    case edit
    case setSurfaceHovered(Bool)
    case glassPresentation(GlassForm)
    case toggleVoice
    case cancelVoiceStartup
    case toggleMicrophoneMute
    case stop
    case openTextInput
    case escapePressed
    case closePressed
}

enum NativeMicStatus: String, Equatable, Sendable {
    case off
    case starting
    case listening
    case muted
    case paused
    case unavailable

    var label: String {
        switch self {
        case .off: "Speak to SkyAgent"
        case .starting: "Starting voice…"
        case .listening: "Listening"
        case .muted: "Microphone muted"
        case .paused: "Voice paused"
        case .unavailable: "Voice unavailable"
        }
    }
}

struct VoiceInputState: Equatable, Sendable {
    var enabled: Bool = false
    var status: NativeMicStatus = .off
    var problem: String?
    var isConnecting: Bool = false
    var isReconnecting: Bool = false
    var hasStarted: Bool = false

    var isLive: Bool {
        status == .listening || status == .muted || status == .paused
    }
}

enum ActivityState: Equatable, Sendable {
    case none
    case working
    case idle
    case standby
    case paused
}

enum ActivitySource: Equatable, Sendable {
    case primary
    case usage
    case latency
    case denial
    case check
    case voiceFailure
    case workFailure
}

struct ComposerNotice: Identifiable, Equatable, Sendable {
    let id = UUID()
    var icon: String
    var label: String
    var actionTitle: String?
    var isDismissible: Bool = true
    var style: Style = .notice

    enum Style: Equatable, Sendable {
        case notice
        case safety
        case error
    }
}

struct ComposerState: Equatable, Sendable {
    var surface: ComposerSurface = .launcher
    var text: String = ""
    var form: GlassForm = .collapsed
    var work: ActivityState = .none
    var voiceInput: VoiceInputState = .init()
    var reasoning: ReasoningEffort = .low
    var showsReasoningEffort: Bool = false
    var canStop: Bool = false
    var stopShortcut: String = "⌘⇧."
    var hasSlowConnection: Bool = false
}
