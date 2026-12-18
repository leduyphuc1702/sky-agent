import AppKit
import SwiftUI

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    let flow: OnboardingModel
    var onFinish: (() -> Void)?
    var onClose: (() -> Void)?

    init(settings: SettingsStore) {
        let flow = OnboardingModel(settings: settings)
        self.flow = flow

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "SkyAgent"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor(red: 0.965, green: 0.973, blue: 0.992, alpha: 1)
        window.isOpaque = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenPrimary]
        window.setContentSize(NSSize(width: 1080, height: 740))

        let host = NSHostingView(rootView: OnboardingView(model: flow))
        host.frame = NSRect(x: 0, y: 0, width: 1080, height: 740)
        window.contentView = host
        window.center()
        self.window = window

        super.init()
        window.delegate = self
        flow.onFinish = { [weak self] in
            self?.window.orderOut(nil)
            self?.onFinish?()
        }
    }

    func show(restart: Bool = false) {
        if restart {
            flow.restart()
        }
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }
}
