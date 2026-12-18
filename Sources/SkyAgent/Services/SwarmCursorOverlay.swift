import AppKit
import CoreGraphics
import QuartzCore

/// One visual cursor per subagent. These are independent overlay panels and do
/// not touch the hardware pointer or steal focus; several can be visible on
/// different windows at once. The OS still has a single real pointer, which is
/// used only for foreground mouse/keyboard actions.
@MainActor
final class SwarmCursorOverlay {
    private let panel: NSPanel
    private let view: OverlayView
    private let screenHeight: CGFloat
    private var position: CGPoint = .zero

    private static let palette: [NSColor] = [
        NSColor(calibratedRed: 0.21, green: 0.40, blue: 0.94, alpha: 1),
        NSColor(calibratedRed: 0.96, green: 0.55, blue: 0.16, alpha: 1),
        NSColor(calibratedRed: 0.20, green: 0.74, blue: 0.46, alpha: 1),
        NSColor(calibratedRed: 0.85, green: 0.30, blue: 0.58, alpha: 1),
        NSColor(calibratedRed: 0.55, green: 0.36, blue: 0.90, alpha: 1)
    ]

    init(label: String, colorIndex: Int) {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        self.screenHeight = bounds.height
        let color = Self.palette[colorIndex % Self.palette.count]
        let view = OverlayView(frame: NSRect(x: 0, y: 0, width: 220, height: 140))
        view.label = label
        view.color = color
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 140),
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
        panel.contentView = view
        self.panel = panel
        self.view = view
    }

    func mark(at point: CGPoint, action: String) {
        position = point
        view.action = action
        // Place the 220x140 panel so the arrow tip sits on `point`.
        let tipFromLeft: CGFloat = 8
        let tipFromTop: CGFloat = 8
        let originX = point.x - tipFromLeft
        let originY = (screenHeight - point.y) - 140 + tipFromTop
        panel.setFrameOrigin(NSPoint(x: originX, y: originY))
        view.needsDisplay = true
        panel.orderFrontRegardless()
    }

    private final class OverlayView: NSView {
        var label = ""
        var action = ""
        var color: NSColor = .systemBlue

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            let h = bounds.height
            let tip = NSPoint(x: 8, y: h - 8)
            // Pointer arrow (hotspot at its tip).
            let arrow = NSBezierPath()
            arrow.move(to: tip)
            arrow.line(to: NSPoint(x: 8, y: h - 31))
            arrow.line(to: NSPoint(x: 14, y: h - 25))
            arrow.line(to: NSPoint(x: 19, y: h - 37))
            arrow.line(to: NSPoint(x: 23, y: h - 35))
            arrow.line(to: NSPoint(x: 18, y: h - 23))
            arrow.line(to: NSPoint(x: 26, y: h - 23))
            arrow.close()
            color.setFill()
            arrow.fill()
            NSColor.white.withAlphaComponent(0.92).setStroke()
            arrow.lineWidth = 1.4
            arrow.stroke()

            // Label pill next to the arrow.
            let text = action.isEmpty ? label : "\(label) · \(action)"
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let size = (text as NSString).size(withAttributes: attributes)
            let pillRect = NSRect(x: 29, y: h - 30, width: size.width + 14, height: 19)
            let pill = NSBezierPath(roundedRect: pillRect, xRadius: 9, yRadius: 9)
            color.withAlphaComponent(0.94).setFill()
            pill.fill()
            (text as NSString).draw(
                at: NSPoint(x: pillRect.minX + 7, y: pillRect.minY + 3),
                withAttributes: attributes
            )
        }
    }
}
