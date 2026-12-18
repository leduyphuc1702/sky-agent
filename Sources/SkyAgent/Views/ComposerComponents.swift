import AppKit
import SwiftUI

// MARK: - Template icons (SF Symbol fallback)

struct SkyIcon: View {
    let assetName: String
    let fallbackSymbol: String
    var size: CGFloat = 18

    var body: some View {
        Group {
            if let image = SkyResources.image(named: assetName) {
                Image(nsImage: image)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                Image(systemName: fallbackSymbol)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.medium)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Composer text field with NSTextView behavior

struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var placeholder: String
    var focusRequest: Int
    var fontSize: CGFloat = 22
    var maxHeight: CGFloat = 140
    var onSubmit: () -> Void
    var onEscape: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let textView = ComposerNSTextView()
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 0, height: 1)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
        textView.textColor = .white
        textView.insertionPointColor = SkyColor.accentLight
        textView.onSubmit = onSubmit
        textView.onEscape = onEscape
        textView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        context.coordinator.textView = textView
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? ComposerNSTextView else { return }
        context.coordinator.parent = self
        textView.onSubmit = onSubmit
        textView.onEscape = onEscape
        textView.font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
        textView.insertionPointColor = SkyColor.accentLight

        if textView.string != text {
            context.coordinator.isUpdating = true
            let selected = textView.selectedRange()
            textView.string = text
            let length = text.utf16.count
            let clamped = max(0, min(selected.location, length))
            textView.setSelectedRange(NSRange(location: clamped, length: 0))
            context.coordinator.isUpdating = false
        }

        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async {
                guard let window = textView.window else { return }
                window.makeFirstResponder(textView)
                textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
            }
        }

        context.coordinator.recalculateHeight()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: NSTextView?
        var isUpdating = false
        var lastFocusRequest = -1

        init(_ parent: ComposerTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            if !isUpdating {
                parent.text = textView.string
            }
            recalculateHeight()
        }

        func recalculateHeight() {
            guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer else {
                return
            }
            layoutManager.ensureLayout(for: container)
            let used = layoutManager.usedRect(for: container)
            let proposed = max(30, min(parent.maxHeight, ceil(used.height) + 4))
            if abs(proposed - parent.height) > 0.5 {
                DispatchQueue.main.async { [parent] in
                    if abs(parent.height - proposed) > 0.5 {
                        parent.height = proposed
                    }
                }
            }
        }
    }
}

final class ComposerNSTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onEscape: (() -> Void)?
    private var currentPlaceholder: String = ""

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 36 || event.keyCode == 76 {
            if flags.contains(.shift) {
                super.keyDown(with: event)
            } else {
                onSubmit?()
            }
            return
        }
        if event.keyCode == 53 {
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }
        let placeholder = "SkyAgent" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 22),
            .foregroundColor: NSColor.white.withAlphaComponent(0.86)
        ]
        placeholder.draw(at: NSPoint(x: 0, y: textContainerInset.height), withAttributes: attributes)
    }
}

enum SkyColor {
    static let accentLight = NSColor(calibratedRed: 122.0 / 255.0, green: 190.0 / 255.0, blue: 1.0, alpha: 1)
}

// MARK: - Glass icon button

struct ComposerIconButton<Icon: View>: View {
    let tooltip: String
    var isActive: Bool = false
    var isEnabled: Bool = true
    var size: CGFloat = 34
    var action: () -> Void
    @ViewBuilder var icon: () -> Icon

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            icon()
                .foregroundStyle(isActive ? Color.white : Color.white.opacity(0.92))
                .frame(width: size, height: size)
                .background {
                    Circle()
                        .fill(Color.white.opacity(hovered ? 0.16 : 0.001))
                }
                .overlay {
                    if isActive {
                        Circle().strokeBorder(Color.skyAccentLight.opacity(0.65), lineWidth: 1)
                    }
                }
                .contentShape(Circle())
                .scaleEffect(hovered ? 1.05 : 1)
                .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { value in
            withAnimation(SkyMotion.hover) {
                hovered = value
            }
        }
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }
}

// MARK: - Microphone / waveform

struct MicrophoneGlyph: View {
    var status: NativeMicStatus
    var level: Double
    var speaking: Bool
    var muted: Bool

    var body: some View {
        switch status {
        case .listening:
            WaveformGlyph(level: level, active: speaking)
        case .muted:
            SkyIcon(assetName: "composer-mic-muted", fallbackSymbol: "mic.slash.fill", size: 17)
        default:
            SkyIcon(assetName: "composer-mic", fallbackSymbol: "mic.fill", size: 19)
        }
    }
}

struct WaveformGlyph: View {
    var level: Double
    var active: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.2) {
                ForEach(0..<4, id: \.self) { index in
                    let phase = Double(index) * 0.9
                    let energy = max(0, min(1, level))
                    let height = 5 + (active ? 12 : 5) * (0.35 + energy * 0.9) * (0.65 + 0.35 * abs(sin(t * 7 + phase)))
                    Capsule()
                        .fill(Color.white.opacity(0.95))
                        .frame(width: 2.4, height: min(20, height))
                }
            }
            .frame(width: 20, height: 20)
        }
    }
}

// MARK: - Stop face / button

struct GlassStopFace: View {
    var compact: Bool = false
    var reconnecting: Bool = false
    @State private var hovered = false

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color.white, Color(red: 0.93, green: 0.95, blue: 1.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 0.8))
                .shadow(color: Color.black.opacity(0.22), radius: 5, x: 0, y: 2)
                .shadow(color: Color.skyAccentLight.opacity(0.25), radius: 8, x: 0, y: 0)

            if reconnecting {
                ProgressView()
                    .controlSize(.small)
                    .tint(Color(red: 0.14, green: 0.16, blue: 0.22))
            } else {
                RoundedRectangle(cornerRadius: 3.2, style: .continuous)
                    .fill(Color(red: 0.14, green: 0.16, blue: 0.22))
                    .frame(width: compact ? 9 : 11, height: compact ? 9 : 11)
            }
        }
        .frame(width: compact ? 26 : 38, height: compact ? 26 : 38)
        .scaleEffect(hovered ? 1.05 : 1)
        .onHover { value in
            withAnimation(SkyMotion.hover) {
                hovered = value
            }
        }
    }
}

struct GlassStopButton: View {
    var compact: Bool = false
    var isInteractive: Bool = true
    var reconnecting: Bool = false
    var tooltip: String = "Stop and hide composer"
    var action: () -> Void
    @State private var pressed = false

    var body: some View {
        Button(action: action) {
            GlassStopFace(compact: compact, reconnecting: reconnecting)
        }
        .buttonStyle(.plain)
        .disabled(!isInteractive)
        .opacity(isInteractive ? 1 : 0.6)
        .scaleEffect(pressed ? 0.94 : 1)
        .onLongPressGesture(minimumDuration: 0.01, maximumDistance: 40, pressing: { value in
            pressed = value
        }, perform: {})
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }
}

// MARK: - Reasoning gauge menu

struct ReasoningMenu: View {
    @ObservedObject var model: AppModel
    var compact: Bool = false

    var body: some View {
        Menu {
            ForEach(ReasoningEffort.allCases) { effort in
                Button {
                    model.handleComposerAction(.selectReasoning(effort))
                } label: {
                    if effort == model.composer.reasoning {
                        Label(effort.title, systemImage: "checkmark")
                    } else {
                        Text(effort.title)
                    }
                }
            }
        } label: {
            SkyIcon(
                assetName: model.composer.reasoning.assetName,
                fallbackSymbol: model.composer.reasoning.fallbackSymbol,
                size: compact ? 16 : 18
            )
            .foregroundStyle(Color.white.opacity(0.9))
            .frame(width: compact ? 28 : 34, height: compact ? 28 : 34)
            .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Reasoning effort: \(model.composer.reasoning.title)")
        .accessibilityLabel("Reasoning effort")
    }
}

// MARK: - Hover close

struct HoverCloseButton: View {
    var action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            SkyIcon(assetName: "composer-dismiss", fallbackSymbol: "xmark", size: 13)
                .foregroundStyle(Color.white.opacity(0.9))
                .frame(width: 26, height: 26)
                .background {
                    Circle().fill(Color.white.opacity(hovered ? 0.22 : 0.12))
                }
                .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Close")
        .accessibilityLabel("Close")
    }
}
