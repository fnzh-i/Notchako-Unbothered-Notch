import AppKit

// Entry point. No Dock icon, no menu bar item: just the notch.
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
    private let battery = BatteryMonitor()
    private let captureLifecycle = CaptureLifecycleMonitor()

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
