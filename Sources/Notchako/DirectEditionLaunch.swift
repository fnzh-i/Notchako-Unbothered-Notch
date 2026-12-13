#if DIRECT_DISTRIBUTION
import AppKit

/// Avoid overlapping notch panels and competing camera sessions. Never quits
/// another edition, changes its login item, or mutates its preferences.
@MainActor
enum DirectEditionLaunch {
    private static var launchObserver: NSObjectProtocol?
    private static var handingOff = false

    nonisolated static func conflicts(bundleID: String?, processID: pid_t, currentProcessID: pid_t) -> Bool {
        processID != currentProcessID &&
        (bundleID == "dev.fnsh.notchako" || bundleID == "dev.fnsh.notchako.direct")
    }

    static func canLaunch() -> Bool {
        let current = ProcessInfo.processInfo.processIdentifier
        guard NSWorkspace.shared.runningApplications.contains(where: {
            conflicts(bundleID: $0.bundleIdentifier, processID: $0.processIdentifier, currentProcessID: current)
        }) else { return true }
        let alert = NSAlert()
        alert.messageText = "Another Notchako edition is running"
        alert.informativeText = "Quit the other edition before opening Notchako Direct. This keeps the notch and camera under one app's control. Your settings will stay separate."
        alert.addButton(withTitle: "Close Direct Edition")
        alert.runModal()
        return false
    }

    /// The released Store app may launch after Direct. Yield this edition
    /// without terminating or modifying the other application.
    static func monitorOtherEdition(onConflict: @escaping () async -> Void) {
        guard launchObserver == nil else { return }
        launchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { notification in
            guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  application.bundleIdentifier == "dev.fnsh.notchako",
                  conflicts(bundleID: application.bundleIdentifier, processID: application.processIdentifier,
                            currentProcessID: ProcessInfo.processInfo.processIdentifier) else { return }
            Task { @MainActor in
                await handoff(onConflict: onConflict)
            }
        }
        // Close the preflight-to-observer window without continuous polling.
        if NSRunningApplication.runningApplications(withBundleIdentifier: "dev.fnsh.notchako").contains(where: {
            $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }) {
            Task { await handoff(onConflict: onConflict) }
        }
    }

    private static func handoff(onConflict: () async -> Void) async {
        guard !handingOff else { return }
        handingOff = true
        await onConflict()
        let alert = NSAlert()
        alert.messageText = "Notchako Direct paused"
        alert.informativeText = "Another Notchako edition opened. Direct has stopped its camera and hidden its notch to avoid a conflict. Close Direct to continue using the other edition."
        alert.addButton(withTitle: "Close Direct Edition")
        alert.runModal()
        NSApp.terminate(nil)
    }
}
#endif
