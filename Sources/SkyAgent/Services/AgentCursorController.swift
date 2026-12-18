import AppKit
import CoreGraphics
import QuartzCore

/// The visible SkyAgent agent pointer. Drawn at the SkyAgent arrow silhouette
/// (CUACursor.tiff) with an accent click pulse in its own click-through panel.
/// While the agent controls the pointer, the hardware cursor is hidden; when
/// the user touches the mouse or keyboard, the overlay yields and the system
/// cursor comes back immediately.
@MainActor
final class AgentCursorController {
    private static let viewSize: CGFloat = 140
    private static let cursorSize: CGFloat = 28
    private static let hotspot: CGPoint = CGPoint(x: 5, y: 5) // from image top-left

    private var panel: NSPanel?
    private var cursorView: AgentCursorView?
    private let screenSize: CGSize
    private(set) var position: CGPoint = .zero
    private(set) var isVisible = false
    private var systemCursorHidden = false
    private var pulseTask: Task<Void, Never>?

    init() {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        self.screenSize = bounds.size
    }

    // MARK: Presentation

    func show(at point: CGPoint) {
        ensurePanel()
        if !isVisible {
            position = point
            isVisible = true
            updateView()
            panel?.orderFrontRegardless()
        }
    }

    func move(
        to target: CGPoint,
        duration: TimeInterval,
        isInterrupted: @escaping () -> Bool,
        onPosition: ((CGPoint) -> Void)? = nil
    ) async -> Bool {
        ensurePanel()
        if !isVisible {
            show(at: position == .zero ? target : position)
        }
        if isInterrupted() || Task.isCancelled { return false }

        if duration <= 0.001 {
            position = target
            updateView()
            onPosition?(target)
            return !isInterrupted()
        }

        let start = position
        let started = CACurrentMediaTime()
        while true {
            if isInterrupted() || Task.isCancelled { return false }
            let elapsed = CACurrentMediaTime() - started
            let t = min(1, max(0, elapsed / duration))
            let eased = Self.easeInOutCubic(t)
            let point = CGPoint(
                x: start.x + (target.x - start.x) * CGFloat(eased),
                y: start.y + (target.y - start.y) * CGFloat(eased)
            )
            position = point
            updateView()
            onPosition?(point)
            if t >= 1 { return true }
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    func pulse(at point: CGPoint) {
        ensurePanel()
        pulseTask?.cancel()
        cursorView?.pulseProgress = 0
        cursorView?.needsDisplay = true
        pulseTask = Task { @MainActor [weak self] in
            let started = CACurrentMediaTime()
            let duration: TimeInterval = 0.38
            while !Task.isCancelled {
                let t = min(1, (CACurrentMediaTime() - started) / duration)
                self?.cursorView?.pulseProgress = CGFloat(t)
                self?.cursorView?.needsDisplay = true
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(16))
            }
            self?.cursorView?.pulseProgress = nil
            self?.cursorView?.needsDisplay = true
        }
    }

    func hide() {
        pulseTask?.cancel()
        pulseTask = nil
        cursorView?.pulseProgress = nil
        cursorView?.needsDisplay = true
        isVisible = false
        panel?.orderOut(nil)
    }

    /// Called when the user takes over: immediately restore the real pointer.
    func yieldToUser() {
        showSystemCursor()
        hide()
    }

    func cleanup() {
        showSystemCursor()
        hide()
    }

    // MARK: System cursor visibility

    func hideSystemCursor() {
        guard !systemCursorHidden else { return }
        systemCursorHidden = true
        CGDisplayHideCursor(CGMainDisplayID())
    }

    func showSystemCursor() {
        guard systemCursorHidden else { return }
        systemCursorHidden = false
        CGDisplayShowCursor(CGMainDisplayID())
    }

    var isHidingSystemCursor: Bool { systemCursorHidden }

    // MARK: Preview (Developer / View menu)

    /// Moves the agent cursor around the screen without clicking anything.
    func preview(isCancelled: @escaping () -> Bool) async {
        let start = CGEvent(source: nil)?.location ?? CGPoint(x: screenSize.width / 2, y: screenSize.height / 2)
        show(at: start)
        let points = [
            CGPoint(x: screenSize.width * 0.34, y: screenSize.height * 0.36),
            CGPoint(x: screenSize.width * 0.63, y: screenSize.height * 0.42),
            CGPoint(x: screenSize.width * 0.50, y: screenSize.height * 0.66)
        ]
        for point in points {
            if isCancelled() { return }
            let moved = await move(to: point, duration: 0.68, isInterrupted: isCancelled, onPosition: nil)
            if !moved || isCancelled() { return }
            pulse(at: point)
            try? await Task.sleep(for: .milliseconds(430))
        }
        if isCancelled() { return }
        try? await Task.sleep(for: .milliseconds(220))
        if isCancelled() { return }
        hide()
    }

    // MARK: Panel / drawing

    private func ensurePanel() {
        guard panel == nil else { return }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.viewSize, height: Self.viewSize),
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
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let view = AgentCursorView(frame: NSRect(x: 0, y: 0, width: Self.viewSize, height: Self.viewSize))
        view.cursorImage = Self.loadCursorImage()
        view.hotspot = Self.hotspot
        view.cursorSize = Self.cursorSize
        panel.contentView = view
        self.panel = panel
        self.cursorView = view
        updateView()
    }

    private func updateView() {
        guard let panel else { return }
        let half = Self.viewSize / 2
        // CoreGraphics/Quartz display coordinates are top-left origin; AppKit is bottom-left.
        let appKitY = screenSize.height - position.y
        let origin = NSPoint(x: position.x - half, y: appKitY - half)
        panel.setFrameOrigin(origin)
        cursorView?.needsDisplay = true
    }

    private static func loadCursorImage() -> NSImage? {
        guard let url = SkyResources.url("CUACursor", "tiff") else {
            return NSImage(systemSymbolName: "cursorarrow", accessibilityDescription: nil)
        }
        return NSImage(contentsOf: url) ?? NSImage(systemSymbolName: "cursorarrow", accessibilityDescription: nil)
    }

    private static func easeInOutCubic(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }
}

// MARK: - Cursor view

private final class AgentCursorView: NSView {
    var cursorImage: NSImage?
    var hotspot: CGPoint = .zero
    var cursorSize: CGFloat = 28
    var pulseProgress: CGFloat?

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current else { return }
        context.cgContext.clear(bounds)

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        if let progress = pulseProgress {
            drawPulse(center: center, progress: progress)
        }
        if let image = cursorImage {
            drawCursor(image, center: center)
        }
    }

    private func drawPulse(center: CGPoint, progress: CGFloat) {
        let p: CGFloat = min(max(progress, 0), 1)
        let remaining: CGFloat = 1 - p
        let ease: CGFloat = 1 - remaining * remaining
        let radius: CGFloat = 6 + ease * 30
        let ringWidth: CGFloat = 2.4 - 1.4 * p
        let ringRect = CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        )
        let ring = NSBezierPath(ovalIn: ringRect)
        ring.lineWidth = ringWidth
        let accent = NSColor(
            calibratedRed: CGFloat(53.0 / 255.0),
            green: CGFloat(102.0 / 255.0),
            blue: CGFloat(240.0 / 255.0),
            alpha: 1
        )
        let strokeColor: NSColor = accent.withAlphaComponent(0.85 * remaining)
        strokeColor.setStroke()
        ring.stroke()

        let innerRadius: CGFloat = radius * 0.62
        let innerRect = CGRect(
            x: center.x - innerRadius,
            y: center.y - innerRadius,
            width: innerRadius * 2,
            height: innerRadius * 2
        )
        let inner = NSBezierPath(ovalIn: innerRect)
        inner.lineWidth = 1.6 - 0.9 * p
        let innerColor: NSColor = NSColor.white.withAlphaComponent(0.8 * remaining)
        innerColor.setStroke()
        inner.stroke()
    }

    private func drawCursor(_ image: NSImage, center: CGPoint) {
        let scale: CGFloat = pulseProgress == nil ? 1.0 : 0.94
        let size: CGFloat = cursorSize * scale
        let originX: CGFloat = center.x - hotspot.x * scale
        let originY: CGFloat = center.y - (cursorSize - hotspot.y) * scale
        let rect = NSRect(x: originX, y: originY, width: size, height: size)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.38)
        shadow.shadowBlurRadius = 4
        shadow.shadowOffset = NSSize(width: 0, height: -1.5)
        shadow.set()
        let hints: [NSImageRep.HintKey: Any] = [.interpolation: NSImageInterpolation.high.rawValue]
        image.draw(
            in: rect,
            from: NSRect.zero,
            operation: NSCompositingOperation.sourceOver,
            fraction: 1.0,
            respectFlipped: false,
            hints: hints
        )
        NSGraphicsContext.restoreGraphicsState()
    }
}
