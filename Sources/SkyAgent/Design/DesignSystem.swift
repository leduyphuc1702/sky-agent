import AppKit
import SwiftUI

// MARK: - Resource access

enum SkyResources {
    static func url(_ name: String, _ ext: String, subdirectory: String? = nil) -> URL? {
        let subpaths: [String?] = [
            subdirectory.map { "Resources/\($0)" },
            subdirectory,
            "Resources",
            nil
        ]

        for subpath in subpaths {
            if let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: subpath) {
                return url
            }
        }
        for subpath in subpaths {
            if let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: subpath) {
                return url
            }
        }
        return nil
    }

    static func image(named name: String) -> NSImage? {
        if let image = NSImage(named: name) {
            return image
        }
        if let image = Bundle.module.image(forResource: name) {
            return image
        }
        return nil
    }

    static func markImage() -> NSImage? {
        guard let url = url("SkyAgentMark", "svg") else { return nil }
        return NSImage(contentsOf: url)
    }
}

// MARK: - Design tokens

extension Color {
    /// Exact accent from BlossomSurface.metal: float3(53, 102, 240) / 255.
    static let skyAccent = Color(red: 53.0 / 255.0, green: 102.0 / 255.0, blue: 240.0 / 255.0)
    static let skyAccentLight = Color(red: 122.0 / 255.0, green: 190.0 / 255.0, blue: 255.0 / 255.0)
    static let skyAccentDeep = Color(red: 31.0 / 255.0, green: 68.0 / 255.0, blue: 201.0 / 255.0)
    static let skyCyan = Color(red: 102.0 / 255.0, green: 206.0 / 255.0, blue: 255.0 / 255.0)

    static let skyInk = Color(red: 13.0 / 255.0, green: 24.0 / 255.0, blue: 56.0 / 255.0)
    static let skyInkSecondary = Color(red: 82.0 / 255.0, green: 91.0 / 255.0, blue: 122.0 / 255.0)
    static let skySurface = Color(red: 248.0 / 255.0, green: 249.0 / 255.0, blue: 253.0 / 255.0)

    static let skyDuskTop = Color(red: 11.0 / 255.0, green: 18.0 / 255.0, blue: 60.0 / 255.0)
    static let skyDuskMid = Color(red: 45.0 / 255.0, green: 55.0 / 255.0, blue: 139.0 / 255.0)
    static let skyDuskLow = Color(red: 112.0 / 255.0, green: 92.0 / 255.0, blue: 164.0 / 255.0)
    static let skyDawn = Color(red: 237.0 / 255.0, green: 165.0 / 255.0, blue: 124.0 / 255.0)

    static let skyGradient = LinearGradient(
        colors: [.skyDuskTop, .skyDuskMid, .skyDuskLow, .skyDawn],
        startPoint: .top,
        endPoint: .bottom
    )

    static let skyButtonGradient = LinearGradient(
        colors: [Color(red: 64.0 / 255.0, green: 128.0 / 255.0, blue: 255.0 / 255.0), .skyAccent],
        startPoint: .top,
        endPoint: .bottom
    )
}

enum SkyTypography {
    static let hero = Font.system(size: 34, weight: .semibold, design: .default)
    static let title = Font.system(size: 26, weight: .semibold, design: .default)
    static let heading = Font.system(size: 18, weight: .semibold, design: .default)
    static let body = Font.system(size: 15, weight: .regular, design: .default)
    static let callout = Font.system(size: 13, weight: .regular, design: .default)
    static let caption = Font.system(size: 11.5, weight: .medium, design: .default)
    static let composerInputSize: CGFloat = 17
    static let composerInput = Font.system(size: composerInputSize, weight: .regular, design: .default)
    static let platter = Font.system(size: 15, weight: .regular, design: .default)
    static let button = Font.system(size: 14, weight: .semibold, design: .default)
}

enum SkyMotion {
    /// Tuned against the 60 fps welcome video; exact constants live in SkyAgent's compiled code.
    static let glassMorph = Animation.spring(response: 0.36, dampingFraction: 0.82)
    static let platter = Animation.spring(response: 0.30, dampingFraction: 0.85)
    static let pop = Animation.spring(response: 0.28, dampingFraction: 0.78)
    static let notice = Animation.spring(response: 0.32, dampingFraction: 0.86)
    static let hover = Animation.easeOut(duration: 0.14)
    static let stepTransition = Animation.spring(response: 0.52, dampingFraction: 0.88)
}

// MARK: - Reusable layout constants

enum SkyMetrics {
    static let composerTopOffset: CGFloat = 12
    static let collapsedWidth: CGFloat = 400
    static let expandedWidth: CGFloat = 580
    static let orbWidth: CGFloat = 360
    static let capsuleHeight: CGFloat = 48
    static let horizontalPadding: CGFloat = 24
    static let panelHorizontalMargin: CGFloat = 24
    static let platterGap: CGFloat = 10
    static let cornerRadius: CGFloat = 20
}

// MARK: - Native Liquid Glass surfaces

struct GlassCapsule<Content: View>: View {
    var tint: Color = Color.skyAccent.opacity(0.22)
    var interactive: Bool = true
    var showsRim: Bool = true
    /// nil keeps the capsule; multi-line content uses a rounded rectangle so
    /// text never runs into the semicircular ends.
    var cornerRadius: CGFloat? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        if let cornerRadius {
            surface(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            surface(Capsule())
        }
    }

    private func surface<S: InsettableShape>(_ shape: S) -> some View {
        content()
            .glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
            .overlay {
                if showsRim {
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.90),
                                    Color.skyAccentLight.opacity(0.75),
                                    Color.skyAccent.opacity(0.72),
                                    Color.white.opacity(0.45)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.4
                        )
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if showsRim {
                    shape
                        .inset(by: 1.6)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.36),
                                    Color.skyAccentLight.opacity(0.18),
                                    Color.skyAccent.opacity(0.38)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.9
                        )
                        .allowsHitTesting(false)
                }
            }
            .shadow(color: Color.skyAccent.opacity(0.30), radius: 20, x: 0, y: 8)
            .shadow(color: Color.black.opacity(0.24), radius: 16, x: 0, y: 8)
    }
}

struct GlassRoundedSurface<Content: View>: View {
    var cornerRadius: CGFloat = 22
    var tint: Color = Color.skyAccent.opacity(0.06)
    var interactive: Bool = true
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .glassEffect(
                .regular.tint(tint).interactive(interactive),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.75),
                                Color.white.opacity(0.18),
                                Color.skyAccent.opacity(0.25)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
    }
}

struct GlassPlatterBackground: View {
    var tint: Color = Color.skyAccent.opacity(0.16)

    var body: some View {
        Capsule()
            .fill(.clear)
            .glassEffect(.regular.tint(tint).interactive(false), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.62),
                                Color.skyAccentLight.opacity(0.32),
                                Color.white.opacity(0.12)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
            .shadow(color: Color.black.opacity(0.20), radius: 14, x: 0, y: 6)
    }
}

// MARK: - Size reporting for the floating panel

struct SizePreferenceKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        value = nextValue()
    }
}

extension View {
    func reportSize(_ action: @escaping (CGSize) -> Void) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear
                    .preference(key: SizePreferenceKey.self, value: proxy.size)
            }
        )
        .onPreferenceChange(SizePreferenceKey.self) { size in
            guard size.width > 0, size.height > 0 else { return }
            action(size)
        }
    }
}

// MARK: - Small shared controls

struct SkyPrimaryButtonStyle: ButtonStyle {
    var prominent: Bool = true
    var width: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(SkyTypography.button)
            .foregroundStyle(prominent ? Color.white : Color.skyInk)
            .padding(.horizontal, 22)
            .padding(.vertical, 11)
            .frame(width: width)
            .background {
                if prominent {
                    Capsule().fill(Color.skyButtonGradient)
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.8))
                        .shadow(color: Color.skyAccent.opacity(0.32), radius: 10, y: 4)
                } else {
                    Capsule().fill(Color.white.opacity(0.72))
                        .overlay(Capsule().strokeBorder(Color.black.opacity(0.08), lineWidth: 1))
                }
            }
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct KeycapView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(Color.skyInk.opacity(0.82))
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.white.opacity(0.76))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.14), lineWidth: 0.8)
                    )
            }
    }
}
