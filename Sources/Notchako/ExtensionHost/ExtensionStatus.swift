import Foundation
import NotchakoExtensionKit

/// Everything the Extensions page shows for one extension.
struct ExtensionStatus: Identifiable, Equatable {
    let descriptor: ExtensionDescriptor
    /// The facts; `state` is always derived from them.
    var lifecycle: ExtensionLifecycle
    var installedVersion: ExtensionVersion?
    /// The installed app's own one-line description (its manifest), if it has one.
    var installedSummary: String?
    var location: URL?
    var isRunning: Bool
    var permissions: [ExtensionPermission: ExtensionPermissionStatus]
    /// One short line for the troubleshooting text.
    var detail: String?
    /// The companion's machine-readable reason for its own state.
    var statusDetail: String?
    var lastError: ExtensionError?
    /// The user quit the companion; Notchako leaves it alone until the user acts.
    var quitByUser: Bool

    var id: ExtensionIdentifier { descriptor.id }
    var state: ExtensionLifecycleState { lifecycle.state }
    var isEnabled: Bool { lifecycle.preference == .enabled }
    var compatibility: ExtensionCompatibility { lifecycle.compatibility }
    /// What the card says the extension does: the installed app's manifest
    /// once it was read, otherwise the host's own allow-list entry.
    var summary: String {
        guard lifecycle.installation == .present, let installedSummary, !installedSummary.isEmpty else {
            return descriptor.summary
        }
        return installedSummary
    }

    init(descriptor: ExtensionDescriptor, report: ExtensionBackendReport, preference: ExtensionLifecycle.Preference) {
        self.descriptor = descriptor
        lifecycle = ExtensionLifecycle(installation: report.installation, compatibility: report.compatibility,
                                       preference: preference, link: report.link, report: report.reported,
                                       hasFailure: report.hasFailure)
        installedVersion = report.installedVersion
        installedSummary = report.summary
        location = report.location
        isRunning = report.isRunning
        permissions = report.permissions
        detail = report.detail
        statusDetail = report.statusDetail
        lastError = report.lastError
        quitByUser = report.quitByUser
    }
}

extension ExtensionLifecycleState {
    /// The label the Extensions page shows.
    var title: String {
        switch self {
        case .notInstalled: "Not installed"
        case .installed: "Installed"
        case .disabled: "Disabled"
        case .connecting: "Connecting"
        case .ready: "Ready"
        case .active: "Active"
        case .suspended: "Suspended"
        case .disconnected: "Disconnected"
        case .incompatible: "Incompatible"
        case .permissionRequired: "Permission required"
        case .updateRequired: "Update required"
        case .error: "Error"
        }
    }
}

/// The user's on/off choice per extension, kept with the rest of this
/// edition's preferences. No entry means the user has not decided yet.
struct ExtensionPreferenceStore {
    private let defaults: UserDefaults
    static let keyPrefix = "extensions.preference."

    init(defaults: UserDefaults = EditionStorage.preferences) { self.defaults = defaults }

    func preference(for id: ExtensionIdentifier) -> ExtensionLifecycle.Preference {
        switch defaults.string(forKey: Self.keyPrefix + id.rawValue) {
        case "enabled": .enabled
        case "disabled": .disabled
        default: .undecided
        }
    }

    func set(_ preference: ExtensionLifecycle.Preference, for id: ExtensionIdentifier) {
        let key = Self.keyPrefix + id.rawValue
        switch preference {
        case .enabled: defaults.set("enabled", forKey: key)
        case .disabled: defaults.set("disabled", forKey: key)
        case .undecided: defaults.removeObject(forKey: key)
        }
    }
}
