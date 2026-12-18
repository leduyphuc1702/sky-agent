import SwiftUI

struct VoiceOrbView: View {
    @ObservedObject var model: AppModel
    @State private var hovered = false

    private var status: NativeMicStatus { model.composer.voiceInput.status }

    var body: some View {
        VStack(spacing: 2) {
            BlossomView(
                level: model.speechLevel,
                speaking: model.isSpeaking,
                working: model.isWorking,
                size: 132
            )
            .contentShape(Circle())
            .onTapGesture {
                model.expandVoiceInput()
            }
            .help("Expand voice input")

            statusPill
                .padding(.top, -2)

            if status == .listening || status == .muted {
                let transcript = model.voiceTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                if !transcript.isEmpty {
                    Text(transcript)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.95))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .frame(maxWidth: 340)
                        .background(GlassPlatterBackground())
                        .transition(.opacity)
                        .accessibilityLabel("Voice transcript: \(transcript)")
                }
            }

            if hovered {
                controls
                    .padding(.top, 6)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(SkyMotion.hover, value: hovered)
        .onHover { value in
            withAnimation(SkyMotion.hover) {
                hovered = value
            }
        }
        .contextMenu {
            Button("Expand voice input") {
                model.expandVoiceInput()
            }
            if model.composer.voiceInput.isConnecting || status == .starting {
                Button("Cancel voice connection") {
                    model.handleComposerAction(.cancelVoiceStartup)
                }
            } else if status == .listening || status == .muted {
                Button(status == .muted ? "Unmute microphone" : "Mute microphone") {
                    model.handleComposerAction(.toggleMicrophoneMute)
                }
            }
            if model.isWorking {
                Divider()
                Button("Stop and hide composer") {
                    model.handleComposerAction(.stop)
                }
            }
        }
    }

    private var statusPill: some View {
        HStack(spacing: 6) {
            Button {
                statusPillTapped()
            } label: {
                HStack(spacing: 8) {
                    Text(statusLabel)
                        .font(SkyTypography.platter)
                        .foregroundStyle(Color.white.opacity(0.97))
                        .shadow(color: Color.black.opacity(0.2), radius: 2, y: 1)

                    if status != .listening {
                        statusAccessory
                    }
                }
                .padding(.leading, 20)
                .padding(.trailing, showsStopInPill ? 4 : 20)
                .padding(.vertical, 8)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(statusHelp)
            .accessibilityLabel(statusLabel)

            if showsStopInPill {
                GlassStopButton(compact: true, tooltip: "Stop and hide composer") {
                    model.handleComposerAction(.stop)
                }
                .padding(.trailing, 8)
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .frame(minHeight: 42)
        .background(GlassPlatterBackground())
        .animation(SkyMotion.hover, value: showsStopInPill)
    }

    private var showsStopInPill: Bool {
        status == .listening || status == .muted || status == .paused || model.isWorking
    }

    private func statusPillTapped() {
        if model.composer.voiceInput.isConnecting || status == .starting {
            model.handleComposerAction(.cancelVoiceStartup)
        } else if status == .listening || status == .muted || status == .paused {
            model.handleComposerAction(.toggleMicrophoneMute)
        } else if status == .unavailable {
            model.handleComposerAction(.toggleVoice)
        } else {
            model.expandVoiceInput()
        }
    }

    private var statusLabel: String {
        if model.composer.voiceInput.isConnecting || status == .starting {
            return "Starting voice…"
        }
        switch status {
        case .listening:
            return model.isVoiceResponding ? "Speaking…" : (model.isSpeaking ? "Listening…" : "Listening")
        case .muted:
            return "Microphone muted"
        case .paused:
            return "Voice paused"
        case .unavailable:
            return "Voice unavailable"
        case .off:
            return "Speak to SkyAgent"
        case .starting:
            return "Starting voice…"
        }
    }

    private var statusHelp: String {
        switch status {
        case .starting: return "Cancel voice connection"
        case .listening: return "Mute microphone"
        case .muted, .paused: return "Unmute microphone"
        case .unavailable: return "Voice unavailable"
        case .off: return "Speak to SkyAgent"
        }
    }

    @ViewBuilder
    private var statusAccessory: some View {
        if model.composer.voiceInput.isConnecting || status == .starting {
            ProgressView()
                .controlSize(.small)
                .tint(.white)
                .scaleEffect(0.82)
        } else if status == .muted || status == .paused {
            Image(systemName: "mic.slash.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.9))
        } else if status == .unavailable {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(red: 1.0, green: 0.82, blue: 0.42))
        } else if status == .off {
            Image(systemName: "mic.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.9))
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            ComposerIconButton(tooltip: "Expand voice input", size: 32) {
                model.expandVoiceInput()
            } icon: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12, weight: .semibold))
            }

            if status == .listening || status == .muted || status == .paused {
                ComposerIconButton(
                    tooltip: status == .muted ? "Unmute microphone" : "Mute microphone",
                    isActive: status == .muted,
                    size: 32
                ) {
                    model.handleComposerAction(.toggleMicrophoneMute)
                } icon: {
                    SkyIcon(
                        assetName: status == .muted ? "composer-mic-muted" : "composer-mic",
                        fallbackSymbol: status == .muted ? "mic.slash.fill" : "mic.fill",
                        size: 16
                    )
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.black.opacity(0.18)))
    }
}
