import AppKit
import SwiftUI

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        ZStack {
            OnboardingBackground()
                .ignoresSafeArea()

            if model.step == .welcome {
                WelcomeStepView(model: model)
                    .transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    OnboardingTopBar(model: model)
                    stepContent
                        .id(model.step)
                        .transition(
                            .asymmetric(
                                insertion: .move(edge: .trailing).combined(with: .opacity),
                                removal: .move(edge: .leading).combined(with: .opacity)
                            )
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(width: 1080, height: 740)
        .animation(SkyMotion.stepTransition, value: model.step)
        .onChange(of: model.step) { _, newValue in
            if newValue == .permissions {
                model.startPermissionPolling()
            } else {
                model.stopPermissionPolling()
            }
        }
        .onAppear {
            if model.step == .permissions {
                model.startPermissionPolling()
            }
            model.refreshPermissions()
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch model.step {
        case .welcome:
            WelcomeStepView(model: model)
        case .permissions:
            PermissionsStepView(model: model)
        case .microphone:
            MicrophoneStepView(model: model)
        case .videoSearch, .flyerAnnotate, .expenseForm, .scheduleMeeting,
             .podcastTrim, .readablePoster, .removeDuplicates:
            if let exercise = PracticeExercise.exercise(for: model.step) {
                PracticeStepView(model: model, exercise: exercise)
            }
        case .finish, .openingLauncher, .complete:
            FinishStepView(model: model)
        }
    }
}

// MARK: - Background + top bar

struct OnboardingBackground: View {
    var body: some View {
        ZStack {
            Color(red: 0.965, green: 0.973, blue: 0.992)
            RadialGradient(
                colors: [Color.skyAccent.opacity(0.16), .clear],
                center: UnitPoint(x: 0.12, y: 0.04),
                startRadius: 10,
                endRadius: 520
            )
            RadialGradient(
                colors: [Color.skyCyan.opacity(0.14), .clear],
                center: UnitPoint(x: 0.92, y: 0.96),
                startRadius: 10,
                endRadius: 620
            )
            RadialGradient(
                colors: [Color(red: 0.66, green: 0.56, blue: 1.0).opacity(0.08), .clear],
                center: UnitPoint(x: 0.8, y: 0.08),
                startRadius: 10,
                endRadius: 380
            )
        }
    }
}

struct OnboardingTopBar: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                BrandMarkView(size: 26, tint: .skyAccent)
                Text("SkyAgent")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.skyInk)
            }
            .padding(.leading, 86)

            Spacer()

            if let number = model.practiceNumber {
                HStack(spacing: 6) {
                    ForEach(1...7, id: \.self) { index in
                        Capsule()
                            .fill(index == number ? Color.skyAccent : (index < number ? Color.skyAccent.opacity(0.42) : Color.skyInk.opacity(0.12)))
                            .frame(width: index == number ? 22 : 7, height: 7)
                    }
                }
            }

            Spacer()

            if model.canGoBack {
                Button {
                    model.back()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Back")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(Color.skyInkSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Color.white.opacity(0.72)))
                    .overlay(Capsule().strokeBorder(Color.black.opacity(0.06), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }

            Color.clear.frame(width: 64, height: 1)
        }
        .frame(height: 64)
        .padding(.horizontal, 28)
        .padding(.top, 30)
    }
}

// MARK: - Welcome

struct WelcomeStepView: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        ZStack(alignment: .top) {
            WelcomeHeroAnimation()
                .frame(width: 1080, height: 740)
                .clipped()

            LinearGradient(
                colors: [Color.black.opacity(0.28), .clear, .clear, Color.black.opacity(0.62)],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 9) {
                        BrandMarkView(size: 28, tint: .white)
                        Text("SkyAgent")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .padding(.leading, 86)
                    Spacer()
                    Text("NATIVE SWIFT · LOCAL AX ENGINE")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(1.4)
                        .foregroundStyle(.white.opacity(0.76))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.white.opacity(0.10)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                }
                .padding(.top, 34)
                .padding(.trailing, 28)

                Spacer()

                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(OnboardingCopy.welcomeTitle)
                            .font(.system(size: 48, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.3), radius: 16, y: 4)
                        Text(OnboardingCopy.welcomeSubtitle)
                            .font(.system(size: 20, weight: .regular))
                            .foregroundStyle(.white.opacity(0.9))
                            .lineSpacing(4)
                            .shadow(color: .black.opacity(0.28), radius: 10, y: 2)
                    }

                    Spacer()

                    Button("Get Started") {
                        model.advance()
                    }
                    .buttonStyle(SkyPrimaryButtonStyle(width: 180))
                }
                .padding(.horizontal, 56)
                .padding(.bottom, 50)
            }
        }
        .frame(width: 1080, height: 740)
    }
}

/// Fully native, looping motion hero for the welcome step. Replaces the
/// bundled promo video with an animated dusk-sky scene: a glass
/// composer that types example requests, a status pill, orbiting rings around
/// the liquid-glass Blossom, drifting aurora light and twinkling stars. No
/// video file, no third-party branding, 60 fps and respects Reduce Motion.
struct WelcomeHeroAnimation: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let prompts = [
        "Clean up my Downloads folder",
        "Book 30 minutes when we’re all free",
        "Compute 84 × 27 and tell me the result"
    ]
    private let statuses = [
        "Sorting files by type",
        "Finding a free slot",
        "Clicking with Accessibility"
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 2.4 : timeline.date.timeIntervalSinceReferenceDate
            GeometryReader { proxy in
                let size = proxy.size
                let cycle: Double = 4.4
                let fullCycle = cycle * Double(prompts.count)
                let phase = t.truncatingRemainder(dividingBy: fullCycle)
                let promptIndex = min(prompts.count - 1, Int(phase / cycle))
                let local = phase - Double(promptIndex) * cycle
                let visibleChars = min(prompts[promptIndex].count, Int(local * 24))
                let promptText = String(prompts[promptIndex].prefix(visibleChars))
                let caretOpacity = local.truncatingRemainder(dividingBy: 0.9) < 0.45 ? 1.0 : 0.15
                let status = statuses[promptIndex]

                ZStack {
                    // Dusk sky.
                    LinearGradient(
                        colors: [
                            Color(red: 0.04, green: 0.06, blue: 0.19),
                            Color(red: 0.10, green: 0.13, blue: 0.36),
                            Color(red: 0.27, green: 0.22, blue: 0.52),
                            Color(red: 0.66, green: 0.39, blue: 0.54),
                            Color(red: 0.95, green: 0.62, blue: 0.44)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )

                    // Drifting aurora glows.
                    Circle()
                        .fill(Color.skyAccent.opacity(0.38))
                        .frame(width: 620, height: 620)
                        .blur(radius: 130)
                        .position(
                            x: size.width * 0.24 + CGFloat(sin(t * 0.17)) * 46,
                            y: size.height * 0.36 + CGFloat(cos(t * 0.13)) * 34
                        )
                    Circle()
                        .fill(Color.skyCyan.opacity(0.20))
                        .frame(width: 500, height: 500)
                        .blur(radius: 120)
                        .position(
                            x: size.width * 0.76 + CGFloat(cos(t * 0.11)) * 40,
                            y: size.height * 0.34 + CGFloat(sin(t * 0.19)) * 30
                        )
                    Circle()
                        .fill(Color(red: 1.0, green: 0.58, blue: 0.46).opacity(0.22))
                        .frame(width: 520, height: 520)
                        .blur(radius: 120)
                        .position(x: size.width * 0.64, y: size.height * 0.92)

                    // Twinkling star field.
                    Canvas { context, canvasSize in
                        for i in 0..<84 {
                            let sx = (Double((i * 73) % 997) / 997.0) * canvasSize.width
                            let sy = (Double((i * 197) % 613) / 613.0) * canvasSize.height * 0.62 + 12
                            let brightness = 0.24 + 0.48 * (0.5 + 0.5 * sin(t * (0.7 + Double(i % 5) * 0.16) + Double(i)))
                            let radius = 0.8 + Double(i % 3) * 0.55
                            let rect = CGRect(x: sx - radius, y: sy - radius, width: radius * 2, height: radius * 2)
                            context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(brightness)))
                        }
                    }

                    // Orbiting rings around the blossom.
                    ForEach(0..<3, id: \.self) { ring in
                        let diameter = 330 + CGFloat(ring) * 96
                        Circle()
                            .stroke(Color.white.opacity(0.16 - Double(ring) * 0.04), lineWidth: 1)
                            .frame(width: diameter, height: diameter)
                            .scaleEffect(x: 1, y: 0.62)
                            .rotationEffect(.degrees(Double(ring) * 18 + t * 3))
                            .position(x: size.width * 0.79, y: size.height * 0.43)
                    }

                    // Branded liquid-glass Blossom.
                    BlossomView(
                        level: 0.16 + 0.07 * (0.5 + 0.5 * sin(t * 1.15)),
                        speaking: false,
                        working: true,
                        size: 292
                    )
                    .position(x: size.width * 0.79, y: size.height * 0.43 + CGFloat(sin(t * 0.85)) * 9)

                    // Frosted app window backing.
                    RoundedRectangle(cornerRadius: 30, style: .continuous)
                        .fill(.ultraThinMaterial.opacity(0.55))
                        .overlay(
                            RoundedRectangle(cornerRadius: 30, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                        )
                        .frame(width: 560, height: 220)
                        .shadow(color: .black.opacity(0.28), radius: 30, y: 16)
                        .position(x: size.width * 0.41, y: size.height * 0.42)

                    // Animated mock composer + streamed status pill.
                    VStack(spacing: 14) {
                        HStack(spacing: 12) {
                            BrandMarkView(size: 24, tint: .white)
                            Text(promptText.isEmpty ? "Ask SkyAgent anything…" : promptText)
                                .font(.system(size: 19, weight: .medium))
                                .foregroundStyle(.white.opacity(visibleChars > 0 ? 0.96 : 0.52))
                                .lineLimit(1)
                            Rectangle()
                                .fill(Color.white.opacity(caretOpacity))
                                .frame(width: 2, height: 22)
                            Spacer(minLength: 8)
                            Image(systemName: "mic.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.85))
                            Circle()
                                .fill(Color.white.opacity(0.92))
                                .frame(width: 26, height: 26)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(Color(red: 0.08, green: 0.12, blue: 0.28))
                                        .frame(width: 9, height: 9)
                                )
                        }
                        .padding(.horizontal, 22)
                        .frame(width: 510, height: 72)
                        .background {
                            Capsule()
                                .fill(Color(red: 0.10, green: 0.14, blue: 0.34).opacity(0.78))
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            LinearGradient(
                                                colors: [Color.white.opacity(0.65), Color.skyAccent.opacity(0.75), Color.skyCyan.opacity(0.55)],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            ),
                                            lineWidth: 1.6
                                        )
                                )
                        }
                        .shadow(color: Color.skyAccent.opacity(0.35), radius: 22, y: 8)

                        HStack(spacing: 8) {
                            Circle()
                                .fill(Color.skyCyan)
                                .frame(width: 6, height: 6)
                                .shadow(color: Color.skyCyan, radius: 4)
                            Text(status)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.white.opacity(0.86))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color.white.opacity(0.11)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 1))
                    }
                    .position(x: size.width * 0.41, y: size.height * 0.43)

                    // Floating product-proof chips.
                    uspChip("7 / 7 clicks via AX", x: size.width * 0.75, y: size.height * 0.71)
                    uspChip("5 actions per batch", x: size.width * 0.20, y: size.height * 0.24)
                    uspChip("vi-VN · on-device voice", x: size.width * 0.82, y: size.height * 0.21)
                }
                .frame(width: size.width, height: size.height)
            }
        }
        .accessibilityHidden(true)
    }

    private func uspChip(_ text: String, x: CGFloat, y: CGFloat) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkle")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.skyCyan)
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(Capsule().fill(Color.black.opacity(0.26)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
        .position(x: x, y: y)
    }
}

// MARK: - Permissions

struct PermissionsStepView: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Text(OnboardingCopy.permissionsTitle)
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(Color.skyInk)
                Text(OnboardingCopy.permissionsSubtitle)
                    .font(.system(size: 16))
                    .foregroundStyle(Color.skyInkSecondary)
            }
            .padding(.top, 8)

            HStack(spacing: 20) {
                PermissionCard(
                    iconName: "Accessibility",
                    symbol: "accessibility",
                    title: OnboardingCopy.accessibilityTitle,
                    subtitle: OnboardingCopy.accessibilitySubtitle,
                    granted: model.accessibilityGranted,
                    action: { model.openAccessibilitySettings() }
                )
                PermissionCard(
                    iconName: "Screenshot",
                    symbol: "rectangle.dashed.badge.record",
                    title: OnboardingCopy.screenRecordingTitle,
                    subtitle: OnboardingCopy.screenRecordingSubtitle,
                    granted: model.screenRecordingGranted,
                    action: { model.openScreenRecordingSettings() }
                )
            }
            .padding(.horizontal, 64)
            .padding(.top, 26)

            Spacer(minLength: 10)

            if let keyboard = SkyResources.url("OnboardingKeyboard@2x", "png").flatMap({ NSImage(contentsOf: $0) }) {
                Image(nsImage: keyboard)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: 620, maxHeight: 250)
                    .shadow(color: Color.black.opacity(0.10), radius: 18, y: 8)
            }

            Spacer(minLength: 10)

            VStack(spacing: 8) {
                Button("Continue") {
                    model.advance()
                }
                .buttonStyle(SkyPrimaryButtonStyle(width: 200))
                .disabled(!model.canContinueFromPermissions)
                .opacity(model.canContinueFromPermissions ? 1 : 0.45)

                if !model.canContinueFromPermissions {
                    Text("Waiting for both permissions to be allowed…")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.skyInkSecondary.opacity(0.8))
                }
            }
            .padding(.bottom, 34)
        }
    }
}

struct PermissionCard: View {
    let iconName: String
    let symbol: String
    let title: String
    let subtitle: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.skyAccent, Color.skyAccentDeep],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 54, height: 54)
                    SkyIcon(assetName: iconName, fallbackSymbol: symbol, size: 28)
                        .foregroundStyle(.white)
                }
                .shadow(color: Color.skyAccent.opacity(0.28), radius: 10, y: 4)

                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.skyInk)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)
            }

            Text(subtitle)
                .font(.system(size: 13.5))
                .foregroundStyle(Color.skyInkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            Button(action: action) {
                HStack(spacing: 6) {
                    Image(systemName: granted ? "checkmark.circle.fill" : "arrow.up.forward.app")
                        .font(.system(size: 12, weight: .semibold))
                    Text(granted ? "Allowed" : "Open System Settings")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(granted ? Color(red: 0.12, green: 0.60, blue: 0.36) : Color.skyAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background {
                    Capsule()
                        .fill(granted ? Color(red: 0.12, green: 0.60, blue: 0.36).opacity(0.10) : Color.skyAccent.opacity(0.09))
                }
            }
            .buttonStyle(.plain)
            .disabled(granted)
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 196, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color.white.opacity(0.86))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(granted ? Color.green.opacity(0.28) : Color.black.opacity(0.07), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.07), radius: 16, y: 6)
        }
    }
}

// MARK: - Microphone

struct MicrophoneStepView: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.skyAccent.opacity(0.20), .clear],
                            center: .center,
                            startRadius: 10,
                            endRadius: 190
                        )
                    )
                    .frame(width: 330, height: 330)
                    .blur(radius: 16)

                BlossomView(level: 0.2, speaking: false, working: false, size: 168)
            }
            .frame(height: 230)

            Text(OnboardingCopy.microphoneTitle)
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(Color.skyInk)
                .padding(.top, 10)
            Text(OnboardingCopy.microphoneSubtitle)
                .font(.system(size: 16))
                .foregroundStyle(Color.skyInkSecondary)
                .padding(.top, 8)

            VStack(spacing: 12) {
                if model.microphoneDenied {
                    Text("Microphone access is off. You can enable it in System Settings or continue without voice.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color.skyInkSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)

                    HStack(spacing: 12) {
                        Button("Open System Settings") {
                            model.openMicrophoneSettings()
                        }
                        .buttonStyle(SkyPrimaryButtonStyle(width: 200))

                        Button(OnboardingCopy.continueWithoutVoice) {
                            model.continueWithoutVoice()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Color.skyAccent)
                    }
                } else {
                    Button {
                        model.requestMicrophone()
                    } label: {
                        HStack(spacing: 8) {
                            if model.microphonePhase == .requesting {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            }
                            Text(model.microphonePhase == .requesting ? "Requesting…" : "Continue")
                        }
                    }
                    .buttonStyle(SkyPrimaryButtonStyle(width: 220))
                    .disabled(model.microphonePhase == .requesting)

                    Button(OnboardingCopy.continueWithoutVoice) {
                        model.continueWithoutVoice()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Color.skyAccent)
                }
            }
            .padding(.top, 26)

            Spacer()
        }
    }
}

// MARK: - Finish

struct FinishStepView: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 8)

            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.skyAccent.opacity(0.18), .clear],
                            center: .center,
                            startRadius: 4,
                            endRadius: 100
                        )
                    )
                    .frame(width: 190, height: 190)
                BrandMarkView(size: 78, tint: .skyAccent)
            }
            .frame(height: 110)

            Text(OnboardingCopy.finishTitle)
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(Color.skyInk)
                .padding(.top, 10)
            Text(OnboardingCopy.finishSubtitle)
                .font(.system(size: 16))
                .foregroundStyle(Color.skyInkSecondary)
                .padding(.top, 8)

            if let keyboard = SkyResources.url("OnboardingKeyboard@2x", "png").flatMap({ NSImage(contentsOf: $0) }) {
                Image(nsImage: keyboard)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: 660, maxHeight: 270)
                    .padding(.top, 16)
            }

            HStack(spacing: 16) {
                ShortcutCard(label: "Open SkyAgent", keys: ["⌥", "Space"])
                ShortcutCard(label: "Stop", keys: ["⌘", "⇧", "."])
            }
            .padding(.top, 18)

            Button("Open SkyAgent") {
                model.finish()
            }
            .buttonStyle(SkyPrimaryButtonStyle(width: 220))
            .padding(.top, 24)

            Spacer(minLength: 12)
        }
    }
}

struct ShortcutCard: View {
    let label: String
    let keys: [String]

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Color.skyInk)
            HStack(spacing: 5) {
                ForEach(keys, id: \.self) { key in
                    KeycapView(text: key)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.82))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.06), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.05), radius: 8, y: 3)
        }
    }
}
