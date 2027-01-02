import AppKit
import BrowserLiveAudioContract
import Foundation
import NotchakoExtensionKit
#if NOTCHWHO_EXTENSION
import NotchWhoContract
#endif

/// The one place the app talks to companion extensions. It knows the approved
/// extensions of this edition, keeps the user's on/off choice for each, routes
/// companion events to the typed clients and owns the activity coordinator.
/// Discovery and transport sit behind `ExtensionHostBackend`
/// (`RuntimeExtensionBackend` in the app).
///
/// With no companion installed or turned on it does nothing at all: no timer,
/// no socket, no launch, no permission prompt.
@Observable
@MainActor
final class ExtensionHost {
    static let shared = ExtensionHost()

    /// The allow-list of this edition, in the order the Extensions page shows it.
    /// App Store builds never list experimental extensions.
    nonisolated static var approvedDescriptors: [ExtensionDescriptor] {
        #if NOTCHWHO_EXTENSION
        [NotchWhoExtension.descriptor, BrowserLiveAudioExtension.descriptor]
        #else
        [BrowserLiveAudioExtension.descriptor]
        #endif
    }

    /// Contract events each companion may send, on top of the kit's own.
    nonisolated static func eventTopics(for id: ExtensionIdentifier) -> Set<String> {
        switch id {
        #if NOTCHWHO_EXTENSION
        case NotchWhoExtension.identifier: [NotchWhoPhaseEvent.topic, NotchWhoStatusEvent.topic]
        #endif
        case BrowserLiveAudioExtension.identifier:
            #if DIRECT_DISTRIBUTION
            [AudioLevelsEvent.topic, NowPlayingEvent.topic, NowPlayingArtworkEvent.topic]
            #else
            // App Store builds take only levels from it: now playing stays the
            // App Store edition's own (Apple Music and Spotify), so the
            // companion's now-playing messages are not even accepted.
            [AudioLevelsEvent.topic]
            #endif
        default: []
        }
    }

    /// The bundle identifier the hello names. Informational only: companions
    /// trust the connection's code signature, not this.
    nonisolated static var hostBundleIdentifier: String {
        if let own = Bundle.main.bundleIdentifier, NotchakoHost.bundleIdentifiers.contains(own) { return own }
        #if DIRECT_DISTRIBUTION
        return "dev.fnsh.notchako.direct"
        #else
        return "dev.fnsh.notchako"
        #endif
    }

    /// The app's own backend: finds, checks, starts and talks to companions.
    static func makeBackend() -> RuntimeExtensionBackend {
        RuntimeExtensionBackend(environment: .live(hostVersion: ExtensionVersion(AppInfo.version) ?? ExtensionVersion(1),
                                                   hostBundleIdentifier: hostBundleIdentifier,
                                                   eventTopics: { eventTopics(for: $0) }))
    }

    /// Longest wait for companions to hear goodbye when Notchako quits.
    nonisolated static let quitWait: TimeInterval = 1.5

    nonisolated static var policies: [ExtensionIdentifier: ExtensionActivityPolicy] {
        var policies = [BrowserLiveAudioExtension.identifier: ExtensionActivityPolicy.browserLiveAudio]
        #if NOTCHWHO_EXTENSION
        policies[NotchWhoExtension.identifier] = .notchWho
        #endif
        return policies
    }

    /// One entry per approved extension, in `approvedDescriptors` order.
    private(set) var statuses: [ExtensionStatus]
    /// What the coordinator presents right now.
    private(set) var presentedActivity: ExtensionActivity?
    private(set) var isStarted = false
    /// Combine host visibility with the runtime's independent system-sleep fence.
    private(set) var capturePresentationAllowed = true
    @ObservationIgnored private var hostCaptureAllowed = true
    @ObservationIgnored private var transportCaptureAllowed = true
    @ObservationIgnored var onCapturePresentationChange: ((Bool) -> Void)?

    @ObservationIgnored let coordinator: ExtensionActivityCoordinator
    #if NOTCHWHO_EXTENSION
    @ObservationIgnored let notchWho: NotchWhoExtensionClient
    #endif
    @ObservationIgnored let liveAudio: LiveAudioExtensionClient

    @ObservationIgnored private let backend: any ExtensionHostBackend
    @ObservationIgnored private let store: ExtensionPreferenceStore
    @ObservationIgnored private let clock: @Sendable () -> TimeInterval
    @ObservationIgnored private let reveal: (URL) -> Void
    @ObservationIgnored private let openURL: (URL) -> Void
    @ObservationIgnored private var reports: [ExtensionIdentifier: ExtensionBackendReport] = [:]
    @ObservationIgnored private var expiryWork: DispatchWorkItem?

    /// `nil` arguments mean the app's real backend, this edition's preferences and its allow-list.
    /// `sessionGrace` is how long NotchWho stays wanted after its activity ends.
    /// `openURL` opens System Settings panes.
    init(backend: (any ExtensionHostBackend)? = nil,
         preferences: ExtensionPreferenceStore? = nil,
         descriptors: [ExtensionDescriptor]? = nil,
         clock: @escaping @Sendable () -> TimeInterval = { ExtensionHostClock.now() },
         sessionGrace: TimeInterval = 10,
         reveal: @escaping (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
         openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        let backend = backend ?? Self.makeBackend()
        let preferences = preferences ?? ExtensionPreferenceStore()
        let descriptors = descriptors ?? Self.approvedDescriptors
        self.backend = backend
        store = preferences
        self.clock = clock
        self.reveal = reveal
        self.openURL = openURL
        statuses = descriptors.map {
            ExtensionStatus(descriptor: $0, report: .notInstalled($0.id), preference: preferences.preference(for: $0.id))
        }
        let policies = Self.policies.filter { id, _ in descriptors.contains { $0.id == id } }
        coordinator = ExtensionActivityCoordinator(policies: policies, clock: clock)
        #if NOTCHWHO_EXTENSION
        notchWho = NotchWhoExtensionClient(coordinator: coordinator,
                                           channel: ExtensionChannel(id: NotchWhoExtension.identifier, backend: backend),
                                           grace: sessionGrace)
        #endif
        liveAudio = LiveAudioExtensionClient(channel: ExtensionChannel(id: BrowserLiveAudioExtension.identifier,
                                                                       backend: backend), clock: clock)
        coordinator.onChange = { [weak self] in self?.activitiesChanged() }
    }

    // MARK: Lifecycle

    func start() {
        guard !isStarted else { return }
        isStarted = true
        backend.onStatusChange = { [weak self] report in self?.apply(report) }
        backend.onEvent = { [weak self] id, event in self?.received(event, from: id) }
        backend.onDisconnect = { [weak self] id in self?.disconnected(id) }
        backend.onResume = { [weak self] id in self?.resumed(id) }
        backend.onCapturePresentationChanged = { [weak self] allowed in
            guard let self else { return }
            self.transportCaptureAllowed = allowed
            self.reconcileCapturePresentation()
        }
        // Preferences first, so nothing is started for an extension that is off.
        for status in statuses { backend.setPreference(status.lifecycle.preference, for: status.id) }
        backend.start(descriptors: statuses.map(\.descriptor))
        if !hostCaptureAllowed { backend.setCapturePresentationAllowed(false) }
    }

    /// Says goodbye to every companion. Called when Notchako quits or hands over.
    func stop() {
        guard isStarted else { return }
        isStarted = false
        backend.stop()
        backend.onStatusChange = nil
        backend.onEvent = nil
        backend.onDisconnect = nil
        backend.onResume = nil
        backend.onCapturePresentationChanged = nil
        for status in statuses { disconnected(status.id) }
        expiryWork?.cancel()
        expiryWork = nil
    }

    /// `stop`, then a short bounded wait so every companion hears the goodbye
    /// before Notchako quits.
    func stopAndWait() async {
        stop()
        await backend.waitUntilStopped(timeout: Self.quitWait)
    }

    /// Revocation reaches clients before the transport is suspended, so
    /// cancel/stop messages can leave and pending user commands are discarded.
    /// Opening the gate later does not re-arm a camera or recognition request.
    func setCapturePresentationAllowed(_ allowed: Bool) {
        guard hostCaptureAllowed != allowed else { return }
        hostCaptureAllowed = allowed
        if allowed {
            backend.setCapturePresentationAllowed(true)
            reconcileCapturePresentation()
        } else {
            reconcileCapturePresentation()
            backend.setCapturePresentationAllowed(false)
        }
    }

    private func reconcileCapturePresentation() {
        let allowed = hostCaptureAllowed && transportCaptureAllowed
        guard capturePresentationAllowed != allowed else { return }
        capturePresentationAllowed = allowed
        liveAudio.setCapturePresentationAllowed(allowed)
        #if NOTCHWHO_EXTENSION
        notchWho.setCapturePresentationAllowed(allowed)
        #endif
        if !allowed {
            for status in statuses { coordinator.removeAll(ownedBy: status.id) }
        }
        onCapturePresentationChange?(allowed)
    }

    func refresh() {
        guard isStarted else { return }
        backend.refresh()
    }

    // MARK: Per extension

    func status(of id: ExtensionIdentifier) -> ExtensionStatus? { statuses.first { $0.id == id } }

    /// Turning an extension on only means "Notchako may talk to this app". It
    /// never opens a permission prompt, the camera or audio capture.
    func setEnabled(_ enabled: Bool, for id: ExtensionIdentifier) {
        guard let index = statuses.firstIndex(where: { $0.id == id }) else { return }
        let preference: ExtensionLifecycle.Preference = enabled ? .enabled : .disabled
        store.set(preference, for: id)
        statuses[index].lifecycle.preference = preference
        if isStarted { backend.setPreference(preference, for: id) }
        if enabled {
            // Already connected (the user opened it by hand): start talking now.
            if reports[id]?.link == .connected { connected(id) }
        } else {
            // Turned off: nothing of it may stay on screen.
            disconnected(id)
        }
    }

    /// Shows the companion's own settings window. Only ever called after a click.
    func openSettings(for id: ExtensionIdentifier) {
        guard capturePresentationAllowed, status(of: id) != nil else { return }
        #if NOTCHWHO_EXTENSION
        // NotchWho stays wanted for a moment after this, like after a test.
        if id == NotchWhoExtension.identifier {
            notchWho.openSettings()
            return
        }
        #endif
        backend.noteUserAction(for: id)
        backend.open(id, settings: true)
    }

    /// The companion asks for the permission itself, in its own name, after this click.
    func requestPermission(_ permission: ExtensionPermission, for id: ExtensionIdentifier) {
        guard capturePresentationAllowed, let status = status(of: id), status.descriptor.permissions.contains(permission) else { return }
        #if NOTCHWHO_EXTENSION
        // NotchWho runs only on demand: the click makes it wanted for a moment,
        // so the request reaches it instead of opening its window.
        if id == NotchWhoExtension.identifier {
            notchWho.requestPermission(permission)
            return
        }
        #endif
        backend.noteUserAction(for: id)
        let sent = (try? ExtensionCommand(ExtensionLifecycleCommand(action: .requestPermission, permission: permission)))
            .map { backend.send($0, to: id, replaceable: false) } ?? false
        // Not connected: its window explains the permission and asks for it.
        if !sent { backend.open(id, settings: true) }
    }

    /// Opens the System Settings pane for a permission the user turned down
    /// before. Only ever called after a click.
    func openPrivacySettings(for permission: ExtensionPermission) {
        guard let url = ExtensionPermissionHint.privacySettingsURL(for: permission) else { return }
        openURL(url)
    }

    func revealInFinder(_ id: ExtensionIdentifier) {
        guard let location = status(of: id)?.location else { return }
        reveal(location)
    }

    // MARK: From the backend

    private func apply(_ report: ExtensionBackendReport) {
        guard let index = statuses.firstIndex(where: { $0.id == report.id }) else { return }
        let wasConnected = reports[report.id]?.link == .connected
        reports[report.id] = report
        let updated = ExtensionStatus(descriptor: statuses[index].descriptor, report: report,
                                      preference: statuses[index].lifecycle.preference)
        if updated != statuses[index] { statuses[index] = updated }
        if report.link == .connected && !wasConnected && updated.isEnabled { connected(report.id) }
        #if NOTCHWHO_EXTENSION
        if report.id == NotchWhoExtension.identifier, updated.isEnabled {
            notchWho.statusChanged(connected: report.link == .connected, permissions: report.permissions)
        }
        #endif
    }

    private func received(_ event: ExtensionEvent, from id: ExtensionIdentifier) {
        guard capturePresentationAllowed, status(of: id)?.isEnabled == true else { return }
        // A body that does not decode counts against the connection, which
        // ends after a few (architecture section 5.4).
        if event.carries(ExtensionActivityRequest.self) {
            guard let request = decode(event, as: ExtensionActivityRequest.self, from: id) else { return }
            #if NOTCHWHO_EXTENSION
            if id == NotchWhoExtension.identifier, !notchWho.acceptsRecognitionActivity(request.id) { return }
            #endif
            coordinator.begin(request, from: id)
        } else if event.carries(ExtensionActivityEnd.self) {
            guard let end = decode(event, as: ExtensionActivityEnd.self, from: id) else { return }
            coordinator.end(end.id, from: id)
        } else {
            // Each client only ever hears its own companion.
            switch id {
            #if NOTCHWHO_EXTENSION
            case NotchWhoExtension.identifier: notchWho.receive(event)
            #endif
            case BrowserLiveAudioExtension.identifier: liveAudio.receive(event)
            default: break
            }
        }
    }

    private func decode<P: ExtensionPayload>(_ event: ExtensionEvent, as type: P.Type,
                                             from id: ExtensionIdentifier) -> P? {
        do { return try event.decode(type) } catch {
            backend.reportSchemaFailure(for: id)
            return nil
        }
    }

    private func connected(_ id: ExtensionIdentifier) {
        switch id {
        #if NOTCHWHO_EXTENSION
        case NotchWhoExtension.identifier: notchWho.companionConnected()
        #endif
        case BrowserLiveAudioExtension.identifier: liveAudio.companionConnected()
        default: break
        }
    }

    /// After wake: the companion resumed, so each client repeats what it wants.
    private func resumed(_ id: ExtensionIdentifier) {
        guard status(of: id)?.isEnabled == true else { return }
        switch id {
        #if NOTCHWHO_EXTENSION
        case NotchWhoExtension.identifier: notchWho.companionResumed()
        #endif
        case BrowserLiveAudioExtension.identifier: liveAudio.companionResumed()
        default: break
        }
    }

    private func disconnected(_ id: ExtensionIdentifier) {
        if reports[id]?.link == .connected { reports[id]?.link = .idle }
        coordinator.removeAll(ownedBy: id)
        switch id {
        #if NOTCHWHO_EXTENSION
        case NotchWhoExtension.identifier: notchWho.companionDisconnected()
        #endif
        case BrowserLiveAudioExtension.identifier: liveAudio.companionDisconnected()
        default: break
        }
    }

    // MARK: Activities

    private func activitiesChanged() {
        let presented = coordinator.presented
        if presented != presentedActivity { presentedActivity = presented }
        // Live levels count only while Browser Live Audio holds its
        // visualization; when it ends, the bars go back to their idle motion.
        liveAudio.visualizationChanged(coordinator.activities.contains {
            $0.owner == BrowserLiveAudioExtension.identifier && $0.kind == .visualization
        })
        #if NOTCHWHO_EXTENSION
        notchWho.activitiesChanged()
        #endif
        scheduleExpiry()
    }

    /// One timer, and only while an activity can run out.
    private func scheduleExpiry() {
        expiryWork?.cancel()
        expiryWork = nil
        guard let next = coordinator.nextExpiry else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.expiryWork = nil
            self.coordinator.removeExpired()
            // Nothing expired yet (the clock is coarse): look again.
            if self.expiryWork == nil { self.scheduleExpiry() }
        }
        expiryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(next - clock(), 0.01), execute: work)
    }
}
