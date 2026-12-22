import BrowserLiveAudioContract
import Foundation
import NotchakoExtensionKit
#if NOTCHWHO_EXTENSION
import NotchWhoContract
#endif

/// One button on an extension's card. Each runs only from a click.
enum ExtensionCardAction: Equatable {
    /// Asks the companion for a permission, or opens System Settings for it.
    case permission(ExtensionPermissionHint)
    /// NotchWho: run one check; the mascot shows in the notch.
    case test
    /// NotchWho: stop the check that is running.
    case stopTest
    /// Shows the companion's own window.
    case openSettings(title: String)
}

/// Everything one card on the Extensions page shows, worked out from the host's
/// facts. Values only, so the page stays a thin view and tests can read it.
struct ExtensionCard: Equatable {
    let status: ExtensionStatus
    /// What the extension does.
    let summary: String
    /// "Version 1.0.0" once the installed app's manifest was read.
    let version: String?
    /// The short state line, or what a missing permission needs.
    let stateLine: String
    /// One or two sentences on what is wrong and what to do, when that helps.
    let troubleshooting: String?
    /// Buttons, in the order the card shows them.
    let actions: [ExtensionCardAction]
}

extension ExtensionHost {
    func card(for status: ExtensionStatus) -> ExtensionCard {
        let name = status.descriptor.displayName
        var actions: [ExtensionCardAction] = []
        if let hint = status.permissionHint { actions.append(.permission(hint)) }
        #if NOTCHWHO_EXTENSION
        if status.id == NotchWhoExtension.identifier {
            let available = notchWhoActions
            // A missing permission comes first: a test cannot run without it.
            if available.contains(.cancel) {
                actions.append(.stopTest)
            } else if available.contains(.startTest), status.permissionHint == nil {
                actions.append(.test)
            }
            if available.contains(.openSettings) {
                // Not set up yet: its window is where that happens.
                let setUp = notchWhoStatus.map { !$0.hasProfile } ?? false
                actions.append(.openSettings(title: setUp ? "Set Up…" : "Open \(name)…"))
            }
            return ExtensionCard(status: status, summary: Self.summary(of: status), version: Self.version(of: status),
                                 stateLine: Self.stateLine(of: status),
                                 troubleshooting: status.troubleshooting.message(for: name, status: status),
                                 actions: actions)
        }
        #endif
        if status.lifecycle.installation == .present { actions.append(.openSettings(title: "Settings…")) }
        return ExtensionCard(status: status, summary: Self.summary(of: status), version: Self.version(of: status),
                             stateLine: Self.stateLine(of: status),
                             troubleshooting: status.troubleshooting.message(for: name, status: status),
                             actions: actions)
    }

    /// What a card button does. Only ever called from a click.
    func perform(_ action: ExtensionCardAction, for id: ExtensionIdentifier) {
        switch action {
        case .permission(let hint):
            switch hint.need {
            case .ask: requestPermission(hint.permission, for: id)
            case .openPrivacySettings: openPrivacySettings(for: hint.permission)
            }
        case .test:
            #if NOTCHWHO_EXTENSION
            if id == NotchWhoExtension.identifier { startTest() }
            #endif
        case .stopTest:
            #if NOTCHWHO_EXTENSION
            if id == NotchWhoExtension.identifier { notchWho.cancel() }
            #endif
        case .openSettings:
            openSettings(for: id)
        }
    }

    private static func summary(of status: ExtensionStatus) -> String {
        #if !DIRECT_DISTRIBUTION
        // In App Store builds it only feeds the bars; now playing stays the
        // App Store edition's own, so the card does not promise more.
        if status.id == BrowserLiveAudioExtension.identifier { return "Live music bars that follow the beat." }
        #endif
        return status.summary
    }

    private static func version(of status: ExtensionStatus) -> String? {
        guard status.lifecycle.installation != .missing, let version = status.installedVersion else { return nil }
        return "Version \(version)"
    }

    private static func stateLine(of status: ExtensionStatus) -> String {
        if let hint = status.permissionHint { return hint.line }
        // Ready in the registry can mean installed and enabled, not a
        // successful application-level connection. Avoid implying live audio.
        if status.id == BrowserLiveAudioExtension.identifier, status.state == .ready,
           status.lifecycle.link != .connected { return "Available · not connected" }
        return status.state.title
    }
}

extension ExtensionTroubleshooting {
    /// The words under a card. `nil` when the state line already says enough.
    func message(for name: String, status: ExtensionStatus) -> String? {
        switch self {
        case .notInstalled, .disabled, .connecting, .active:
            return nil
        case .installed:
            return status.isOutsideApplicationsFolder ? Self.moveToApplications(name) : nil
        case .ready(_, let quitByUser):
            if quitByUser { return "You quit \(name). Use it here and Notchako starts it again." }
            return status.isOutsideApplicationsFolder ? Self.moveToApplications(name) : nil
        case .suspended:
            return "Paused while the Mac sleeps. It picks up again after wake."
        case .disconnected(let problem):
            let lead = "\(name) stopped unexpectedly. Notchako reconnects when it needs it."
            guard let problem, let detail = problem.message(for: name) else { return lead }
            return lead + " " + detail
        case .incompatible(let reason):
            if case .hostVersionBelowMinimum(let version) = reason {
                return "This \(name) needs Notchako \(version) or later. Update Notchako."
            }
            return "This \(name) cannot work with this Notchako. Install a matching version of \(name)."
        case .permissionRequired(let permissions):
            // The card's button covers the usual case; this is for the rest.
            guard status.permissionHint == nil else { return nil }
            let names = permissions.map(Self.permissionName).joined(separator: " and ")
            return "\(name) needs \(names) access. Open \(name) to allow it."
        case .updateRequired(let reason):
            if case .extensionVersionBelowMinimum(let version) = reason {
                return "Notchako needs \(name) \(version) or later. Install the newer version."
            }
            return "Install the newer version of \(name)."
        case .error(let problem):
            return problem.message(for: name) ?? "Something went wrong with \(name). Open it to see more."
        }
    }

    private static func moveToApplications(_ name: String) -> String {
        "\(name) is not in the Applications folder. Move it there so macOS keeps it in place."
    }

    private static func permissionName(_ permission: ExtensionPermission) -> String {
        switch permission {
        case .camera: "camera"
        case .systemAudioCapture: "system audio"
        default: permission.rawValue
        }
    }
}

extension ExtensionProblem {
    /// Plain words for the card. `nil` when there is nothing more useful to say.
    func message(for name: String) -> String? {
        switch self {
        case .notTrusted(.unexpectedPeer):
            "Another app is using \(name)'s connection. Quit that app, or reinstall \(name)."
        case .notTrusted:
            "Notchako could not verify this copy of \(name). Reinstall it from its official download."
        case .cannotVerify:
            "This build of Notchako is not signed, so it cannot check extensions."
        case .couldNotStart:
            "macOS did not open \(name). Try opening it once from the Applications folder."
        case .timedOut:
            "\(name) took too long to answer. Try again in a moment."
        case .refused(.busy):
            "\(name) is already working with another copy of Notchako."
        case .refused:
            "\(name) refused the connection. Updating \(name) or Notchako may help."
        case .couldNotConnect:
            "Notchako could not reach \(name). Try again in a moment."
        case .invalidManifest:
            "This copy of \(name) looks damaged. Reinstall it."
        case .incompatible:
            "This \(name) cannot work with this Notchako. Install a matching version."
        case .misbehaved:
            "\(name) sent messages Notchako could not use, so Notchako disconnected it. Updating \(name) may help."
        case .permissionDenied:
            "\(name) does not have the permission it needs. Open \(name) to allow it."
        case .companionError:
            "\(name) reported a problem. Open it to see more."
        case .unavailable:
            nil
        }
    }
}
