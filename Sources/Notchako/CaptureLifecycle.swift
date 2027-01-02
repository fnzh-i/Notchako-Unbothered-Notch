import AppKit
import CoreGraphics

/// Independently owned blockers. A wake notification for one reason cannot
/// turn capture back on while another reason (or a final handoff) still holds.
enum CaptureBlockReason: Hashable, Sendable {
    case systemSleep, displaySleep, sessionInactive, noDisplay, handoff, terminating

    var isFinal: Bool { self == .handoff || self == .terminating }
}

struct CaptureAvailability: Equatable, Sendable {
    private(set) var blockers: Set<CaptureBlockReason> = []
    var isAllowed: Bool { blockers.isEmpty }

    /// Returns whether aggregate permission changed, not just the reason set.
    @discardableResult
    mutating func setBlocked(_ blocked: Bool, for reason: CaptureBlockReason) -> Bool {
        let wasAllowed = isAllowed
        if blocked { blockers.insert(reason) }
        else if !reason.isFinal { blockers.remove(reason) }
        return wasAllowed != isAllowed
    }
}

/// Public Workspace lifecycle notifications. Session resign/become-active is
/// a user-session event, not application focus. It is intentionally not a
/// claim to detect every lock-screen transition with the display still awake.
@MainActor
final class CaptureLifecycleMonitor {
    private var observers: [NSObjectProtocol] = []

    func start(_ update: @escaping @MainActor (CaptureBlockReason, Bool) -> Void) {
        stop()
        let center = NSWorkspace.shared.notificationCenter
        func observe(_ event: Notification.Name, _ reason: CaptureBlockReason, _ blocked: Bool) {
            observers.append(center.addObserver(forName: event, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { update(reason, blocked) }
            })
        }
        observe(NSWorkspace.willSleepNotification, .systemSleep, true)
        observe(NSWorkspace.didWakeNotification, .systemSleep, false)
        observe(NSWorkspace.screensDidSleepNotification, .displaySleep, true)
        observe(NSWorkspace.screensDidWakeNotification, .displaySleep, false)
        observe(NSWorkspace.sessionDidResignActiveNotification, .sessionInactive, true)
        observe(NSWorkspace.sessionDidBecomeActiveNotification, .sessionInactive, false)
        // A process may start after a notification was delivered. Public
        // CoreGraphics console/display state covers known initial blockers.
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any],
           let onConsole = session["kCGSSessionOnConsoleKey"] as? Bool, !onConsole {
            update(.sessionInactive, true)
        }
        let displays = NSScreen.screens.compactMap {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        }
        if !displays.isEmpty, displays.allSatisfy({ CGDisplayIsAsleep($0) != 0 }) {
            update(.displaySleep, true)
        }
    }

    func stop() {
        let center = NSWorkspace.shared.notificationCenter
        observers.forEach(center.removeObserver)
        observers.removeAll()
    }
}
