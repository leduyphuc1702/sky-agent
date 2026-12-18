import SwiftUI

struct ActivityPlatterView: View {
    @ObservedObject var model: AppModel
    @State private var hovered = false

    var body: some View {
        Group {
            if model.isReconnecting {
                reconnectingPill
            } else if let title = model.activityTitle {
                activityPill(title)
            }
        }
        .onHover { value in
            withAnimation(SkyMotion.hover) {
                hovered = value
            }
        }
    }

    private var reconnectingPill: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .tint(.white)
            Text("Reconnecting in (\(model.reconnectingSeconds))… Escape cancels.")
                .font(SkyTypography.platter)
                .foregroundStyle(Color.white.opacity(0.96))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(GlassPlatterBackground(tint: Color.orange.opacity(0.14)))
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
        .accessibilityElement(children: .combine)
    }

    private func activityPill(_ title: String) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Text(title)
                    .font(SkyTypography.platter)
                    .foregroundStyle(Color.white.opacity(0.96))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .id(title)
                    .transition(.opacity)
            }
            .frame(maxWidth: 420)
            .clipped()

            if model.isWorking {
                if hovered {
                    if model.takeoverPhase.isWaitingForUser {
                        Button {
                            model.resumeNowFromUser()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 8, weight: .bold))
                                Text("Resume")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.skyAccent.opacity(0.60)))
                        }
                        .buttonStyle(.plain)
                        .help("Resume now")
                        .transition(.opacity)
                    } else {
                        KeycapView(text: "⌘⇧.")
                            .transition(.opacity)
                    }
                }
                if hovered {
                    Button {
                        model.handleComposerAction(.stop)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.9))
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(Color.white.opacity(0.16)))
                    }
                    .buttonStyle(.plain)
                    .help("Stop and hide composer")
                    .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(GlassPlatterBackground())
        .animation(SkyMotion.platter, value: title)
        .animation(SkyMotion.hover, value: hovered)
        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
    }
}

struct GlassNoticePill: View {
    @ObservedObject var model: AppModel
    let notice: ComposerNotice
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: notice.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(noticeColor)
                .frame(width: 18, height: 18)

            Text(notice.label)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.96))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            if let actionTitle = notice.actionTitle {
                Button(actionTitle) {
                    model.performNoticeAction()
                }
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.skyAccentLight)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .fixedSize(horizontal: true, vertical: false)
                .background {
                    Capsule().fill(Color.white.opacity(hovered ? 0.16 : 0.10))
                }
                .help(actionTitle)
            }

            if notice.isDismissible {
                Button {
                    model.dismissNotice()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.8))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            shape
                .fill(.clear)
                .glassEffect(.regular.tint(noticeTint).interactive(false), in: shape)
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.45), noticeColor.opacity(0.35), Color.white.opacity(0.08)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                }
                .shadow(color: Color.black.opacity(0.18), radius: 12, y: 5)
        }
        .onHover { value in
            withAnimation(SkyMotion.hover) { hovered = value }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .top)))
        .accessibilityElement(children: .combine)
    }

    private var noticeColor: Color {
        switch notice.style {
        case .notice: Color.skyAccentLight
        case .safety: Color(red: 1.0, green: 0.80, blue: 0.35)
        case .error: Color(red: 1.0, green: 0.55, blue: 0.50)
        }
    }

    private var noticeTint: Color {
        switch notice.style {
        case .notice: Color.skyAccent.opacity(0.12)
        case .safety: Color.orange.opacity(0.16)
        case .error: Color.red.opacity(0.14)
        }
    }
}

// MARK: - Shared-control resume countdown

struct TakeoverCountdownPill: View {
    @ObservedObject var model: AppModel
    let seconds: Int
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "play.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.skyAccentLight)

            Text("Resuming in \(seconds)s…")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.96))
                .contentTransition(.numericText())

            Spacer(minLength: 8)

            Button("Resume now") {
                model.resumeNowFromUser()
            }
            .buttonStyle(.plain)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.skyAccentLight)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .fixedSize(horizontal: true, vertical: false)
            .background {
                Capsule().fill(Color.white.opacity(hovered ? 0.18 : 0.10))
            }
            .help("Resume now")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            shape
                .fill(.clear)
                .glassEffect(.regular.tint(Color.skyAccent.opacity(0.20)).interactive(false), in: shape)
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.55),
                                Color.skyAccentLight.opacity(0.55),
                                Color.white.opacity(0.12)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                }
                .shadow(color: Color.black.opacity(0.18), radius: 12, y: 5)
        }
        .onHover { value in
            withAnimation(SkyMotion.hover) { hovered = value }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .top)))
        .accessibilityElement(children: .combine)
    }
}
