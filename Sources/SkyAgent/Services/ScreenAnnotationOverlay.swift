import AppKit
import CoreGraphics

/// Click-through marks the agent draws on screen to point things out to the
/// user (`highlight` action): a ring around a point or a box around a region,
/// each with an optional label. Marks fade out on their own and are cleared
/// when a new task starts. Screenshots exclude SkyAgent's windows, so the
/// agent never sees its own marks.
@MainActor
final class ScreenAnnotationOverlay {
    static let shared = ScreenAnnotationOverlay()

    struct Mark {
        /// Top-left display coordinates (points).
        var rect: CGRect
        var isRing: Bool
        var label: String?
        var createdAt: Date
    }

    private var panel: NSPanel?
    private var view: OverlayView?
    private var fadeTimer: Timer?

    /// How long a mark stays fully visible before fading.
    private let lifetime: TimeInterval = 20
    private let fadeDuration: TimeInterval = 1.2

    private init() {}

    var count: Int { view?.marks.count ?? 0 }

    func ring(around point: CGPoint, radius: CGFloat = 34, label: String?) {
        add(Mark(
            rect: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2),
            isRing: true,
            label: label,
            createdAt: Date()
        ))
    }

    func box(from start: CGPoint, to end: CGPoint, label: String?) {
        let rect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        ).insetBy(dx: -6, dy: -6)
        add(Mark(rect: rect, isRing: false, label: label, createdAt: Date()))
    }

    func clear() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        view?.marks.removeAll()
        panel?.orderOut(nil)
    }

    private func add(_ mark: Mark) {
        let (panel, view) = ensurePanel()
        view.marks.append(mark)
        view.needsDisplay = true
        panel.orderFrontRegardless()
        if fadeTimer == nil {
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            fadeTimer = timer
        }
    }

    private func tick() {
        guard let view else { return }
        let now = Date()
        view.marks.removeAll { now.timeIntervalSince($0.createdAt) > lifetime + fadeDuration }
        view.now = now
        view.lifetime = lifetime
        view.fadeDuration = fadeDuration
        view.needsDisplay = true
        if view.marks.isEmpty { clear() }
    }

    private func ensurePanel() -> (NSPanel, OverlayView) {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        if let panel, let view {
            if panel.frame.size != bounds.size {
                panel.setFrame(NSRect(origin: .zero, size: bounds.size), display: false)
                view.frame = NSRect(origin: .zero, size: bounds.size)
            }
            return (panel, view)
        }
        let frame = NSRect(origin: .zero, size: bounds.size)
        let view = OverlayView(frame: frame)
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = view
        self.panel = panel
        self.view = view
        return (panel, view)
    }

    private final class OverlayView: NSView {
        var marks: [Mark] = []
        var now = Date()
        var lifetime: TimeInterval = 20
        var fadeDuration: TimeInterval = 1.2

        override var isFlipped: Bool { true }

        private let color = NSColor(calibratedRed: 1.0, green: 0.27, blue: 0.23, alpha: 1)

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            for mark in marks {
                let age = now.timeIntervalSince(mark.createdAt)
                let alpha = age <= lifetime ? 1 : max(0, 1 - (age - lifetime) / fadeDuration)
                guard alpha > 0 else { continue }

                let path = mark.isRing
                    ? NSBezierPath(ovalIn: mark.rect)
                    : NSBezierPath(roundedRect: mark.rect, xRadius: 8, yRadius: 8)
                path.lineWidth = 3.5
                NSColor.white.withAlphaComponent(0.85 * alpha).setStroke()
                let halo = path.copy() as! NSBezierPath
                halo.lineWidth = 6.5
                halo.stroke()
                color.withAlphaComponent(alpha).setStroke()
                path.stroke()

                guard let label = mark.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else {
                    continue
                }
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                    .foregroundColor: NSColor.white.withAlphaComponent(alpha)
                ]
                let text = label as NSString
                let size = text.size(withAttributes: attributes)
                var pill = NSRect(
                    x: mark.rect.minX,
                    y: mark.rect.maxY + 6,
                    width: min(size.width + 16, 420),
                    height: size.height + 8
                )
                // Keep the label on screen: flip above the mark near the bottom edge.
                if pill.maxY > bounds.maxY - 4 {
                    pill.origin.y = mark.rect.minY - pill.height - 6
                }
                pill.origin.x = min(max(4, pill.origin.x), bounds.maxX - pill.width - 4)
                color.withAlphaComponent(0.94 * alpha).setFill()
                NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
                text.draw(
                    with: pill.insetBy(dx: 8, dy: 4),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                    attributes: attributes
                )
            }
        }
    }
}
