import Foundation
import NotchakoExtensionKit

/// A macOS permission the Extensions page can help with. The companion asks
/// for it in its own name, and only after the user clicks the page's button.
struct ExtensionPermissionHint: Equatable, Sendable {
    enum Need: Equatable, Sendable {
        /// macOS (or the companion) has never asked: offer the button that asks.
        case ask
        /// The user said no before: only System Settings can change it now.
        case openPrivacySettings
    }

    let permission: ExtensionPermission
    let need: Need

    /// The Privacy & Security pane that holds this permission.
    var privacySettingsURL: URL? { Self.privacySettingsURL(for: permission) }

    static func privacySettingsURL(for permission: ExtensionPermission) -> URL? {
        let anchor: String? = switch permission {
        case .camera: "Privacy_Camera"
        // macOS lists system audio recording with screen recording.
        case .systemAudioCapture: "Privacy_ScreenCapture"
        default: nil
        }
        return anchor.flatMap { URL(string: "x-apple.systempreferences:com.apple.preference.security?\($0)") }
    }
}

extension ExtensionStatus {
    /// What the page offers for this extension's permissions, if anything.
    /// Only for an extension that is turned on and usable, and only from what
    /// the companion last reported: nothing is asked or checked here.
    var permissionHint: ExtensionPermissionHint? {
        guard isEnabled, lifecycle.installation == .present, compatibility.isCompatible else { return nil }
        for permission in descriptor.permissions.sorted(by: { $0.rawValue < $1.rawValue })
        where ExtensionPermissionHint.privacySettingsURL(for: permission) != nil {
            switch permissions[permission] {
            case .notDetermined: return ExtensionPermissionHint(permission: permission, need: .ask)
            case .denied: return ExtensionPermissionHint(permission: permission, need: .openPrivacySettings)
            default: continue
            }
        }
        return nil
    }
}
