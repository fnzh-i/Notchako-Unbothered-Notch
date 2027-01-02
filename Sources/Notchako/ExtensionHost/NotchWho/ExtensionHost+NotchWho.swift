import Foundation
import NotchakoExtensionKit
import NotchWhoContract

/// What the NotchWho card can offer right now.
enum NotchWhoAction: CaseIterable, Sendable {
    case startTest, cancel, openEnrollment, openSettings
}

extension ExtensionHost {
    /// Latest facts from the companion (kept after it quits), for the Extensions page.
    var notchWhoStatus: NotchWhoStatusEvent? { notchWho.status }

    /// Actions that can run now. Opening NotchWho's own windows needs only a
    /// trusted install; a test also needs it turned on, set up, idle and the
    /// camera free of the mirror.
    var notchWhoActions: Set<NotchWhoAction> {
        guard capturePresentationAllowed, let status = status(of: NotchWhoExtension.identifier), status.lifecycle.installation == .present else {
            return []
        }
        var actions: Set<NotchWhoAction> = [.openEnrollment, .openSettings]
        if notchWho.phase.isActive {
            actions.insert(.cancel)
        } else if status.isEnabled, status.compatibility.isCompatible, !notchWho.hostCameraInUse {
            // Before the first status report nothing says it cannot run: the
            // companion explains itself if it is not set up.
            let ready = notchWhoStatus.map { $0.recognitionEnabled && $0.modelsReady && $0.hasProfile && !$0.busy } ?? true
            if ready { actions.insert(.startTest) }
        }
        return actions
    }

    /// Runs one verification session. Only ever called after a click.
    func startTest() {
        guard capturePresentationAllowed, status(of: NotchWhoExtension.identifier)?.isEnabled == true else { return }
        notchWho.startTest()
    }

    /// Shows NotchWho's own setup window. Only ever called after a click.
    func openEnrollment() {
        guard capturePresentationAllowed, status(of: NotchWhoExtension.identifier) != nil else { return }
        notchWho.openEnrollment()
    }
}
