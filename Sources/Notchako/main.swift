import AppKit

// Entry point. Accessory app: no Dock icon. Native status menu supplies keyboard access.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    #if DIRECT_DISTRIBUTION
    #if DEBUG
    // Recognized developer commands are entirely isolated fixtures, not
    // competing production panels (including malformed requests that exit).
    let developerRequest = DevTools.request(in: Array(CommandLine.arguments.dropFirst())) != nil
    if !developerRequest { guard DirectEditionLaunch.canLaunch() else { exit(0) } }
    #else
    guard DirectEditionLaunch.canLaunch() else { exit(0) }
    #endif
    #endif
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private lazy var model = NotchModel(prefs: Preferences(), layouts: LayoutStore.production())
    private var liveSessionStarted = false
    private var terminationPending = false
    private var controller: NotchPanelController?
    private var statusMenu: NotchStatusMenu?
    private let fixtureEntry: ((NotchEntryDestination) -> Bool)?
    private let battery = BatteryMonitor()
    private let captureLifecycle = CaptureLifecycleMonitor()

    override init() { fixtureEntry = nil; super.init() }
    /// Offscreen fixture: exercises the real delegate reopen callback without
    /// constructing the live model, panel, status item or permission monitors.
    init(fixtureEntry: @escaping (NotchEntryDestination) -> Bool) {
        self.fixtureEntry = fixtureEntry
        super.init()
    }

    @discardableResult
    private func openEntry(_ destination: NotchEntryDestination) -> Bool {
        if let fixtureEntry { return fixtureEntry(destination) }
        guard liveSessionStarted, !terminationPending else { return false }
        return controller?.openKeyboardDestination(destination) ?? false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Finder/Spotlight opening an already-running accessory app is an
        // explicit request. Returning false avoids an automatic extra window.
        openEntry(.home)
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let logo = AppInfo.logo { NSApp.applicationIconImage = logo }
        #if DEBUG
        // Dev fixtures must never construct the live model/shelf or start
        // production capture, extension discovery, preferences or updater.
        if DevTools.runIfRequested() { return }
        #endif
        liveSessionStarted = true
        model.prefs.applySounds()
        captureLifecycle.start { [weak model] reason, blocked in model?.setCaptureBlocked(blocked, for: reason) }
        controller = NotchPanelController(model: model)
        statusMenu = NotchStatusMenu(installStatusItem: true, canOpen: { [weak self] in
            self?.controller?.canOpenKeyboardDestination ?? false
        }, open: { [weak self] in
            _ = self?.openEntry($0)
        }, quit: { NSApp.terminate(nil) })
        #if EXTENSION_HOST
        // Looks for approved companions only; nothing is launched until one is
        // turned on and needed.
        model.extensions.start()
        #endif
        #if DIRECT_DISTRIBUTION
        DirectEditionLaunch.monitorOtherEdition { [weak self] in
            guard let self else { return }
            // Fence and hide synchronously, before any main-actor reentrancy.
            self.model.setCaptureBlocked(true, for: .handoff)
            self.controller?.hideForEditionHandoff()
            self.model.nowPlaying.stop()
            await self.model.camera.stopAndWait()
            // A companion serves one Notchako at a time: let the other edition have it.
            await self.model.extensions.stopAndWait()
        }
        #endif
        battery.onChange = { [weak model] info, changedPlug in
            model?.updateBattery(info, plugChanged: changedPlug)
        }
        battery.start()
        model.startMusic()
        #if DIRECT_UPDATER
        DirectUpdater.shared.startConfigured()
        #endif
        AirDrop.cleanUp()
        // Wait for the notch to appear on screen, then say hello.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [model] in model.launchHaptic() }
    }

    /// Fence captures before waiting for the camera queue or companion
    /// goodbyes. Repeated termination requests cannot reactivate anything.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard liveSessionStarted else { return .terminateNow }
        guard !terminationPending else { return .terminateLater }
        terminationPending = true
        model.setCaptureBlocked(true, for: .terminating)
        model.nowPlaying.stop()
        Task { @MainActor [model] in
            await model.camera.stopAndWait()
            #if EXTENSION_HOST
            await model.extensions.stopAndWait()
            #endif
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard liveSessionStarted else {
            #if DEBUG
            DevTools.clearFixtures()
            #endif
            return
        }
        model.setCaptureBlocked(true, for: .terminating)
        statusMenu?.uninstall()
        statusMenu = nil
        captureLifecycle.stop()
        battery.stop()
        model.camera.stop()
        model.nowPlaying.stop()
        model.audioLevels.setActive(false)
        #if EXTENSION_HOST
        // Goodbye to every companion, so none is left running.
        model.extensions.stop()
        #endif
    }
}


/// Standard AppKit status menu. Control-F8/menu navigation, VoiceOver and
/// mouse users reach the same actions. No global shortcut registration.
@MainActor
final class NotchStatusMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu(title: "Notchako")
    private var statusItem: NSStatusItem?
    private let open: (NotchEntryDestination) -> Void
    private let canOpen: () -> Bool
    private let quit: () -> Void

    init(installStatusItem: Bool, canOpen: @escaping () -> Bool = { true },
         open: @escaping (NotchEntryDestination) -> Void, quit: @escaping () -> Void) {
        self.open = open
        self.canOpen = canOpen
        self.quit = quit
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
        add("Open Notchako", action: #selector(openHome))
        add("Settings…", action: #selector(openSettings), key: ",")
        add("Shelf", action: #selector(openShelf))
        menu.addItem(.separator())
        add("Quit Notchako", action: #selector(quitNotchako), key: "q")
        if installStatusItem {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: "Notchako")
                ?? NSImage(systemSymbolName: "rectangle", accessibilityDescription: "Notchako")
            item.button?.image?.isTemplate = true
            item.button?.setAccessibilityLabel("Notchako")
            item.button?.toolTip = "Notchako menu"
            item.menu = menu
            statusItem = item
        }
    }

    private func add(_ title: String, action: Selector, key: String = "") {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.isEnabled = true
        menu.addItem(item)
    }
    func menuWillOpen(_ menu: NSMenu) {
        let allowed = canOpen()
        for item in menu.items.prefix(3) { item.isEnabled = allowed }
    }
    @objc private func openHome() { if canOpen() { open(.home) } }
    @objc private func openSettings() { if canOpen() { open(.settings) } }
    @objc private func openShelf() { if canOpen() { open(.shelf) } }
    @objc private func quitNotchako() { quit() }
    func uninstall() {
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
    }
}
