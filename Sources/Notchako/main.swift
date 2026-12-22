import AppKit

// Entry point. No Dock icon, no menu bar item: just the notch.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    #if DIRECT_DISTRIBUTION
    guard DirectEditionLaunch.canLaunch() else { exit(0) }
    #endif
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = NotchModel(prefs: Preferences())
    private var controller: NotchPanelController?
    private let battery = BatteryMonitor()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let logo = AppInfo.logo { NSApp.applicationIconImage = logo }
        model.prefs.applySounds()
        if DevTools.runIfRequested() { return }
        controller = NotchPanelController(model: model)
        #if EXTENSION_HOST
        // Looks for approved companions only; nothing is launched until one is
        // turned on and needed.
        model.extensions.start()
        #endif
        #if DIRECT_DISTRIBUTION
        DirectEditionLaunch.monitorOtherEdition { [weak self] in
            guard let self else { return }
            await self.model.camera.stopAndWait()
            // A companion serves one Notchako at a time: let the other edition have it.
            self.model.audioLevels.setActive(false)
            await self.model.extensions.stopAndWait()
            self.controller?.hideForEditionHandoff()
        }
        #endif
        battery.onChange = { [weak model] info, changedPlug in
            model?.updateBattery(info, plugChanged: changedPlug)
        }
        battery.onDisplaySleep = { [weak model] sleeping in model?.displaySleeping = sleeping }
        battery.start()
        model.startMusic()
        #if DIRECT_UPDATER
        DirectUpdater.shared.startConfigured()
        #endif
        AirDrop.cleanUp()
        // Wait for the notch to appear on screen, then say hello.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [model] in model.launchHaptic() }
    }

    #if EXTENSION_HOST
    /// Companions hear goodbye before Notchako goes, with a short bounded wait.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.extensions.isStarted else { return .terminateNow }
        #if NOTCHWHO_EXTENSION
        model.extensions.notchWho.cancel()
        #endif
        Task { @MainActor [model] in
            await model.extensions.stopAndWait()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    #endif

    func applicationWillTerminate(_ notification: Notification) {
        #if NOTCHWHO_EXTENSION
        model.extensions.notchWho.cancel()
        #endif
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
