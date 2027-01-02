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
    /// Longest wait after a click for the companion to start, connect and
    /// begin what was asked. Covers a slow launch (8 s) and handshake (5 s)
    /// with room to spare; after it Notchako lets go so nothing hangs.
    nonisolated static let defaultLaunchLimit: TimeInterval = 30
    /// Longest wait for the answer to a permission request. The user may take
    /// a while at the macOS camera prompt.
    nonisolated static let defaultPermissionLimit: TimeInterval = 60

    /// What a click still waits for before the grace may start.
    enum Waiting: Equatable {
        /// The companion connected, so the queued command reached it.
        case connection
        /// A test: its session began (an activity or a first phase arrived).
        case session
        /// A permission request: the companion reported the answer.
        case permission(ExtensionPermission)
    }

    /// What the mascot shows. `.idle` when nothing is presented.
    private(set) var phase: NotchWhoPhase = .idle
    /// Latest facts from the companion, for the Extensions page.
    private(set) var status: NotchWhoStatusEvent?
    /// Whether Notchako's own mirror is using the camera.
    private(set) var hostCameraInUse = false
    private(set) var capturePresentationAllowed = true
    @ObservationIgnored private var requiresExplicitTest = false
    @ObservationIgnored private var retiredActivities: [UUID] = []

    /// Refuse a mirror while a companion request/session is known active.
    /// This is host-side arbitration, not an invented remote camera ACK.
    var canHostAcquireCamera: Bool {
        !hostCameraInUse && hostReservationCanStart
    }
    var hostReservationCanStart: Bool {
        capturePresentationAllowed && !phase.isActive && !holdsSession
            && waiting == nil && !(isConnected && status?.busy == true)
    }
    /// Called on every phase change, including `.idle` when the activity ends,
    /// expires or the companion disconnects.
    @ObservationIgnored var onPhaseChange: ((NotchWhoPhase) -> Void)?
    /// What the last click still waits for; `nil` once it arrived or the limit passed.
    @ObservationIgnored private(set) var waiting: Waiting?
    /// Whether Notchako currently wants the companion running.
    var isWanted: Bool { needed }

    @ObservationIgnored private let coordinator: ExtensionActivityCoordinator
    @ObservationIgnored private let channel: ExtensionChannel
    @ObservationIgnored private let grace: TimeInterval
    @ObservationIgnored private let launchLimit: TimeInterval
    @ObservationIgnored private let permissionLimit: TimeInterval
    /// The activity the current phase belongs to.
    @ObservationIgnored private var activity: UUID?
    /// A NotchWho activity is in the coordinator (a session is on screen).
    @ObservationIgnored private var holdsSession = false
    @ObservationIgnored private var isConnected = false
    @ObservationIgnored private var needed = false
    @ObservationIgnored private var release: DispatchWorkItem?
    @ObservationIgnored private var limit: DispatchWorkItem?

    init(coordinator: ExtensionActivityCoordinator, channel: ExtensionChannel,
         grace: TimeInterval = NotchWhoExtensionClient.defaultGrace,
         launchLimit: TimeInterval = NotchWhoExtensionClient.defaultLaunchLimit,
         permissionLimit: TimeInterval = NotchWhoExtensionClient.defaultPermissionLimit) {
        self.coordinator = coordinator
        self.channel = channel
        self.grace = grace
        self.launchLimit = launchLimit
        self.permissionLimit = permissionLimit
    }

    // MARK: From the companion

    /// A body that does not decode is counted against the connection.
    func receive(_ event: ExtensionEvent) {
        guard capturePresentationAllowed else { return }
        if event.carries(NotchWhoPhaseEvent.self) {
            guard let update = channel.decode(event, as: NotchWhoPhaseEvent.self) else { return }
            // Only the session the notch is presenting may change the mascot.
            guard coordinator.holds(update.activity, ownedBy: Self.identifier) else { return }
            activity = update.activity
            if waiting == .session { stopWaiting() }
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
            guard let update = channel.decode(event, as: NotchWhoStatusEvent.self) else { return }
            status = update
        }
    }

    /// The coordinator's activities changed: a session that began stops the
    /// launch wait; an ended or expired one goes idle and starts the grace.
    func activitiesChanged() {
        guard capturePresentationAllowed else { return }
        let holding = coordinator.activities.contains { $0.owner == Self.identifier }
        if holding, !holdsSession {
            holdsSession = true
            if waiting == .session { stopWaiting() }
        }
        if let current = activity, !coordinator.holds(current, ownedBy: Self.identifier) {
            activity = nil
            show(.idle)
        }
        if !holding, holdsSession {
            holdsSession = false
            releaseAfterGrace()
        }
    }

    func companionConnected() {
        isConnected = true
        // The companion starts fresh; tell it whether the mirror holds the camera.
        if capturePresentationAllowed && hostCameraInUse { channel.send(NotchWhoCommand(action: .hostCameraBusy)) }
        // Commands queued for the start were delivered with the connection.
        if waiting == .connection {
            stopWaiting()
            releaseAfterGrace()
        }
    }

    /// The companion's facts changed. A permission request is answered once a
    /// live connection reports anything but "not asked yet" for it.
    func statusChanged(connected: Bool, permissions: [ExtensionPermission: ExtensionPermissionStatus]) {
        guard connected, case .permission(let permission)? = waiting,
              let answer = permissions[permission], answer != .notDetermined else { return }
        stopWaiting()
        releaseAfterGrace()
    }

    /// The Mac woke and the companion resumed: repeat who holds the camera.
    func companionResumed() {
        guard capturePresentationAllowed else { return }
        channel.send(NotchWhoCommand(action: hostCameraInUse ? .hostCameraBusy : .hostCameraFree), replaceable: true)
    }

    func companionDisconnected() {
        isConnected = false
        // The coordinator already dropped the activities; this covers a phase
        // that arrived without one still being on screen.
        activity = nil
        show(.idle)
        // A click still waiting keeps it wanted until its limit, so a
        // reconnect can still deliver what was asked.
    }

    // MARK: From the user

    /// Runs one verification session. Only ever called after a click. The
    /// grace starts when the session ends, not at the click, so a slow start
    /// does not make Notchako let go before the session begins.
    func startTest() {
        guard capturePresentationAllowed, !hostCameraInUse else { return }
        requiresExplicitTest = false
        channel.userActed()
        want()
        channel.send(NotchWhoCommand(action: .startTest))
        wait(for: .session, limit: launchLimit)
    }

    func cancel() {
        channel.send(NotchWhoCommand(action: .cancel))
    }

    /// Shows NotchWho's own setup window.
    func openEnrollment() {
        guard capturePresentationAllowed, !hostCameraInUse else { return }
        channel.userActed()
        want()
        if !channel.send(NotchWhoCommand(action: .openEnrollment)) { channel.open(settings: true) }
        afterCommand()
    }

    /// Shows NotchWho's own settings window.
    func openSettings() {
        guard capturePresentationAllowed else { return }
        channel.userActed()
        want()
        let command = ExtensionLifecycleCommand(action: .openSettings)
        if !channel.send(command) { channel.open(settings: true) }
        afterCommand()
    }

    /// Lets NotchWho ask macOS for a permission in its own name. Only ever
    /// called after a click. Until it has asked once, it ignores tests.
    func requestPermission(_ permission: ExtensionPermission) {
        guard capturePresentationAllowed, permission != .camera || !hostCameraInUse else { return }
        channel.userActed()
        want()
        let command = ExtensionLifecycleCommand(action: .requestPermission, permission: permission)
        // Cannot be started: its window explains the permission instead.
        if !channel.send(command) { channel.open(settings: true) }
        // Stays wanted until the answer arrives, so a user who takes a while at
        // the macOS prompt still sees the page update.
        wait(for: .permission(permission), limit: permissionLimit)
    }

    /// The mirror started or stopped using the camera.
    func hostCameraChanged(inUse: Bool) {
        guard inUse != hostCameraInUse else { return }
        hostCameraInUse = inUse
        guard capturePresentationAllowed else { return }
        channel.send(NotchWhoCommand(action: inUse ? .hostCameraBusy : .hostCameraFree), replaceable: true)
    }

    /// A privacy boundary retires the current request and any known activity.
    /// A late renewal or new unsolicited session cannot restore the mascot
    /// after wake: only a fresh explicit test can open that presentation gate.
    func setCapturePresentationAllowed(_ allowed: Bool) {
        guard capturePresentationAllowed != allowed else { return }
        capturePresentationAllowed = allowed
        if allowed {
            if isConnected { companionResumed() }
            return
        }
        requiresExplicitTest = true
        for old in coordinator.activities where old.owner == Self.identifier {
            if !retiredActivities.contains(old.id) { retiredActivities.append(old.id) }
        }
        if retiredActivities.count > 32 { retiredActivities.removeFirst(retiredActivities.count - 32) }
        if needed || holdsSession || waiting != nil || phase.isActive { cancel() }
        stopWaiting()
        release?.cancel(); release = nil
        activity = nil
        holdsSession = false
        show(.idle)
        if needed {
            needed = false
            // Runtime clears queued commands when this need is withdrawn.
            channel.setNeeded(false)
        }
    }

    func acceptsRecognitionActivity(_ id: UUID) -> Bool {
        capturePresentationAllowed && !hostCameraInUse && !requiresExplicitTest && !retiredActivities.contains(id)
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

    /// After a command that opens one of NotchWho's windows: the grace starts
    /// once the command reached the companion.
    private func afterCommand() {
        if isConnected {
            stopWaiting()
            releaseAfterGrace()
        } else {
            wait(for: .connection, limit: launchLimit)
        }
    }

    /// Keeps the companion wanted until `what` arrives, but never longer than `limit`.
    private func wait(for what: Waiting, limit seconds: TimeInterval) {
        waiting = what
        limit?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.waiting == what else { return }
            self.limit = nil
            self.waiting = nil
            self.releaseIfIdle()
        }
        limit = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func stopWaiting() {
        waiting = nil
        limit?.cancel()
        limit = nil
    }

    /// The companion stays wanted while a session is on screen or a click
    /// waits for something, then for a short grace.
    private func releaseAfterGrace() {
        guard needed else { return }
        release?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.release = nil
            self.releaseIfIdle()
        }
        release = work
        DispatchQueue.main.asyncAfter(deadline: .now() + grace, execute: work)
    }

    private func releaseIfIdle() {
        guard needed, waiting == nil, !holdsSession else { return }
        if let current = activity, coordinator.holds(current, ownedBy: Self.identifier) { return }
        needed = false
        channel.setNeeded(false)
    }
}
