import Foundation
import NotchakoExtensionKit

/// What the discovery and transport layer knows about one extension. The
/// user's on/off choice is not part of it: the host keeps that itself.
struct ExtensionBackendReport: Equatable, Sendable {
    var id: ExtensionIdentifier
    var installation: ExtensionLifecycle.Installation = .missing
    var compatibility: ExtensionCompatibility = .compatible
    var link: ExtensionLifecycle.Link = .idle
    /// The companion's latest `ExtensionStatusReport` state.
    var reported: ExtensionReportedState?
    /// A host-side failure (launch, handshake, timeout) that still needs attention.
    var hasFailure = false
    var installedVersion: ExtensionVersion?
    /// Where the companion app is on disk.
    var location: URL?
    var isRunning = false
    var permissions: [ExtensionPermission: ExtensionPermissionStatus] = [:]
    /// The one-line description from the companion's manifest, once it was read.
    var summary: String?
    /// One short line from the companion (`ExtensionStatusReport.message`).
    var detail: String?
    /// The companion's machine-readable reason (`ExtensionStatusReport.detail`).
    var statusDetail: String?
    var lastError: ExtensionError?
    /// The user quit the companion. It is not started again until the user acts
    /// on it or Notchako starts again.
    var quitByUser = false

    init(id: ExtensionIdentifier) { self.id = id }

    /// Nothing found: what every extension reads with no companion installed.
    static func notInstalled(_ id: ExtensionIdentifier) -> ExtensionBackendReport { ExtensionBackendReport(id: id) }
}

/// Finds companions and talks to them. `ExtensionHost` is the only caller, so a
/// real implementation can replace the inert one without touching the rest of
/// the app.
///
/// Rules for implementations:
/// - Nothing starts before `start(descriptors:)`. Only the descriptors given
///   there are looked for; nothing else is scanned or launched.
/// - A companion is launched or connected only while its preference is
///   `.enabled` and the host says it is needed (`setNeeded`), or when the user
///   asks for its window (`open`). A companion the user starts by hand may be
///   connected while its preference is `.enabled`.
/// - The three callbacks run on the main actor. Events are delivered only from
///   connections whose code signature was accepted; the identifier passed with
///   them comes from that connection, never from the message.
/// - A connection that ends for any reason (goodbye, crash, turned off, a new
///   session) is reported once through `onDisconnect`, before a later
///   `onStatusChange` shows the new link state.
/// - Nothing is ever started again after the user quit a companion, until
///   `noteUserAction` or a new `start`.
@MainActor
protocol ExtensionHostBackend: AnyObject {
    /// Discovery or connection facts changed for one extension.
    var onStatusChange: ((ExtensionBackendReport) -> Void)? { get set }
    /// An event from an authenticated companion.
    var onEvent: ((ExtensionIdentifier, ExtensionEvent) -> Void)? { get set }
    /// The companion's connection ended. Everything from that session is stale.
    var onDisconnect: ((ExtensionIdentifier) -> Void)? { get set }
    /// The Mac woke and the companion was told to resume: clients repeat what they want.
    var onResume: ((ExtensionIdentifier) -> Void)? { get set }
    /// Independent physical sleep/wake reason; the host combines its own
    /// display/lifecycle reasons before allowing presentation again.
    var onCapturePresentationChanged: ((Bool) -> Void)? { get set }
    func setCapturePresentationAllowed(_ allowed: Bool)

    func start(descriptors: [ExtensionDescriptor])
    /// Says goodbye to every connected companion and stops looking.
    func stop()
    /// Waits, at most `timeout` seconds, for the goodbyes `stop` started.
    func waitUntilStopped(timeout: TimeInterval) async
    /// Looks again (for example when the Extensions page opens).
    func refresh()
    func setPreference(_ preference: ExtensionLifecycle.Preference, for id: ExtensionIdentifier)
    /// Whether the host wants this companion running right now.
    func setNeeded(_ needed: Bool, for id: ExtensionIdentifier)
    /// The user clicked something for this extension (an action on its page).
    /// Lifts the hold after the user quit the companion or a start failed.
    func noteUserAction(for id: ExtensionIdentifier)
    /// Queues a command. `replaceable` lets a newer command of the same topic
    /// replace an unsent older one. Returns false when it cannot be delivered
    /// (not installed, not enabled, not trusted).
    @discardableResult
    func send(_ command: ExtensionCommand, to id: ExtensionIdentifier, replaceable: Bool) -> Bool
    /// A momentary user command may only enter a currently authenticated
    /// connection. It is never queued for discovery, launch or reconnect.
    @discardableResult
    func sendConnected(_ command: ExtensionCommand, to id: ExtensionIdentifier) -> Bool
    /// Opens the companion app, showing its settings window when `settings` is true.
    /// Only ever called after a click.
    func open(_ id: ExtensionIdentifier, settings: Bool)
    /// An event on a known topic from this companion failed to decode or
    /// validate. Counted against its current connection, which ends after a
    /// few (architecture section 5.4).
    func reportSchemaFailure(for id: ExtensionIdentifier)
}

// Inert and testing transports may ignore the physical workspace gate.
extension ExtensionHostBackend {
    var onCapturePresentationChanged: ((Bool) -> Void)? {
        get { nil }
        set {}
    }
    func setCapturePresentationAllowed(_ allowed: Bool) {}
    func sendConnected(_ command: ExtensionCommand, to id: ExtensionIdentifier) -> Bool { false }
}

/// A backend that never finds, launches or sends anything, so every extension
/// reads Not installed. It starts no timer and observes nothing. Tests use it;
/// the app uses `RuntimeExtensionBackend`.
@MainActor
final class InertExtensionBackend: ExtensionHostBackend {
    var onStatusChange: ((ExtensionBackendReport) -> Void)?
    var onEvent: ((ExtensionIdentifier, ExtensionEvent) -> Void)?
    var onDisconnect: ((ExtensionIdentifier) -> Void)?
    var onResume: ((ExtensionIdentifier) -> Void)?

    private var descriptors: [ExtensionDescriptor] = []

    func start(descriptors: [ExtensionDescriptor]) {
        self.descriptors = descriptors
        refresh()
    }

    func stop() { descriptors = [] }
    func waitUntilStopped(timeout: TimeInterval) async {}

    func refresh() {
        for descriptor in descriptors { onStatusChange?(.notInstalled(descriptor.id)) }
    }

    func setPreference(_ preference: ExtensionLifecycle.Preference, for id: ExtensionIdentifier) {}
    func setNeeded(_ needed: Bool, for id: ExtensionIdentifier) {}
    func noteUserAction(for id: ExtensionIdentifier) {}
    func send(_ command: ExtensionCommand, to id: ExtensionIdentifier, replaceable: Bool) -> Bool { false }
    func open(_ id: ExtensionIdentifier, settings: Bool) {}
    func reportSchemaFailure(for id: ExtensionIdentifier) {}
}

/// The part of the backend one client may use: its own companion only.
@MainActor
struct ExtensionChannel {
    let id: ExtensionIdentifier
    private weak var backend: (any ExtensionHostBackend)?

    init(id: ExtensionIdentifier, backend: any ExtensionHostBackend) {
        self.id = id
        self.backend = backend
    }

    @discardableResult
    func send<P: ExtensionPayload>(_ payload: P, replaceable: Bool = false) -> Bool {
        guard let backend, let command = try? ExtensionCommand(payload) else { return false }
        return backend.send(command, to: id, replaceable: replaceable)
    }

    /// True means accepted by the current local transport, not executed or
    /// acknowledged by the companion or by the media app it controls.
    @discardableResult
    func sendConnected<P: ExtensionPayload>(_ payload: P) -> Bool {
        guard let backend, let command = try? ExtensionCommand(payload) else { return false }
        return backend.sendConnected(command, to: id)
    }

    /// Decodes and validates an event from this companion. A failure is
    /// counted against its connection and gives `nil`.
    func decode<P: ExtensionPayload>(_ event: ExtensionEvent, as type: P.Type) -> P? {
        do { return try event.decode(type) } catch {
            backend?.reportSchemaFailure(for: id)
            return nil
        }
    }

    func setNeeded(_ needed: Bool) { backend?.setNeeded(needed, for: id) }
    /// Call before acting on a click, so a companion the user quit may start again.
    func userActed() { backend?.noteUserAction(for: id) }
    func open(settings: Bool) { backend?.open(id, settings: settings) }
}
