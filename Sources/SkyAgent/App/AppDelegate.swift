import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel!
    private var composerController: ComposerPanelController!
    private var onboardingController: OnboardingWindowController?

    private var settingsWindow: NSWindow?
    private var notesWindow: NSWindow?
    private var logWindow: NSWindow?
    private var feedbackWindow: NSWindow?

    private var statusItem: NSStatusItem?
    private var statusLineItem: NSMenuItem?
    private var statusStopItem: NSMenuItem?
    private var statusResumeItem: NSMenuItem?
    /// "New Request" items whose key equivalent mirrors the launcher shortcut.
    private var newRequestItems: [NSMenuItem] = []

    private var cancellables = Set<AnyCancellable>()
    private var keyMonitor: Any?

    // MARK: Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.applicationIconImage = loadAppIcon()

        let model = AppModel()
        self.model = model
        let composerController = ComposerPanelController(model: model)
        composerController.configure()
        self.composerController = composerController

        model.presentComposer = { [weak self] in
            self?.composerController?.show()
        }
        model.dismissComposer = { [weak self] in
            self?.composerController?.hide()
        }
        model.presentOnboarding = { [weak self] in
            self?.showOnboarding(restart: false)
        }
        model.presentWindow = { [weak self] kind in
            self?.presentWindow(kind)
        }

        model.agent.ignoredRectsProvider = { [weak self] in
            guard let self, self.model.isComposerVisible, let rect = self.composerController?.screenTopLeftFrame else {
                return []
            }
            return [rect]
        }

        model.settings.$notesAlwaysOnTop
            .receive(on: RunLoop.main)
            .sink { [weak self] onTop in
                self?.notesWindow?.level = onTop ? .floating : .normal
            }
            .store(in: &cancellables)

        buildMenu()
        installStatusItem()
        installKeyMonitor()
        model.bootstrap()
        Task {
            await DeployLLMClient.prewarm(configuration: LLMConfiguration(defaults: .standard))
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        model?.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let model else { return false }
        if !model.settings.onboardingComplete {
            showOnboarding(restart: false)
        } else {
            model.showComposer(expanded: true)
        }
        return true
    }

    private func loadAppIcon() -> NSImage? {
        if let url = SkyResources.url("AppIcon", "icns"), let image = NSImage(contentsOf: url) {
            return image
        }
        return NSApp.applicationIconImage
    }

    // MARK: Status item

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = SkyResources.markImage() ?? NSImage(systemSymbolName: "play.circle", accessibilityDescription: nil)
            image?.size = NSSize(width: 16, height: 16)
            image?.isTemplate = true
            button.image = image
            button.toolTip = "SkyAgent"
            button.setAccessibilityLabel("SkyAgent")
        }

        let menu = NSMenu()
        menu.autoenablesItems = false
        let statusLine = NSMenuItem(title: "Ready", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())
        newRequestItems.append(add(menu, "New Request", #selector(showComposerAction), key: " ", mods: [.option]))
        let stop = add(menu, "Stop SkyAgent", #selector(stopSkyAgentAction), key: ".", mods: [.command, .shift])
        stop.isEnabled = false
        let resume = add(menu, "Resume Now", #selector(resumeNowAction), key: "")
        resume.isEnabled = false
        menu.addItem(.separator())
        add(menu, "Notes", #selector(openNotes), key: "")
        add(menu, "Connection Log", #selector(openConnectionLog), key: "")
        add(menu, "Settings…", #selector(openSettings), key: ",")
        menu.addItem(.separator())
        addStandard(menu, "Quit SkyAgent", #selector(NSApplication.terminate(_:)), key: "q")
        item.menu = menu

        statusItem = item
        statusLineItem = statusLine
        statusStopItem = stop
        statusResumeItem = resume

        model.$isWorking
            .combineLatest(model.$activityTitle, model.$takeoverPhase)
            .receive(on: RunLoop.main)
            .sink { [weak self] working, title, takeover in
                self?.updateStatusItem(working: working, title: title, takeover: takeover)
            }
            .store(in: &cancellables)

        model.settings.$launcherShortcut
            .receive(on: RunLoop.main)
            .sink { [weak self] label in
                let shortcut = LauncherShortcut.named(label)
                let key = shortcut.keycaps.last == "Space" ? " " : (shortcut.keycaps.last ?? " ").lowercased()
                var mods: NSEvent.ModifierFlags = []
                if shortcut.keycaps.contains("⌘") { mods.insert(.command) }
                if shortcut.keycaps.contains("⌥") { mods.insert(.option) }
                if shortcut.keycaps.contains("⌃") { mods.insert(.control) }
                if shortcut.keycaps.contains("⇧") { mods.insert(.shift) }
                for item in self?.newRequestItems ?? [] {
                    item.keyEquivalent = key
                    item.keyEquivalentModifierMask = mods
                }
            }
            .store(in: &cancellables)
    }

    private func updateStatusItem(working: Bool, title: String?, takeover: TakeoverPhase) {
        let line: String
        if takeover.isWaitingForUser {
            line = "Paused — \(takeover.debugName)"
        } else if working {
            line = title.map { "Working — \($0)" } ?? "Working…"
        } else {
            line = "Ready"
        }
        statusLineItem?.title = line
        statusStopItem?.isEnabled = working
        statusResumeItem?.isEnabled = takeover.isWaitingForUser
        statusItem?.button?.contentTintColor = working ? .controlAccentColor : nil
        statusItem?.button?.toolTip = "SkyAgent — \(line)"
    }

    // MARK: Key monitor

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53, event.window === self.composerController?.panel {
                self.model.handleEscape()
                return nil
            }
            return event
        }
    }

    // MARK: Onboarding

    private func showOnboarding(restart: Bool) {
        if onboardingController == nil {
            let controller = OnboardingWindowController(settings: model.settings)
            controller.onFinish = { [weak self] in
                guard let self else { return }
                self.composerController?.hide()
                self.model.showComposer(expanded: true)
            }
            controller.onClose = { [weak self] in
                guard let self else { return }
                if !self.model.settings.onboardingComplete {
                    self.model.showComposer(expanded: true)
                }
            }
            onboardingController = controller
        }
        composerController?.hide()
        onboardingController?.show(restart: restart)
    }

    // MARK: Supporting windows

    private func presentWindow(_ kind: AppWindowKind) {
        if model.isComposerVisible {
            model.hideComposer()
        }
        switch kind {
        case .settings:
            if settingsWindow == nil {
                let window = makeWindow(title: "SkyAgent Settings", size: NSSize(width: 900, height: 620))
                host(SettingsView(model: model), in: window, size: NSSize(width: 900, height: 620))
                settingsWindow = window
            }
            present(settingsWindow)

        case .notes:
            if notesWindow == nil {
                let window = makeWindow(title: "Notes", size: NSSize(width: 680, height: 540))
                host(NotesView(model: model), in: window, size: NSSize(width: 680, height: 540))
                window.level = model.settings.notesAlwaysOnTop ? .floating : .normal
                notesWindow = window
            }
            present(notesWindow)

        case .connectionLog:
            if logWindow == nil {
                let window = makeWindow(title: "Connection Log", size: NSSize(width: 800, height: 560))
                host(ConnectionLogView(model: model), in: window, size: NSSize(width: 800, height: 560))
                logWindow = window
            }
            present(logWindow)

        case .feedback:
            if feedbackWindow == nil {
                let window = makeWindow(title: "Feedback for SkyAgent", size: NSSize(width: 560, height: 620))
                host(FeedbackView(model: model), in: window, size: NSSize(width: 560, height: 620))
                feedbackWindow = window
            }
            present(feedbackWindow)
        }
    }

    private func makeWindow(title: String, size: NSSize) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenPrimary]
        window.minSize = NSSize(width: min(size.width, 520), height: min(size.height, 480))
        return window
    }

    private func host<Content: View>(_ view: Content, in window: NSWindow, size: NSSize) {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        window.contentView = host
        window.setContentSize(size)
        window.center()
    }

    private func present(_ window: NSWindow?) {
        guard let window else { return }
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: Menu actions

    @objc private func openSettings() {
        presentWindow(.settings)
    }

    @objc private func openNotes() {
        presentWindow(.notes)
    }

    @objc private func openConnectionLog() {
        presentWindow(.connectionLog)
    }

    @objc private func openFeedback() {
        presentWindow(.feedback)
    }

    @objc private func showComposerAction() {
        model.showComposer(expanded: true)
    }

    @objc private func stopSkyAgentAction() {
        model.handleComposerAction(.stop)
    }

    @objc private func runDemoTaskAction() {
        model.composer.form = .collapsed
        model.showComposer(expanded: false)
        model.startTask(title: "Make a prop plane animation", demoSequence: true)
    }

    @objc private func showSafetyNoticeAction() {
        model.showDemoNotice()
        model.showComposer(expanded: false)
    }

    @objc private func simulateReconnectAction() {
        model.beginReconnect(seconds: 5)
        model.showComposer(expanded: false)
    }

    @objc private func showOrbAction() {
        model.composer.voiceInput.status = .listening
        model.composer.voiceInput.enabled = true
        model.composer.form = .orb
        model.showComposer(expanded: false)
    }

    @objc private func resumeNowAction() {
        model.resumeNowFromUser()
    }

    @objc private func previewAgentCursorAction() {
        model.previewAgentCursor()
    }

    @objc private func showOnboardingAction() {
        showOnboarding(restart: false)
    }

    @objc private func resetOnboardingAction() {
        model.settings.resetOnboarding()
        model.settings.onboardingComplete = false
        model.hideComposer()
        showOnboarding(restart: true)
    }

    // MARK: Menu

    private func buildMenu() {
        let mainMenu = NSMenu()

        // Application menu
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        addStandard(appMenu, "About Sky Agent", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), key: "")
        appMenu.addItem(.separator())
        add(appMenu, "Settings…", #selector(openSettings), key: ",")
        add(appMenu, "Notes", #selector(openNotes), key: "n", mods: [.command, .shift])
        add(appMenu, "Connection Log", #selector(openConnectionLog), key: "l", mods: [.command, .shift])
        add(appMenu, "Send Feedback…", #selector(openFeedback), key: "")
        appMenu.addItem(.separator())
        add(appMenu, "Show Onboarding", #selector(showOnboardingAction), key: "")
        add(appMenu, "Reset Onboarding…", #selector(resetOnboardingAction), key: "")
        appMenu.addItem(.separator())
        addStandard(appMenu, "Hide Sky Agent", #selector(NSApplication.hide(_:)), key: "h")
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        hideOthers.target = NSApp
        appMenu.addItem(hideOthers)
        addStandard(appMenu, "Show All", #selector(NSApplication.unhideAllApplications(_:)), key: "")
        appMenu.addItem(.separator())
        addStandard(appMenu, "Quit Sky Agent", #selector(NSApplication.terminate(_:)), key: "q")
        appItem.submenu = appMenu

        // File menu
        let fileItem = NSMenuItem()
        mainMenu.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        let newRequest = add(fileMenu, "New Request", #selector(showComposerAction), key: " ", mods: [.option])
        newRequest.target = self
        newRequestItems.append(newRequest)
        let stopItem = add(fileMenu, "Stop SkyAgent", #selector(stopSkyAgentAction), key: ".", mods: [.command, .shift])
        stopItem.target = self
        fileMenu.addItem(.separator())
        addStandard(fileMenu, "Close Window", #selector(NSWindow.performClose(_:)), key: "w")
        fileItem.submenu = fileMenu

        // Edit menu
        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        // View menu
        let viewItem = NSMenuItem()
        mainMenu.addItem(viewItem)
        let viewMenu = NSMenu(title: "View")
        add(viewMenu, "Run Demo Task", #selector(runDemoTaskAction), key: "r", mods: [.command, .shift])
        add(viewMenu, "Preview Agent Cursor", #selector(previewAgentCursorAction), key: "")
        viewMenu.addItem(.separator())
        add(viewMenu, "Resume Now", #selector(resumeNowAction), key: "r", mods: [.command, .option])
        viewMenu.addItem(.separator())
        add(viewMenu, "Show Safety Review Notice", #selector(showSafetyNoticeAction), key: "")
        add(viewMenu, "Simulate Reconnect", #selector(simulateReconnectAction), key: "")
        add(viewMenu, "Show Voice Orb", #selector(showOrbAction), key: "")
        viewItem.submenu = viewMenu

        // Window menu
        let windowItem = NSMenuItem()
        mainMenu.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        addStandard(windowMenu, "Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m")
        addStandard(windowMenu, "Zoom", #selector(NSWindow.performZoom(_:)), key: "")
        windowMenu.addItem(.separator())
        add(windowMenu, "Show Composer", #selector(showComposerAction), key: "k", mods: [.command])
        add(windowMenu, "Notes", #selector(openNotes), key: "")
        add(windowMenu, "Settings", #selector(openSettings), key: "")
        windowMenu.addItem(.separator())
        addStandard(windowMenu, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), key: "")
        windowItem.submenu = windowMenu
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = mainMenu
    }

    @discardableResult
    private func add(
        _ menu: NSMenu,
        _ title: String,
        _ action: Selector,
        key: String,
        mods: NSEvent.ModifierFlags = [.command]
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.keyEquivalentModifierMask = mods
        menu.addItem(item)
        return item
    }

    private func addStandard(_ menu: NSMenu, _ title: String, _ action: Selector, key: String) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = NSApp
        menu.addItem(item)
    }
}
