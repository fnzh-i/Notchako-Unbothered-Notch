import AppKit

// Entry point. No Dock icon, no menu bar item: just the notch.
MainActor.assumeIsolated {
    let app = NSApplication.shared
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
        battery.onChange = { [weak model] info, changedPlug in
            model?.updateBattery(info, plugChanged: changedPlug)
        }
        battery.start()
        model.startMusic()
        AirDrop.cleanUp()
        // Wait for the notch to appear on screen, then say hello.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [model] in model.launchHaptic() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.camera.stop()
        model.nowPlaying.stop()
        model.audioTap.setActive(false)
    }
}
