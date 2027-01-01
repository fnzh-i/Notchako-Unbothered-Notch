import AppKit
import Observation
import ServiceManagement

/// Reflects the system registration, never an independently saved preference.
enum LoginItemStatus: Equatable {
    case enabled, requiresApproval, notRegistered, notFound, unavailable, unknown

    init(_ status: SMAppService.Status) {
        switch status {
        case .enabled: self = .enabled
        case .requiresApproval: self = .requiresApproval
        case .notRegistered: self = .notRegistered
        case .notFound: self = .notFound
        @unknown default: self = .unknown
        }
    }

    var isEnabled: Bool { self == .enabled }
    // A fresh installed app can report notFound before its first registration.
    var canRegister: Bool { self == .notRegistered || self == .notFound }
    var canToggle: Bool { self == .enabled || canRegister }
    var canRemove: Bool { self == .requiresApproval }

    var explanation: String? {
        switch self {
        case .enabled, .notRegistered: nil
        case .requiresApproval: "Approval required. Notchako won't launch automatically until enabled in Login Items."
        case .notFound: "macOS has not found this login item yet. Turn on Launch at Login to request registration."
        case .unavailable: "Launch at Login requires the Notchako app bundle."
        case .unknown: "macOS couldn't confirm the login item status. Check Login Items."
        }
    }

    var accessibilityValue: String {
        switch self {
        case .enabled: "On"
        case .requiresApproval: "Off, approval required"
        case .notRegistered: "Off"
        case .notFound: "Off, login item not found"
        case .unavailable, .unknown: "Unavailable"
        }
    }
}

/// Narrow dependency boundary so tests never register a real login item.
@MainActor
protocol LoginItemServicing {
    var isSupported: Bool { get }
    var status: LoginItemStatus { get }
    func register() throws
    func unregister() throws
    func openSettings()
}

@MainActor
struct SystemLoginItemService: LoginItemServicing {
    // A terminal or test executable cannot be a main-app login item.
    var isSupported: Bool { Bundle.main.bundleURL.pathExtension == "app" }
    var status: LoginItemStatus { LoginItemStatus(SMAppService.mainApp.status) }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
    func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}

/// Owns only UI state. macOS remains the source of truth; opening settings,
/// restoring app defaults and launching the app never register anything.
@MainActor @Observable
final class LoginItemController {
    @ObservationIgnored private let service: any LoginItemServicing
    private(set) var status: LoginItemStatus
    private(set) var errorMessage: String?

    convenience init() { self.init(service: SystemLoginItemService()) }

    init(service: any LoginItemServicing) {
        self.service = service
        status = service.isSupported ? service.status : .unavailable
    }

    /// Reconcile on every appearance/activation and before each explicit action.
    func refresh() {
        let actual = service.isSupported ? service.status : .unavailable
        if actual != status {
            status = actual
            errorMessage = nil
        }
    }

    /// No optimistic switch, delayed write, helper, fallback or auto-enrollment.
    /// The system may return approval-needed even when register() throws.
    func setEnabled(_ enabled: Bool) {
        refresh()
        guard enabled ? status.canRegister : (status == .enabled || status.canRemove) else { return }
        errorMessage = nil
        var failed = false
        do {
            if enabled { try service.register() } else { try service.unregister() }
        } catch {
            failed = true
        }
        refresh()
        let achieved = enabled ? status == .enabled : status == .notRegistered
        if achieved || (enabled && status == .requiresApproval) { return }
        errorMessage = failed
            ? "Couldn't change Launch at Login. Check Login Items or try again."
            : "macOS hasn't confirmed the change. Check Login Items or try again."
    }

    var canOpenSettings: Bool { status != .unavailable }
    var needsHelp: Bool { status.explanation != nil || errorMessage != nil }

    /// Only the explicit Open Login Items button opens System Settings.
    func openSettings() {
        guard canOpenSettings else { return }
        service.openSettings()
    }
}
