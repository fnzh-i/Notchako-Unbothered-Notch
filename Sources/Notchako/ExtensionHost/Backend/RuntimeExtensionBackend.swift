import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime

/// Everything the real backend needs from the outside world. Tests replace
/// each part with a fake; `live` is what the app uses.
struct ExtensionBackendEnvironment {
    /// What the hello says about this app.
    var host: ExtensionHostIdentity
    var validator: ExtensionSecurityValidator
    var locator: any ExtensionLocating
    var opener: any ExtensionAppOpening
    var workspace: any ExtensionWorkspaceWatching
    var connector: any ExtensionConnecting = ExtensionSocketConnector()
    /// Clock and time limits of every connection.
    var options = ExtensionConnectionOptions()
    var socketDirectory: @Sendable () throws -> URL
    /// Contract events each extension may send, on top of the kit's own.
    var eventTopics: @Sendable (ExtensionIdentifier) -> Set<String> = { _ in [] }
    /// Most commands kept for a companion that is still starting.
    var pendingLimit = 32

    /// False when this build cannot check any companion's signature: a release
    /// build without a team identity trusts nobody.
    var canVerify: Bool {
        validator.policy != .release || validator.ownTeamIdentifier != nil
    }

    @MainActor
    static func live(hostVersion: ExtensionVersion, hostBundleIdentifier: String,
                     eventTopics: @escaping @Sendable (ExtensionIdentifier) -> Set<String>) -> ExtensionBackendEnvironment {
        #if DEBUG
        // Debug builds of both sides accept unsigned peers of the same user
        // (architecture section 11). Release builds never compile this.
        let validator = ExtensionSecurityValidator(policy: .development())
        #else
        let validator = ExtensionSecurityValidator()
        #endif
        return ExtensionBackendEnvironment(
            host: ExtensionHostIdentity(bundleIdentifier: hostBundleIdentifier, version: hostVersion),
            validator: validator, locator: WorkspaceExtensionLocator(), opener: WorkspaceAppOpener(),
            workspace: WorkspaceWatcher(),
            socketDirectory: { try ExtensionSocketDirectory.resolve(teamIdentifier: validator.ownTeamIdentifier) },
            eventTopics: eventTopics)
    }
}

/// The real backend: finds approved companions with Launch Services, checks
/// their signatures, starts them only while they are needed and talks to them
/// through the kit's `ExtensionHostSession`.
///
/// With nothing installed or nothing turned on it starts no timer, opens no
/// socket and launches nothing. A session (and its event task) exists only
/// once a companion was needed or asked for.
@MainActor
final class RuntimeExtensionBackend: ExtensionHostBackend {
    var onStatusChange: ((ExtensionBackendReport) -> Void)?
    var onEvent: ((ExtensionIdentifier, ExtensionEvent) -> Void)?
    var onDisconnect: ((ExtensionIdentifier) -> Void)?
    var onResume: ((ExtensionIdentifier) -> Void)?
    var onCapturePresentationChanged: ((Bool) -> Void)?

    /// One approved extension.
    private final class Entry {
        let descriptor: ExtensionDescriptor
        var session: ExtensionHostSession?
        var events: Task<Void, Never>?
        /// The connection commands go to, once its `connected` event was handled.
        var connection: ExtensionHostConnection?
        /// The session stream showed `connected` and not yet `disconnected`. A
        /// new connection is only asked for after the old one's end was handled,
        /// so the stream never mixes two connections.
        var streamLive = false
        var attempt: Task<Void, Never>?
        var closing: Task<Void, Never>?
        var discovery: Task<Void, Never>?
        var discoverAgain = false
        /// Commands for a companion that is still starting, in order.
        var pending: [(command: ExtensionCommand, replaceable: Bool)] = []
        /// The user quit it: never start it again until the user acts.
        var quitByUser = false
        /// The last start failed: wait for a click, a refresh or a change.
        var blocked = false
        /// The user opened it by hand while it is turned on but not needed:
        /// connect once to read its status, then say goodbye.
        var peek = false
        var isRunning = false
        /// What the host was last told, and whether it thinks it is connected.
        var reported: ExtensionBackendReport?
        var hostSawConnection = false

        init(descriptor: ExtensionDescriptor) { self.descriptor = descriptor }
        var id: ExtensionIdentifier { descriptor.id }
    }

    private let environment: ExtensionBackendEnvironment
    private var preferences: [ExtensionIdentifier: ExtensionLifecycle.Preference] = [:]
    private var needs: [ExtensionIdentifier: Bool] = [:]
    private var entries: [ExtensionIdentifier: Entry] = [:]
    private var order: [ExtensionIdentifier] = []
    private var registry: ExtensionRegistry?
    private var registryChanges: Task<Void, Never>?
    private var stopping: Task<Void, Never>?
    private(set) var isStarted = false
    private(set) var isAsleep = false
    private var presentationAllowed = true
    private var privacyEpoch: UInt64 = 0
    private var transportAllowed: Bool { presentationAllowed && !isAsleep }

    init(environment: ExtensionBackendEnvironment) {
        self.environment = environment
    }

    // MARK: ExtensionHostBackend

    func start(descriptors: [ExtensionDescriptor]) {
        guard !isStarted else { return }
        isStarted = true
        isAsleep = false
        privacyEpoch &+= 1
        let registry = ExtensionRegistry(descriptors: descriptors)
        self.registry = registry
        order = registry.descriptors.map(\.id)
        entries = Dictionary(uniqueKeysWithValues: registry.descriptors.map { ($0.id, Entry(descriptor: $0)) })
        for id in order { registry.setPreference(id, preferences[id] ?? .undecided) }
        registryChanges = Task { [weak self] in
            for await _ in registry.changes() {
                guard let self, self.isStarted else { return }
                for id in self.order { self.report(id) }
            }
        }
        environment.workspace.startWatching { [weak self] event in self?.workspaceChanged(event) }
        for id in order { discover(id) }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        privacyEpoch &+= 1
        needs.removeAll()
        environment.workspace.stopWatching()
        registryChanges?.cancel()
        registryChanges = nil
        var sessions: [ExtensionHostSession] = []
        var tasks: [Task<Void, Never>] = []
        var priorClosings: [Task<Void, Never>] = []
        for entry in entries.values {
            entry.discovery?.cancel()
            entry.pending = []
            entry.connection = nil
            if let session = entry.session { sessions.append(session) }
            if let events = entry.events { tasks.append(events) }
            if let closing = entry.closing { priorClosings.append(closing) }
        }
        entries = [:]
        order = []
        registry = nil
        guard !sessions.isEmpty || !priorClosings.isEmpty else { return }
        // Goodbye to every companion so none is left running. An attempt still
        // starting one says goodbye itself when it finishes (see `connect`).
        stopping = Task {
            await withTaskGroup(of: Void.self) { group in
                for session in sessions { group.addTask { await session.disconnect(.hostQuit) } }
                for closing in priorClosings { group.addTask { await closing.value } }
            }
            tasks.forEach { $0.cancel() }
        }
    }

    func waitUntilStopped(timeout: TimeInterval) async {
        guard let stopping else { return }
        let clock = environment.options.clock
        // Whichever comes first: every goodbye written, or the time limit.
        let (done, signal) = AsyncStream<Void>.makeStream()
        let timer = Task {
            try? await clock.sleep(for: timeout)
            signal.yield()
        }
        let goodbyes = Task {
            await stopping.value
            signal.yield()
        }
        for await _ in done { break }
        timer.cancel()
        goodbyes.cancel()
        if self.stopping == stopping { self.stopping = nil }
    }

    /// Revoke the current transport generation, not just the UI. The SDK
    /// cannot recall commands already written; send suspend to the old peer,
    /// retire the session, and refuse all subsequent old inbound/queued work.
    func setCapturePresentationAllowed(_ allowed: Bool) {
        let wasAllowed = transportAllowed
        presentationAllowed = allowed
        if wasAllowed && !transportAllowed { revokePresentation() }
        // Opening the gate must not restore old capture wishes. A fresh
        // authoritative client setNeeded request is required.
    }

    private func revokePresentation(sendSuspend: Bool = true) {
        privacyEpoch &+= 1
        needs.removeAll()
        let suspend = sendSuspend ? (try? ExtensionCommand(ExtensionLifecycleCommand(action: .suspend))) : nil
        for id in order {
            guard let entry = entries[id] else { continue }
            entry.pending.removeAll()
            entry.peek = false
            if let suspend, let connection = entry.connection { try? connection.send(suspend) }
            let session = entry.session
            let previous = entry.closing
            let attempt = entry.attempt
            entry.events?.cancel()
            entry.events = nil
            entry.attempt = nil
            entry.session = nil
            entry.connection = nil
            entry.streamLive = false
            if entry.hostSawConnection {
                entry.hostSawConnection = false
                entry.reported = nil
                onDisconnect?(id)
            }
            if let session {
                entry.closing = Task {
                    await previous?.value
                    await session.disconnect(.idle)
                    // A handshake that completed after revocation is retired
                    // too. Wait before a new generation can connect.
                    await attempt?.value
                    await session.disconnect(.idle)
                }
            }
            registry?.setLink(id, .idle)
            report(id)
        }
    }

    func refresh() {
        guard isStarted else { return }
        for id in order {
            guard let entry = entries[id] else { continue }
            entry.blocked = false
            if entry.attempt == nil, entry.connection == nil, registry?.record(for: id)?.lifecycle.hasFailure == true {
                registry?.clearFailure(id)
            }
            discover(id)
        }
    }

    func setPreference(_ preference: ExtensionLifecycle.Preference, for id: ExtensionIdentifier) {
        let old = preferences[id]
        preferences[id] = preference
        guard isStarted, let entry = entries[id] else { return }
        registry?.setPreference(id, preference)
        if old != preference {
            // The toggle is the user acting.
            entry.quitByUser = false
            entry.blocked = false
        }
        if preference != .enabled { entry.pending = [] }
        evaluate(id)
        report(id)
    }

    func setNeeded(_ needed: Bool, for id: ExtensionIdentifier) {
        let needed = needed && transportAllowed
        guard needs[id, default: false] != needed else { return }
        needs[id] = needed
        guard isStarted, let entry = entries[id] else { return }
        if !needed { entry.pending = [] }
        evaluate(id)
    }

    func noteUserAction(for id: ExtensionIdentifier) {
        guard isStarted, transportAllowed, let entry = entries[id] else { return }
        let changed = entry.quitByUser || entry.blocked
        entry.quitByUser = false
        entry.blocked = false
        if changed {
            evaluate(id)
            report(id)
        }
    }

    @discardableResult
    func send(_ command: ExtensionCommand, to id: ExtensionIdentifier, replaceable: Bool) -> Bool {
        guard isStarted, transportAllowed, environment.canVerify, let entry = entries[id], preferences[id] == .enabled else { return false }
        if let connection = entry.connection, connection.currentEnd == nil {
            do {
                try connection.send(command, replaceable: replaceable)
                return true
            } catch {
                return false
            }
        }
        // Starting, or about to start: keep it for the new connection.
        guard entry.attempt != nil || (wants(id) && !entry.blocked) else { return false }
        if replaceable, let index = entry.pending.lastIndex(where: { $0.replaceable && $0.command.topic == command.topic }) {
            entry.pending[index].command = command
        } else {
            entry.pending.append((command, replaceable))
            if entry.pending.count > environment.pendingLimit { entry.pending.removeFirst() }
        }
        return true
    }

    @discardableResult
    func sendConnected(_ command: ExtensionCommand, to id: ExtensionIdentifier) -> Bool {
        guard isStarted, transportAllowed, environment.canVerify, preferences[id] == .enabled,
              let entry = entries[id], entry.streamLive, let connection = entry.connection,
              connection.currentEnd == nil else { return false }
        do {
            try connection.send(command, replaceable: false)
            return true
        } catch { return false }
    }

    func open(_ id: ExtensionIdentifier, settings: Bool) {
        guard isStarted, transportAllowed, environment.canVerify, let entry = entries[id] else { return }
        noteUserAction(for: id)
        if settings, let connection = entry.connection, connection.currentEnd == nil,
           let command = try? ExtensionCommand(ExtensionLifecycleCommand(action: .openSettings)),
           (try? connection.send(command)) != nil {
            return
        }
        // Not connected: open the app itself, but only after its signature on disk passed.
        let descriptor = entry.descriptor
        let discovery = makeDiscovery()
        let opener = environment.opener
        let epoch = privacyEpoch
        let url = settings ? URL(string: "\(descriptor.urlScheme)://\(NotchakoHost.settingsLaunchHost)") : nil
        Task { [weak self] in
            let result = await Self.run(discovery, descriptor)
            guard let self, self.isStarted, self.transportAllowed, self.privacyEpoch == epoch else { return }
            switch result {
            case .success(let found):
                try? await opener.open(url, withApplicationAt: found.location, activates: true)
            case .failure(let error):
                self.registry?.applyDiscovery(id, .failure(error))
            }
        }
    }

    func reportSchemaFailure(for id: ExtensionIdentifier) {
        // Events reach the host only from the live connection, so the failure
        // is counted against that one.
        guard let connection = entries[id]?.connection, connection.currentEnd == nil else { return }
        connection.reportSchemaFailure()
    }

    // MARK: Discovery

    private func makeDiscovery() -> ExtensionDiscovery {
        ExtensionDiscovery(locator: environment.locator, validator: environment.validator,
                           hostVersion: environment.host.version)
    }

    /// The signature check reads the whole bundle, so it runs off the main thread.
    private nonisolated static func run(_ discovery: ExtensionDiscovery,
                                        _ descriptor: ExtensionDescriptor) async -> Result<ExtensionDiscoveryRecord, ExtensionError> {
        await Task.detached {
            do { return .success(try await discovery.discover(descriptor)) } catch {
                return .failure((error as? ExtensionError) ?? .unavailable("The extension could not be checked."))
            }
        }.value
    }

    /// Looks for one approved app and records what was found. Runs at start, on
    /// refresh and when an app with that identifier launches or quits.
    private func discover(_ id: ExtensionIdentifier) {
        guard let entry = entries[id], let registry else { return }
        guard entry.discovery == nil else {
            entry.discoverAgain = true
            return
        }
        let descriptor = entry.descriptor
        let locator = environment.locator
        let canVerify = environment.canVerify
        let discovery = makeDiscovery()
        entry.isRunning = environment.workspace.isRunning(bundleIdentifier: descriptor.bundleIdentifier)
        entry.discovery = Task { [weak self] in
            if !canVerify {
                // Nothing can be trusted, so nothing is checked or started.
                let location = await locator.applicationURL(forBundleIdentifier: descriptor.bundleIdentifier)
                registry.setUntrusted(id, .hostUnsigned, location: location)
            } else {
                let result = await Self.run(discovery, descriptor)
                if case .failure(.invalidManifest) = result {
                    // Signed and trusted, but its manifest is broken: show it as installed with an error.
                    let location = await locator.applicationURL(forBundleIdentifier: descriptor.bundleIdentifier)
                    registry.update(id) { record in
                        record.lifecycle.installation = .present
                        if let location { record.location = location }
                    }
                }
                registry.applyDiscovery(id, result)
            }
            guard let self, self.entries[id] === entry else { return }
            entry.discovery = nil
            if entry.discoverAgain {
                entry.discoverAgain = false
                self.discover(id)
                return
            }
            self.report(id)
            // Removed or no longer trusted while connected: let it go.
            if let record = registry.record(for: id), record.lifecycle.installation != .present, entry.connection != nil {
                self.release(id)
            }
            self.evaluate(id)
        }
    }

    // MARK: Need

    /// Notchako wants this companion connected now.
    private func wants(_ id: ExtensionIdentifier) -> Bool {
        guard let entry = entries[id], let record = registry?.record(for: id) else { return false }
        return transportAllowed && preferences[id] == .enabled && needs[id] == true && !entry.quitByUser
            && record.lifecycle.installation == .present && record.lifecycle.compatibility.isCompatible
    }

    /// Opened by hand and not needed: worth one connection to read its status.
    /// Never a reason to launch it or to stay connected.
    private func wantsPeek(_ id: ExtensionIdentifier) -> Bool {
        guard let entry = entries[id], entry.peek, let record = registry?.record(for: id) else { return false }
        return transportAllowed && preferences[id] == .enabled && !entry.quitByUser
            && record.lifecycle.installation == .present && record.lifecycle.compatibility.isCompatible
    }

    /// Asked by the session before each reconnect after a lost connection.
    private func stillWanted(_ id: ExtensionIdentifier) -> Bool {
        isStarted && transportAllowed && wants(id)
    }

    private func wants(_ id: ExtensionIdentifier, epoch: UInt64) -> Bool {
        isStarted && privacyEpoch == epoch && wants(id)
    }

    /// Starts or lets go of one companion to match what is wanted.
    private func evaluate(_ id: ExtensionIdentifier) {
        guard isStarted, environment.canVerify, transportAllowed, let entry = entries[id] else { return }
        if wants(id) || wantsPeek(id) {
            if entry.connection == nil, entry.attempt == nil, !entry.streamLive, !entry.blocked { connect(id) }
        } else if entry.connection != nil {
            release(id)
        }
    }

    private func connect(_ id: ExtensionIdentifier) {
        guard transportAllowed, let entry = entries[id] else { return }
        let epoch = privacyEpoch
        let session = entry.session ?? makeSession(for: entry)
        let closing = entry.closing
        entry.attempt = Task { [weak self] in
            await closing?.value
            guard let self, self.isStarted, self.transportAllowed, self.privacyEpoch == epoch,
                  self.entries[id] === entry, entry.session === session else { return }
            let failed: Bool
            do {
                try await session.ensureConnected()
                failed = false
            } catch {
                failed = true
            }
            guard self.isStarted, self.transportAllowed, self.privacyEpoch == epoch,
                  self.entries[id] === entry, entry.session === session else {
                // Notchako stopped or presentation was revoked while starting.
                if !failed { await session.disconnect(self.isStarted ? .idle : .hostQuit) }
                return
            }
            entry.attempt = nil
            let onlyPeek = entry.peek && !self.wants(id)
            entry.peek = false
            if failed && onlyPeek {
                // A look the user did not ask for: no error on the page and no hold.
                self.registry?.clearFailure(id)
            } else if failed {
                entry.blocked = true
                entry.pending = []
            }
            self.report(id)
        }
    }

    private func makeSession(for entry: Entry) -> ExtensionHostSession {
        let id = entry.id
        let epoch = privacyEpoch
        let session = ExtensionHostSession(
            descriptor: entry.descriptor, host: environment.host, registry: registry ?? ExtensionRegistry(descriptors: []),
            locator: environment.locator,
            launcher: PeekAwareLauncher(base: WorkspaceExtensionLauncher(opener: environment.opener),
                                        mayLaunch: { [weak self] in await self?.wants(id, epoch: epoch) ?? false }),
            validator: environment.validator, socketDirectory: environment.socketDirectory,
            acceptedEventTopics: ExtensionKitTopics.events.union(environment.eventTopics(id)),
            options: environment.options, connector: environment.connector,
            isNeeded: { [weak self] in await self?.wants(id, epoch: epoch) ?? false })
        entry.session = session
        entry.events = Task { [weak self] in
            for await item in session.events {
                guard let self, self.privacyEpoch == epoch,
                      self.entries[id]?.session === session, self.transportAllowed else { return }
                await self.handle(item, from: id, session: session, epoch: epoch)
            }
        }
        return session
    }

    /// Lets go of a connected companion: `shutdown` and goodbye `disabled` when
    /// the user turned it off, goodbye `idle` when nothing needs it any more.
    private func release(_ id: ExtensionIdentifier) {
        guard let entry = entries[id], let session = entry.session, let connection = entry.connection else { return }
        entry.connection = nil
        entry.pending = []
        let reason: ExtensionGoodbye.Reason = preferences[id] == .disabled ? .disabled : .idle
        if reason == .disabled, let shutdown = try? ExtensionCommand(ExtensionLifecycleCommand(action: .shutdown)) {
            try? connection.send(shutdown)
        }
        let previous = entry.closing
        entry.closing = Task {
            await previous?.value
            await session.disconnect(reason)
        }
    }

    // MARK: Session events

    private func handle(_ item: ExtensionSessionEvent, from id: ExtensionIdentifier,
                        session: ExtensionHostSession, epoch: UInt64) async {
        guard isStarted, transportAllowed, privacyEpoch == epoch,
              let entry = entries[id], entry.session === session else { return }
        switch item {
        case .connected:
            entry.streamLive = true
            // The welcome carried the status; a look ends here.
            entry.peek = false
            let live = await session.currentConnection
            guard isStarted, transportAllowed, privacyEpoch == epoch,
                  entries[id] === entry, entry.session === session else { return }
            entry.connection = live
            report(id)
            guard wants(id) else {
                release(id)
                return
            }
            let queued = entry.pending
            entry.pending = []
            for (command, replaceable) in queued { try? live?.send(command, replaceable: replaceable) }
        case .event(let event):
            // Status reports already updated the registry; the host never sees them raw.
            guard event.topic != ExtensionStatusReport.topic,
                  entry.connection?.currentEnd == nil, entry.connection != nil else { return }
            onEvent?(id, event)
        case .disconnected(let end):
            entry.streamLive = false
            if entry.connection?.currentEnd != nil { entry.connection = nil }
            entry.pending = []
            if case .goodbye(.shutdown, fromPeer: true) = end { entry.quitByUser = true }
            if entry.hostSawConnection {
                entry.hostSawConnection = false
                entry.reported = nil
                onDisconnect?(id)
            }
            report(id)
            // A lost connection is retried by the session itself, with backoff.
            if case .goodbye = end { evaluate(id) }
        }
    }

    // MARK: Workspace

    private func workspaceChanged(_ event: ExtensionWorkspaceEvent) {
        guard isStarted else { return }
        switch event {
        case .launched(let bundleIdentifier), .terminated(let bundleIdentifier):
            guard let entry = entries.values.first(where: { $0.descriptor.bundleIdentifier == bundleIdentifier }) else { return }
            if case .launched = event {
                // Started by hand: the user acted. When Notchako does not need
                // it, one short look keeps the Extensions page current.
                entry.quitByUser = false
                entry.blocked = false
                entry.peek = transportAllowed && preferences[entry.id] == .enabled && !wants(entry.id)
            } else {
                entry.peek = false
            }
            discover(entry.id)
        case .willSleep:
            guard !isAsleep else { return }
            let wasAllowed = transportAllowed
            // The native peer must hear suspend even if a host client then
            // removes its last need and starts graceful teardown.
            if wasAllowed, let suspend = try? ExtensionCommand(ExtensionLifecycleCommand(action: .suspend)) {
                for entry in entries.values { try? entry.connection?.send(suspend) }
            }
            let epoch = privacyEpoch
            onCapturePresentationChanged?(false)
            isAsleep = true
            if wasAllowed && privacyEpoch == epoch { revokePresentation(sendSuspend: false) }
        case .didWake:
            guard isAsleep else { return }
            isAsleep = false
            onCapturePresentationChanged?(true)
            // Never restore needs or replay old commands automatically.
            // The host may recompute a newly authorized capture intent.

        }
    }

    // MARK: Reports

    /// Tells the host the current facts of one extension, read fresh from the
    /// registry so a late change notification can never show an older state.
    private func report(_ id: ExtensionIdentifier) {
        guard isStarted, let entry = entries[id], let record = registry?.record(for: id) else { return }
        var report = ExtensionBackendReport(id: id)
        report.installation = record.lifecycle.installation
        report.compatibility = record.lifecycle.compatibility
        if transportAllowed && entry.session != nil {
            // A retired session may update the shared registry while the
            // new session is waiting for its goodbye; don't signal connected
            // until the new session's own stream supplied its connection.
            report.link = record.lifecycle.link == .connected && entry.connection == nil ? .connecting : record.lifecycle.link
            report.reported = entry.connection == nil ? nil : record.lifecycle.report
        } else {
            report.link = .idle
            report.reported = nil
        }
        report.hasFailure = record.lifecycle.hasFailure
        report.installedVersion = record.manifest?.version
        report.summary = record.manifest?.summary
        report.location = record.location
        report.isRunning = entry.isRunning || report.link == .connected
        report.permissions = record.permissions
        report.detail = record.status?.message
        report.statusDetail = record.status?.detail
        report.lastError = record.lastError
        report.quitByUser = entry.quitByUser
        if report.link != .connected, entry.hostSawConnection {
            // The end is announced before the state that follows it.
            entry.hostSawConnection = false
            entry.reported = nil
            onDisconnect?(id)
        }
        if report.link == .connected { entry.hostSawConnection = true }
        guard report != entry.reported else { return }
        entry.reported = report
        onStatusChange?(report)
    }
}

/// Starts a companion for its session, except when Notchako only wants a look
/// at an app the user opened by hand. That app is already running, so the
/// session just waits for it to listen; a background start would reach the
/// user's own copy as a second request.
private struct PeekAwareLauncher: ExtensionLaunching {
    let base: WorkspaceExtensionLauncher
    let mayLaunch: @Sendable () async -> Bool

    func launchApplication(at url: URL, backgroundURL: URL) async throws {
        guard await mayLaunch() else { return }
        try await base.launchApplication(at: url, backgroundURL: backgroundURL)
    }
}
