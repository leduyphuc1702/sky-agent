import SwiftUI

/// Speech-reactive Blossom orb.
///
/// The silhouette and play cutout come from the original SkyAgent mark. The
/// palette follows the accent from BlossomSurface.metal: #3566F0, lighter
/// frosted highlights, and a dark navy cutout.
struct BlossomView: View {
    var level: Double = 0
    var speaking: Bool = false
    var working: Bool = false
    var size: CGFloat = 132

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let phase = reduceMotion ? 0 : t * (working ? 0.85 : 0.16)
            let breath = reduceMotion ? 1 : 1 + 0.016 * sin(t * 1.7)
            let clampedLevel = min(max(level, 0), 1)
            let punctuation = 1 + CGFloat(clampedLevel) * 0.075

            ZStack {
                // Soft accent bloom behind the glass petals.
                SkyAgentBlossomShape()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.skyAccent.opacity(0.36 + 0.20 * clampedLevel),
                                Color.skyCyan.opacity(0.16 + 0.10 * clampedLevel),
                                .clear
                            ],
                            center: .center,
                            startRadius: size * 0.14,
                            endRadius: size * 0.64
                        )
                    )
                    .scaleEffect(1.18 + 0.04 * CGFloat(clampedLevel))
                    .blur(radius: size * 0.065)

                // Main liquid-glass body.
                SkyAgentBlossomShape()
                    .fill(
                        AngularGradient(
                            gradient: Gradient(colors: [
                                Color(red: 0.34, green: 0.63, blue: 0.98),
                                Color(red: 0.64, green: 0.87, blue: 1.0),
                                Color(red: 0.42, green: 0.69, blue: 1.0),
                                Color(red: 0.75, green: 0.93, blue: 1.0),
                                Color(red: 0.34, green: 0.63, blue: 0.98)
                            ]),
                            center: .center,
                            angle: .degrees(phase * 22)
                        )
                    )
                    .overlay {
                        // Frosted pigment pools that drift with speech.
                        SkyAgentBlossomShape()
                            .fill(
                                RadialGradient(
                                    colors: [
                                        Color.white.opacity(0.58 + 0.16 * clampedLevel),
                                        Color(red: 0.80, green: 0.96, blue: 1.0).opacity(0.30 + 0.12 * clampedLevel),
                                        .clear
                                    ],
                                    center: UnitPoint(
                                        x: 0.37 + 0.045 * sin(phase * 1.3),
                                        y: 0.27 + 0.035 * cos(phase)
                                    ),
                                    startRadius: 2,
                                    endRadius: size * 0.48
                                )
                            )
                            .blendMode(.plusLighter)
                    }
                    .overlay {
                        // Cool depth along the lower edge.
                        SkyAgentBlossomShape()
                            .fill(
                                LinearGradient(
                                    colors: [.clear, .clear, Color.skyAccent.opacity(0.30)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .blendMode(.sourceAtop)
                    }
                    .overlay {
                        SkyAgentBlossomShape()
                            .stroke(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.96),
                                        Color.white.opacity(0.40),
                                        Color.skyAccent.opacity(0.55),
                                        Color.white.opacity(0.65)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: max(1.4, size * 0.014)
                            )
                    }
                    .overlay {
                        SkyAgentBlossomShape()
                            .inset(by: size * 0.03)
                            .stroke(
                                LinearGradient(
                                    colors: [.white.opacity(0.48), .clear, .skyAccent.opacity(0.34)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: max(0.9, size * 0.009)
                            )
                            .blur(radius: 0.4)
                    }
                    .shadow(color: Color.skyAccent.opacity(0.40), radius: size * 0.14, x: 0, y: size * 0.04)
                    .shadow(color: Color.black.opacity(0.20), radius: size * 0.09, x: 0, y: size * 0.055)
                    .scaleEffect(breath * punctuation)

                // Play cutout from the SkyAgent mark.
                SkyAgentCutoutShape()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.07, green: 0.14, blue: 0.31).opacity(0.94),
                                Color(red: 0.10, green: 0.20, blue: 0.44).opacity(0.86)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .shadow(color: .white.opacity(0.30), radius: 1.2, x: 0, y: 0.6)
                    .scaleEffect(breath * punctuation)
            }
            .frame(width: size, height: size)
            .opacity(reduceTransparency ? 0.96 : 1)
        }
        .accessibilityHidden(true)
    }
}
