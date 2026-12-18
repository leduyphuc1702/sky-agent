import AppKit
import Combine
import CoreGraphics
import SwiftUI

final class ComposerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// The panel includes 20 pt of transparent shadow padding around the glass
    /// capsule, so it intentionally extends a few points under the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
final class ComposerPanelController {
    let panel: ComposerPanel
    private let model: AppModel
    private var hostingView: NSView?
    private var currentSize: CGSize = .zero
    private var cancellables = Set<AnyCancellable>()
    private var screenObserver: NSObjectProtocol?
    private var frameObserver: NSObjectProtocol?
    private var resignKeyObserver: NSObjectProtocol?

    /// Transparent margin around the glass capsule so soft shadows are not clipped.
    private let shadowPadding: CGFloat = 20

    /// Panel frame in top-left display coordinates. Clicks inside this rect are
    /// SkyAgent UI interactions (Stop, Resume now, etc.) and do not count as
    /// the user taking back control.
    var screenTopLeftFrame: CGRect {
        let frame = panel.frame
        let displayHeight = CGDisplayBounds(CGMainDisplayID()).height
        return CGRect(
            x: frame.minX,
            y: displayHeight - frame.maxY,
            width: frame.width,
            height: frame.height
        )
    }

    init(model: AppModel) {
        self.model = model

        let panel = ComposerPanel(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 140),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.worksWhenModal = true
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .transient,
            .ignoresCycle
        ]
        panel.animationBehavior = .utilityWindow
        panel.title = "SkyAgent Launcher"
        panel.setAccessibilityTitle("SkyAgent Launcher")
        self.panel = panel
    }

    func configure() {
        let root = ComposerRootView(model: model) { [weak self] size in
            self?.applyContentSize(size, resizedByHost: false)
        }
        let host = NSHostingView(rootView: root)
        host.translatesAutoresizingMaskIntoConstraints = true
        host.autoresizingMask = []
        host.postsFrameChangedNotifications = true
        panel.contentView = host
        hostingView = host
        host.frame = NSRect(origin: .zero, size: CGSize(width: 600, height: 140))

        frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: host,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, let host = self.hostingView else { return }
                let size = host.bounds.size
                self.applyContentSize(size, resizedByHost: true)
            }
        }

        // Clicking anywhere outside the composer shrinks it back to the pill.
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.model.composerLostFocus()
            }
        }

        model.settings.$composerTopOffset
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.reposition()
            }
            .store(in: &cancellables)

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reposition()
            }
        }
    }

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        if let frameObserver {
            NotificationCenter.default.removeObserver(frameObserver)
        }
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
        }
    }

    private func applyContentSize(_ size: CGSize, resizedByHost: Bool) {
        guard size.width > 1, size.height > 1 else { return }
        guard abs(size.width - currentSize.width) > 0.25 || abs(size.height - currentSize.height) > 0.25 else {
            return
        }
        currentSize = size

        let panelSize = panel.frame.size
        if abs(panelSize.width - size.width) > 0.25 || abs(panelSize.height - size.height) > 0.25 {
            panel.setContentSize(size)
        }
        if resizedByHost, let host = hostingView {
            // Once the panel adopts the measured size, keep the hosting view
            // pinned to the panel bounds so overflow never accumulates.
            if abs(host.frame.width - size.width) > 0.25 || abs(host.frame.height - size.height) > 0.25 {
                host.frame = NSRect(origin: .zero, size: size)
            }
        }
        reposition()
    }

    private func targetScreen() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first!
    }

    private func reposition() {
        guard currentSize.width > 1 else { return }
        let screen = targetScreen()
        let topOffset = CGFloat(model.settings.composerTopOffset)

        let visibleTop = screen.visibleFrame.maxY
        let x = max(
            screen.frame.minX + 8,
            min(screen.frame.midX - currentSize.width / 2, screen.frame.maxX - currentSize.width - 8)
        )
        // The panel carries 20 pt of transparent shadow padding; keep the glass
        // capsule itself `topOffset` points below the menu bar.
        let panelTop = visibleTop - topOffset + shadowPadding
        let target = NSRect(
            x: x,
            y: panelTop - currentSize.height,
            width: currentSize.width,
            height: currentSize.height
        )
        if abs(panel.frame.minX - target.minX) > 0.25 || abs(panel.frame.minY - target.minY) > 0.25 ||
            abs(panel.frame.width - target.width) > 0.25 || abs(panel.frame.height - target.height) > 0.25 {
            panel.setFrame(target, display: true)
        }
    }

    private func syncFromHost() {
        guard let host = hostingView else { return }
        let size = host.bounds.size
        if size.width > 1, size.height > 1 {
            applyContentSize(size, resizedByHost: true)
        }
    }

    func show() {
        panel.contentView?.layoutSubtreeIfNeeded()
        syncFromHost()
        if currentSize.width <= 1 {
            currentSize = CGSize(width: 600, height: 140)
            hostingView?.frame = NSRect(origin: .zero, size: currentSize)
            panel.setContentSize(currentSize)
        }
        reposition()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func hide() {
        panel.orderOut(nil)
    }
}
