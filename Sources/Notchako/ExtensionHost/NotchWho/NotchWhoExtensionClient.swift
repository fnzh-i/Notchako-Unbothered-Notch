import Foundation
import NotchakoExtensionKit
import NotchWhoContract

/// Turns what the NotchWho companion reports into what the notch shows, and
/// the user's clicks into NotchWho commands. Holds no camera, model or face
/// data: only phases and booleans cross the boundary.
@Observable
@MainActor
final class NotchWhoExtensionClient {
    nonisolated static let identifier = NotchWhoExtension.identifier
    /// How long the companion stays wanted after its activity ends, so a quick
    /// second try does not relaunch it (architecture section 10).
    nonisolated static let defaultGrace: TimeInterval = 10

    /// What the mascot shows. `.idle` when nothing is presented.
    private(set) var phase: NotchWhoPhase = .idle
    /// Latest facts from the companion, for the Extensions page.
    private(set) var status: NotchWhoStatusEvent?
    /// Whether Notchako's own mirror is using the camera.
    private(set) var hostCameraInUse = false
    /// Called on every phase change, including `.idle` when the activity ends,
    /// expires or the companion disconnects.
    @ObservationIgnored var onPhaseChange: ((NotchWhoPhase) -> Void)?

    @ObservationIgnored private let coordinator: ExtensionActivityCoordinator
    @ObservationIgnored private let channel: ExtensionChannel
    @ObservationIgnored private let grace: TimeInterval
    /// The activity the current phase belongs to.
    @ObservationIgnored private var activity: UUID?
    @ObservationIgnored private var needed = false
    @ObservationIgnored private var release: DispatchWorkItem?

    init(coordinator: ExtensionActivityCoordinator, channel: ExtensionChannel,
         grace: TimeInterval = NotchWhoExtensionClient.defaultGrace) {
        self.coordinator = coordinator
        self.channel = channel
        self.grace = grace
    }

    // MARK: From the companion

    func receive(_ event: ExtensionEvent) {
        if event.carries(NotchWhoPhaseEvent.self) {
            guard let update = try? event.decode(NotchWhoPhaseEvent.self) else { return }
            // Only the session the notch is presenting may change the mascot.
            guard coordinator.holds(update.activity, ownedBy: Self.identifier) else { return }
            activity = update.activity
            if update.phase == .idle {
                // The companion is done; its activity ends with the phase.
                coordinator.end(update.activity, from: Self.identifier)
                show(.idle)
            } else {
                release?.cancel()
                release = nil
                show(update.phase)
            }
        } else if event.carries(NotchWhoStatusEvent.self) {
            status = try? event.decode(NotchWhoStatusEvent.self)
        }
    }

    /// The coordinator's activities changed: an ended or expired session goes idle.
    func activitiesChanged() {
        guard let current = activity, !coordinator.holds(current, ownedBy: Self.identifier) else { return }
        activity = nil
        show(.idle)
        releaseAfterGrace()
    }

    func companionConnected() {
        // The companion starts fresh; tell it whether the mirror holds the camera.
        if hostCameraInUse { channel.send(NotchWhoCommand(action: .hostCameraBusy)) }
    }

    /// The Mac woke and the companion resumed: repeat who holds the camera.
    func companionResumed() {
        channel.send(NotchWhoCommand(action: hostCameraInUse ? .hostCameraBusy : .hostCameraFree), replaceable: true)
    }

    func companionDisconnected() {
        // The coordinator already dropped the activities; this covers a phase
        // that arrived without one still being on screen.
        activity = nil
        show(.idle)
    }

    // MARK: From the user

    /// Runs one verification session. Only ever called after a click.
    func startTest() {
        channel.userActed()
        want()
        channel.send(NotchWhoCommand(action: .startTest))
        releaseAfterGrace()
    }

    func cancel() {
        channel.send(NotchWhoCommand(action: .cancel))
    }

    /// Shows NotchWho's own setup window.
    func openEnrollment() {
        channel.userActed()
        want()
        if !channel.send(NotchWhoCommand(action: .openEnrollment)) { channel.open(settings: true) }
        releaseAfterGrace()
    }

    /// Shows NotchWho's own settings window.
    func openSettings() {
        channel.userActed()
        want()
        let command = ExtensionLifecycleCommand(action: .openSettings)
        if !channel.send(command) { channel.open(settings: true) }
        releaseAfterGrace()
    }

    /// Lets NotchWho ask macOS for a permission in its own name. Only ever
    /// called after a click. Until it has asked once, it ignores tests.
    func requestPermission(_ permission: ExtensionPermission) {
        channel.userActed()
        want()
        let command = ExtensionLifecycleCommand(action: .requestPermission, permission: permission)
        // Cannot be started: its window explains the permission instead.
        if !channel.send(command) { channel.open(settings: true) }
        releaseAfterGrace()
    }

    /// The mirror started or stopped using the camera.
    func hostCameraChanged(inUse: Bool) {
        guard inUse != hostCameraInUse else { return }
        hostCameraInUse = inUse
        channel.send(NotchWhoCommand(action: inUse ? .hostCameraBusy : .hostCameraFree), replaceable: true)
    }

    // MARK: Helpers

    private func show(_ new: NotchWhoPhase) {
        guard new != phase else { return }
        phase = new
        onPhaseChange?(new)
    }

    private func want() {
        release?.cancel()
        release = nil
        guard !needed else { return }
        needed = true
        channel.setNeeded(true)
    }

    /// The companion stays wanted while a session is on screen, then for a short grace.
    private func releaseAfterGrace() {
        guard needed else { return }
        release?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.release = nil
            if let current = self.activity, self.coordinator.holds(current, ownedBy: Self.identifier) { return }
            self.needed = false
            self.channel.setNeeded(false)
        }
        release = work
        DispatchQueue.main.asyncAfter(deadline: .now() + grace, execute: work)
    }
}
