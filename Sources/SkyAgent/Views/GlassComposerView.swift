import SwiftUI

struct GlassComposerView: View {
    @ObservedObject var model: AppModel
    @State private var editorHeight: CGFloat = 30

    private var isExpanded: Bool { model.composer.form == .expanded }
    private var isWorking: Bool { model.isWorking }

    var body: some View {
        Group {
            if isExpanded {
                expandedComposer
            } else {
                collapsedComposer
            }
        }
        .onHover { hovered in
            model.handleComposerAction(.setSurfaceHovered(hovered))
        }
    }

    // MARK: Collapsed / working capsule

    private var collapsedComposer: some View {
        GlassCapsule(tint: tintForSurface) {
            HStack(spacing: 8) {
                Text(collapsedText)
                    .font(SkyTypography.composerInput)
                    .foregroundStyle(Color.white.opacity(0.96))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .shadow(color: Color.black.opacity(0.18), radius: 2, x: 0, y: 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        model.handleComposerAction(.openTextInput)
                    }

                trailingControls(compact: true)
            }
            .padding(.leading, 28)
            .padding(.trailing, 12)
            .frame(height: 64)
        }
    }

    // MARK: Expanded editor capsule

    private var expandedComposer: some View {
        GlassCapsule(tint: tintForSurface) {
            HStack(alignment: editorHeight > 44 ? .bottom : .center, spacing: 8) {
                ComposerTextView(
                    text: $model.composer.text,
                    height: $editorHeight,
                    placeholder: "SkyAgent",
                    focusRequest: model.focusRequest,
                    fontSize: 22,
                    maxHeight: 132,
                    onSubmit: { model.handleComposerAction(.returnPressed) },
                    onEscape: { model.handleComposerAction(.escapePressed) }
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: max(30, editorHeight))
                .padding(.vertical, 2)

                trailingControls(compact: false)
            }
            .padding(.leading, 28)
            .padding(.trailing, 16)
            .padding(.vertical, isWorking ? 11 : 15)
            .frame(minHeight: 64)
        }
    }

    // MARK: Controls

    @ViewBuilder
    private func trailingControls(compact: Bool) -> some View {
        HStack(spacing: compact ? 6 : 5) {
            if !compact {
                ReasoningMenu(model: model, compact: false)
            } else if model.isHovered && !isWorking {
                ReasoningMenu(model: model, compact: true)
            }

            if model.isHovered && !model.isWorking && !compact {
                HoverCloseButton {
                    model.handleComposerAction(.closePressed)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }

            microphoneButton(compact: compact)

            if isWorking {
                GlassStopButton(
                    compact: compact,
                    isInteractive: true,
                    reconnecting: model.isReconnecting,
                    tooltip: model.isReconnecting ? "Reconnecting…" : "Stop and hide composer"
                ) {
                    model.handleComposerAction(.stop)
                }
                .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
        }
    }

    @ViewBuilder
    private func microphoneButton(compact: Bool) -> some View {
        let status = model.composer.voiceInput.status
        let tooltip: String = {
            switch status {
            case .off: return "Speak to SkyAgent"
            case .starting: return "Cancel voice connection"
            case .listening: return "Mute microphone"
            case .muted: return "Unmute microphone"
            case .paused: return "Voice paused"
            case .unavailable: return model.composer.voiceInput.problem ?? "Voice unavailable"
            }
        }()

        ComposerIconButton(
            tooltip: tooltip,
            isActive: status == .listening || status == .starting,
            size: compact ? 36 : 38
        ) {
            model.handleComposerAction(.toggleVoice)
        } icon: {
            if status == .starting {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
                    .frame(width: 18, height: 18)
            } else if status == .listening || status == .muted || status == .paused {
                if status == .listening {
                    WaveformGlyph(level: model.speechLevel, active: model.isSpeaking)
                } else {
                    SkyIcon(assetName: "composer-mic-muted", fallbackSymbol: "mic.slash.fill", size: 17)
                }
            } else {
                SkyIcon(assetName: "composer-mic", fallbackSymbol: "mic.fill", size: 19)
            }
        }
    }

    // MARK: Content

    private var collapsedText: String {
        if !model.composer.text.isEmpty {
            return model.composer.text
        }
        return "SkyAgent"
    }

    private var tintForSurface: Color {
        model.composer.voiceInput.isLive
            ? Color.skyAccent.opacity(0.28)
            : Color.skyAccent.opacity(0.22)
    }
}
