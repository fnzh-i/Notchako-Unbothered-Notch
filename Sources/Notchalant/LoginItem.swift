import AppKit
import ServiceManagement

/// "Open at login", using Apple's Login Items (System Settings → General → Login Items).
enum LoginItem {
    /// Only a real .app can be a login item (not a terminal build).
    static var isSupported: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    /// Turns it on or off. Returns the real state afterwards.
    @discardableResult
    static func set(_ on: Bool) -> Bool {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            // macOS may want you to approve it once in System Settings.
            if on && needsApproval { SMAppService.openSystemSettingsLoginItems() }
        }
        return isEnabled
    }
}
