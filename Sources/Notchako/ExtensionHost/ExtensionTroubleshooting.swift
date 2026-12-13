import Foundation
import NotchakoExtensionKit

/// Why something went wrong with a companion, in terms the Extensions page can
/// explain. Values only: the page decides the words.
enum ExtensionProblem: Equatable, Sendable {
    /// The app's code signature was not accepted.
    case notTrusted(ExtensionError.TrustFailure)
    /// This build of Notchako has no team identity, so it cannot check any companion.
    case cannotVerify
    /// macOS did not open the app.
    case couldNotStart
    case timedOut(ExtensionError.Operation)
    /// The companion refused the connection.
    case refused(ExtensionError.RejectionCode)
    case couldNotConnect
    /// The app's `manifest.json` is missing or not valid.
    case invalidManifest
    case incompatible(ExtensionCompatibility.Reason)
    /// The companion broke the message rules (malformed, oversized or too many messages).
    case misbehaved
    case permissionDenied(ExtensionPermission)
    /// The companion reported an error itself. `detail` is its short machine-readable reason.
    case companionError(detail: String?)
    case unavailable

    init(_ error: ExtensionError) {
        self = switch error {
        case .untrusted(.hostUnsigned): .cannotVerify
        case .untrusted(let failure): .notTrusted(failure)
        case .launchFailed: .couldNotStart
        case .timeout(let operation): .timedOut(operation)
        case .rejected(let code, _): .refused(code)
        case .connectionFailed, .disconnected, .notInstalled: .couldNotConnect
        case .invalidManifest: .invalidManifest
        case .incompatible(let reason): .incompatible(reason)
        case .protocolViolation, .payloadTooLarge, .schema, .overloaded: .misbehaved
        case .permissionDenied(let permission): .permissionDenied(permission)
        case .unavailable: .unavailable
        }
    }
}

/// What the troubleshooting line explains, one case per lifecycle state.
enum ExtensionTroubleshooting: Equatable, Sendable {
    case notInstalled
    /// Found and trusted; waiting for the user to turn it on.
    case installed
    case disabled
    case connecting
    /// `running` is false for an on-demand companion that is not needed now.
    /// `quitByUser` means Notchako will not start it until the user acts.
    case ready(running: Bool, quitByUser: Bool)
    case active
    case suspended
    /// The connection dropped; the last error, when one is known.
    case disconnected(ExtensionProblem?)
    case incompatible(ExtensionCompatibility.Reason)
    /// The permissions the companion still needs, sorted by name.
    case permissionRequired([ExtensionPermission])
    case updateRequired(ExtensionCompatibility.Reason)
    case error(ExtensionProblem)
}

extension ExtensionStatus {
    var troubleshooting: ExtensionTroubleshooting {
        switch state {
        case .notInstalled: return .notInstalled
        case .installed: return .installed
        case .disabled: return .disabled
        case .connecting: return .connecting
        case .ready: return .ready(running: isRunning, quitByUser: quitByUser)
        case .active: return .active
        case .suspended: return .suspended
        case .disconnected: return .disconnected(lastError.map(ExtensionProblem.init))
        case .incompatible, .updateRequired:
            let reason = compatibility.failureReason ?? .identifierMismatch
            return state == .incompatible ? .incompatible(reason) : .updateRequired(reason)
        case .permissionRequired:
            let missing = descriptor.permissions.filter { permissions[$0] != .granted }
            return .permissionRequired((missing.isEmpty ? descriptor.permissions : missing).sorted { $0.rawValue < $1.rawValue })
        case .error:
            return .error(problem)
        }
    }

    /// Where the companion runs from is not an Applications folder (for example
    /// Downloads or a disk image). macOS may move or block it there.
    var isOutsideApplicationsFolder: Bool {
        guard let location else { return false }
        return !location.deletingLastPathComponent().pathComponents.contains("Applications")
    }

    private var problem: ExtensionProblem {
        // Failures Notchako saw itself come first; then what the companion said.
        if lifecycle.installation == .untrusted || lifecycle.hasFailure, let lastError {
            return ExtensionProblem(lastError)
        }
        if lifecycle.report == .error { return .companionError(detail: statusDetail) }
        return lastError.map(ExtensionProblem.init) ?? .unavailable
    }
}
