import AppKit
import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime

/// Finds an approved companion through Launch Services. Only identifiers on
/// this edition's allow-list are ever asked for; no folder is scanned.
struct WorkspaceExtensionLocator: ExtensionLocating {
    func applicationURL(forBundleIdentifier bundleIdentifier: String) async -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }
}

/// Opens a companion app. The backend only calls it for a bundle whose
/// signature on disk was checked just before.
protocol ExtensionAppOpening: Sendable {
    /// - Parameters:
    ///   - url: `<scheme>://background`, `<scheme>://settings`, or `nil` to open
    ///     the app the way a double-click would.
    ///   - activates: false for background starts, true when the user asked for its window.
    func open(_ url: URL?, withApplicationAt application: URL, activates: Bool) async throws
}

struct WorkspaceAppOpener: ExtensionAppOpening {
    func open(_ url: URL?, withApplicationAt application: URL, activates: Bool) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activates
        configuration.addsToRecentItems = false
        // A start in the background must never put a dialog on screen.
        configuration.promptsUserIfNeeded = activates
        if let url {
            _ = try await NSWorkspace.shared.open([url], withApplicationAt: application, configuration: configuration)
        } else {
            _ = try await NSWorkspace.shared.openApplication(at: application, configuration: configuration)
        }
    }
}

/// What a session uses to start its companion: the background URL, never activating.
struct WorkspaceExtensionLauncher: ExtensionLaunching {
    let opener: any ExtensionAppOpening

    func launchApplication(at url: URL, backgroundURL: URL) async throws {
        try await opener.open(backgroundURL, withApplicationAt: url, activates: false)
    }
}

/// Things NSWorkspace tells the backend about. No polling: each one is a notification.
enum ExtensionWorkspaceEvent: Equatable, Sendable {
    case launched(bundleIdentifier: String)
    case terminated(bundleIdentifier: String)
    case willSleep
    case didWake
}

@MainActor
protocol ExtensionWorkspaceWatching: AnyObject {
    /// Starts reporting app launches and quits, sleep and wake.
    func startWatching(_ handler: @escaping @MainActor (ExtensionWorkspaceEvent) -> Void)
    func stopWatching()
    func isRunning(bundleIdentifier: String) -> Bool
}

@MainActor
final class WorkspaceWatcher: ExtensionWorkspaceWatching {
    private var observers: [NSObjectProtocol] = []

    func startWatching(_ handler: @escaping @MainActor (ExtensionWorkspaceEvent) -> Void) {
        stopWatching()
        let center = NSWorkspace.shared.notificationCenter
        func observe(_ name: Notification.Name, _ event: @escaping (Notification) -> ExtensionWorkspaceEvent?) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { notification in
                guard let event = event(notification) else { return }
                MainActor.assumeIsolated { handler(event) }
            })
        }
        func bundleIdentifier(_ notification: Notification) -> String? {
            (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
        }
        observe(NSWorkspace.didLaunchApplicationNotification) { bundleIdentifier($0).map { .launched(bundleIdentifier: $0) } }
        observe(NSWorkspace.didTerminateApplicationNotification) { bundleIdentifier($0).map { .terminated(bundleIdentifier: $0) } }
        observe(NSWorkspace.willSleepNotification) { _ in .willSleep }
        observe(NSWorkspace.didWakeNotification) { _ in .didWake }
    }

    func stopWatching() {
        let center = NSWorkspace.shared.notificationCenter
        observers.forEach(center.removeObserver)
        observers = []
    }

    func isRunning(bundleIdentifier: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
    }
}
