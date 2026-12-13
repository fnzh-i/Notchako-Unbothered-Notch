#if EXTENSION_HOST
import Darwin
import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
@testable import Notchako

// Fakes for the real backend. Nothing here opens an app, asks Security.framework
// about a real signature, or touches the shared App Group folder.

let testTeam = "ABCDE12345"

/// A value several tasks share.
final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }
}

/// Signatures as if Notchako and every companion were signed by `testTeam`,
/// except bundles listed in `unsigned`.
struct FakeInspector: ExtensionCodeInspecting {
    var ownTeam: String? = testTeam
    var unsigned: Box<Set<URL>> = Box([])
    /// Whatever answers on a socket is unsigned: another app in the companion's place.
    var untrustedPeers = Box(false)

    static func signed(_ pin: ExtensionCodePin?, userID: uid_t? = geteuid()) -> ExtensionCodeIdentity {
        ExtensionCodeIdentity(bundleIdentifier: pin?.identifiers.sorted().first, teamIdentifier: pin?.team,
                              signature: .certificate, satisfiesPinnedRequirement: pin != nil, userID: userID)
    }

    func identity(ofPeer peer: ExtensionPeerCredentials, pin: ExtensionCodePin?) throws -> ExtensionCodeIdentity {
        if untrustedPeers.value {
            return ExtensionCodeIdentity(bundleIdentifier: nil, teamIdentifier: nil, signature: .unsigned,
                                         satisfiesPinnedRequirement: false, userID: peer.userID)
        }
        return Self.signed(pin, userID: peer.userID)
    }

    func identity(ofBundleAt url: URL, pin: ExtensionCodePin?) throws -> ExtensionCodeIdentity {
        if unsigned.value.contains(url) {
            return ExtensionCodeIdentity(bundleIdentifier: nil, teamIdentifier: nil, signature: .unsigned,
                                         satisfiesPinnedRequirement: false)
        }
        return Self.signed(pin, userID: nil)
    }

    func identityOfCurrentProcess() throws -> ExtensionCodeIdentity {
        guard let ownTeam else {
            return ExtensionCodeIdentity(bundleIdentifier: "dev.fnsh.notchako", teamIdentifier: nil, signature: .adHoc,
                                         satisfiesPinnedRequirement: false)
        }
        return ExtensionCodeIdentity(bundleIdentifier: "dev.fnsh.notchako", teamIdentifier: ownTeam,
                                     signature: .certificate, satisfiesPinnedRequirement: false)
    }
}

/// Answers Launch Services questions from a table, and counts them.
final class FakeLocator: ExtensionLocating, @unchecked Sendable {
    let apps = Box<[String: URL]>([:])
    let asked = Box<[String]>([])
    func applicationURL(forBundleIdentifier bundleIdentifier: String) async -> URL? {
        asked.mutate { $0.append(bundleIdentifier) }
        return apps.value[bundleIdentifier]
    }
}

/// Records every app Notchako opens. `onOpen` plays macOS starting the app.
final class FakeOpener: ExtensionAppOpening, @unchecked Sendable {
    struct Call: Equatable {
        var url: URL?
        var application: URL
        var activates: Bool
    }
    let calls = Box<[Call]>([])
    let onOpen = Box<(@Sendable (Call) async throws -> Void)?>(nil)

    func open(_ url: URL?, withApplicationAt application: URL, activates: Bool) async throws {
        let call = Call(url: url, application: application, activates: activates)
        calls.mutate { $0.append(call) }
        try await onOpen.value?(call)
    }

    var backgroundLaunches: Int { calls.value.filter { $0.url?.host == NotchakoHost.backgroundLaunchHost }.count }
}

/// NSWorkspace notifications, sent by the test.
@MainActor
final class FakeWorkspace: ExtensionWorkspaceWatching {
    private var handler: (@MainActor (ExtensionWorkspaceEvent) -> Void)?
    var running: Set<String> = []
    private(set) var watching = false

    func startWatching(_ handler: @escaping @MainActor (ExtensionWorkspaceEvent) -> Void) {
        self.handler = handler
        watching = true
    }
    func stopWatching() {
        handler = nil
        watching = false
    }
    func isRunning(bundleIdentifier: String) -> Bool { running.contains(bundleIdentifier) }
    func send(_ event: ExtensionWorkspaceEvent) { handler?(event) }
}

/// Monotonic time that moves only when something sleeps. Short sleeps (the
/// launch retry) return almost at once and move time on; long ones (keepalive,
/// reconnect backoff, the goodbye deadline) wait until they are cancelled.
/// Every use is counted, so a test can prove nothing asked for time at all.
final class CountingClock: ExtensionClock, @unchecked Sendable {
    let reads = Box(0)
    let sleeps = Box<[TimeInterval]>([])
    private let current = Box<TimeInterval>(1_000)
    let shortSleep: TimeInterval

    init(shortSleep: TimeInterval = 0.3) { self.shortSleep = shortSleep }

    var now: TimeInterval {
        reads.mutate { $0 += 1 }
        return current.value
    }

    func sleep(for seconds: TimeInterval) async throws {
        sleeps.mutate { $0.append(seconds) }
        if seconds <= shortSleep {
            try await Task.sleep(nanoseconds: 3_000_000)
            current.mutate { $0 += seconds }
        } else {
            while true { try await Task.sleep(nanoseconds: 50_000_000) }
        }
    }

    var used: Bool { reads.value > 0 || !sleeps.value.isEmpty }
}

/// Counts socket connections and hands them to whatever plays the companion.
final class FakeConnector: ExtensionConnecting, @unchecked Sendable {
    let attempts = Box(0)
    let handler = Box<(@Sendable (String) throws -> any ExtensionTransport)?>(nil)

    func connect(directory: URL, socketName: String) throws -> any ExtensionTransport {
        attempts.mutate { $0 += 1 }
        guard let handler = handler.value else { throw ExtensionSocketError.nothingListening }
        return try handler(socketName)
    }
}

// MARK: - Companions

/// A fresh private folder with a short path, so socket paths fit `sun_path`.
func shortTemporaryDirectory() throws -> URL {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("nkh.XXXXXX").path
    var template = Array(base.utf8CString)
    guard let made = mkdtemp(&template) else { throw ExtensionSocketError.system(call: "mkdtemp", code: errno) }
    return URL(fileURLWithPath: String(cString: made), isDirectory: true)
}

func removeDirectory(_ url: URL) {
    try? FileManager.default.removeItem(at: url)
}

/// Writes an app bundle that holds only a manifest, which is all discovery reads.
func makeFakeBundle(in folder: URL, name: String, manifest: ExtensionManifest) throws -> URL {
    let app = folder.appendingPathComponent("Applications/\(name).app", isDirectory: true)
    let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    try JSONEncoder().encode(manifest).write(to: resources.appendingPathComponent(ExtensionManifest.fileName))
    return app
}

func testManifest(for descriptor: ExtensionDescriptor, version: ExtensionVersion = ExtensionVersion(1, 0, 0),
              apiVersion: Int = 1, minimumHostVersion: ExtensionVersion? = nil) -> ExtensionManifest {
    ExtensionManifest(id: descriptor.id, name: descriptor.displayName, version: version, apiVersion: apiVersion,
                      publisher: "fnsh", capabilities: Array(descriptor.capabilities).sorted { $0.rawValue < $1.rawValue },
                      permissions: Array(descriptor.permissions).sorted { $0.rawValue < $1.rawValue },
                      experimental: descriptor.isExperimental, minimumHostVersion: minimumHostVersion)
}

/// One companion app, played inside the test process by the kit's own
/// `ExtensionCompanionServer`. Each "launch" is a fresh server, like a new
/// process. Over a real Unix socket when `socketDirectory` is set, otherwise
/// over the kit's in-memory transport.
final class FakeCompanion: @unchecked Sendable {
    let descriptor: ExtensionDescriptor
    let bundle: URL
    let manifest: ExtensionManifest
    let socketDirectory: URL?
    let validator = ExtensionSecurityValidator(policy: .release, inspector: FakeInspector())
    let status: Box<ExtensionStatusReport>
    let commandTopics: Set<String>

    /// Every command any of its servers received, in order.
    let commands = Box<[ExtensionCommand]>([])
    /// How each host connection ended, as the companion saw it.
    let hostGone = Box<[ExtensionConnectionEnd]>([])
    let launches = Box(0)
    private let server = Box<ExtensionCompanionServer?>(nil)
    private let alive = Box(false)
    /// When set, each connection is handed to this script instead of a server,
    /// to play a companion that breaks the rules.
    let rawScript = Box<(@Sendable (any ExtensionTransport) async -> Void)?>(nil)
    private let listener = Box<ExtensionSocketListener?>(nil)
    private let transports = Box<[any ExtensionTransport]>([])
    /// The manifest its server sends in the welcome; normally the bundle's.
    let welcomeManifest: Box<ExtensionManifest>

    init(descriptor: ExtensionDescriptor, folder: URL, socketDirectory: URL? = nil,
         manifest: ExtensionManifest? = nil, status: ExtensionStatusReport = ExtensionStatusReport(state: .ready),
         commandTopics: Set<String> = []) throws {
        self.descriptor = descriptor
        let manifest = manifest ?? testManifest(for: descriptor)
        self.manifest = manifest
        welcomeManifest = Box(manifest)
        bundle = try makeFakeBundle(in: folder, name: descriptor.socketName, manifest: manifest)
        self.socketDirectory = socketDirectory
        self.status = Box(status)
        self.commandTopics = ExtensionKitTopics.commands.union(commandTopics)
    }

    var isRunning: Bool { alive.value }
    var current: ExtensionCompanionServer? { server.value }

    /// Starts a new "process": a fresh server, listening.
    func launch() throws {
        launches.mutate { $0 += 1 }
        alive.value = true
        if let script = rawScript.value {
            guard let socketDirectory else { return }
            try ExtensionSocketDirectory.prepare(socketDirectory)
            let listener = try ExtensionSocketListener(directory: socketDirectory, socketName: descriptor.socketName)
            self.listener.value = listener
            listener.start { [transports] transport in
                transports.mutate { $0.append(transport) }
                Task { await script(transport) }
            }
            return
        }
        let fresh = ExtensionCompanionServer(
            manifest: welcomeManifest.value, socketName: descriptor.socketName,
            directory: socketDirectory ?? FileManager.default.temporaryDirectory, validator: validator,
            status: status.value, acceptedCommandTopics: commandTopics,
            onHostGone: { [hostGone] end in hostGone.mutate { $0.append(end) } })
        server.value = fresh
        let commands = commands
        Task { for await command in fresh.commands { commands.mutate { $0.append(command) } } }
        if let socketDirectory {
            try ExtensionSocketDirectory.prepare(socketDirectory)
            let listener = try ExtensionSocketListener(directory: socketDirectory, socketName: descriptor.socketName)
            self.listener.value = listener
            listener.start { [transports] transport in
                transports.mutate { $0.append(transport) }
                fresh.accept(transport)
            }
        }
    }

    /// The host's side of a new in-memory connection.
    func connectInMemory() throws -> any ExtensionTransport {
        guard alive.value, let server = server.value else { throw ExtensionSocketError.nothingListening }
        let (host, companion) = ExtensionInMemoryTransport.pair()
        transports.mutate { $0.append(companion) }
        server.accept(companion)
        return host
    }

    /// The process dies: every connection drops without a goodbye.
    func crash() {
        listener.value?.close()
        listener.value = nil
        transports.value.forEach { $0.close() }
        transports.value = []
        server.value = nil
        alive.value = false
    }

    /// The user quits the companion from its own menu.
    func quitByUser() async {
        listener.value?.close()
        listener.value = nil
        await server.value?.stop(.shutdown)
        server.value = nil
        alive.value = false
    }

    func send<P: ExtensionPayload>(_ payload: P, replaceable: Bool = false) throws {
        guard let server = server.value else { throw ExtensionError.disconnected }
        try server.send(ExtensionEvent(payload), replaceable: replaceable)
    }

    func received<P: ExtensionPayload>(_ type: P.Type) -> [P] {
        commands.value.filter { $0.carries(type) }.compactMap { try? $0.decode(type) }
    }

    var lifecycleActions: [ExtensionLifecycleCommand.Action] {
        received(ExtensionLifecycleCommand.self).map(\.action)
    }
}

/// Speaks frames by hand, to play a companion that breaks the rules.
final class RawPeer: @unchecked Sendable {
    let transport: any ExtensionTransport
    private var buffer = Data()
    private var sequence: UInt64 = 0

    init(_ transport: any ExtensionTransport) { self.transport = transport }

    func read() async throws -> ExtensionFrame {
        while true {
            if let frame = try ExtensionFrameCodec.decode(from: &buffer) { return frame }
            let chunk = try await transport.receive(upTo: 64 * 1024)
            guard !chunk.isEmpty else { throw ExtensionError.disconnected }
            buffer.append(chunk)
        }
    }

    func send(_ kind: ExtensionFrame.Kind, session: UUID, topic: String, payload: Data) async throws {
        sequence += 1
        let frame = ExtensionFrame(kind: kind, session: session, sequence: sequence, topic: topic, payload: payload)
        try await transport.send(try ExtensionFrameCodec.encode(frame))
    }

    func send<P: ExtensionPayload>(event payload: P, session: UUID) async throws {
        try await send(.event, session: session, topic: P.topic, payload: try ExtensionJSON.encode(payload))
    }

    /// Reads the host's hello and answers with a welcome. Returns the new session.
    func welcome(manifest: ExtensionManifest) async throws -> UUID {
        let hello = try await read()
        guard hello.kind == .hello else { throw ExtensionError.protocolViolation("Expected a hello.") }
        let session = UUID()
        let welcome = ExtensionWelcome(session: session, wireVersion: 1, manifest: manifest,
                                       status: ExtensionStatusReport(state: .ready))
        try await send(.welcome, session: session, topic: ExtensionWelcome.topic, payload: try ExtensionJSON.encode(welcome))
        return session
    }

    /// Reads until the host closes the connection.
    func drain() async {
        while (try? await read()) != nil {}
    }
}

// MARK: - Harness

/// A host with the real backend, fake hardware and fake companions.
@MainActor
final class BackendHarness {
    let folder: URL
    let socketDirectory: URL?
    let locator = FakeLocator()
    let opener = FakeOpener()
    let workspace = FakeWorkspace()
    let connector = FakeConnector()
    let clock: CountingClock
    let inspector: FakeInspector
    let hostClock = TestClock()
    let defaults: UserDefaults
    let backend: RuntimeExtensionBackend
    let host: ExtensionHost
    /// Read from the session's own tasks too, so it is not tied to the main actor.
    private let installed = Box<[FakeCompanion]>([])
    var companions: [FakeCompanion] { installed.value }

    /// `sockets` uses real Unix sockets in a short temporary folder.
    init(sockets: Bool = false, ownTeam: String? = testTeam, hostVersion: ExtensionVersion = ExtensionVersion(2, 0, 0),
         sessionGrace: TimeInterval = 10, realClock: Bool = false) throws {
        folder = try shortTemporaryDirectory()
        socketDirectory = sockets ? folder.appendingPathComponent("ipc", isDirectory: true) : nil
        clock = CountingClock()
        inspector = FakeInspector(ownTeam: ownTeam)
        defaults = UserDefaults(suiteName: "notchako.tests.backend.\(UUID().uuidString)")!
        let validator = ExtensionSecurityValidator(policy: .release, inspector: inspector)
        let directory = socketDirectory ?? folder
        var environment = ExtensionBackendEnvironment(
            host: ExtensionHostIdentity(bundleIdentifier: "dev.fnsh.notchako", version: hostVersion),
            validator: validator, locator: locator, opener: opener, workspace: workspace,
            socketDirectory: { directory }, eventTopics: { ExtensionHost.eventTopics(for: $0) })
        environment.options = ExtensionConnectionOptions(clock: realClock ? ExtensionSystemClock() : clock)
        if !sockets { environment.connector = connector }
        backend = RuntimeExtensionBackend(environment: environment)
        host = ExtensionHost(backend: backend, preferences: ExtensionPreferenceStore(defaults: defaults),
                             clock: hostClock.function, sessionGrace: sessionGrace, reveal: { _ in })
        let installed = installed
        let workspace = workspace
        // macOS starting the app: a fresh server begins listening.
        opener.onOpen.value = { call in
            guard call.url?.host == NotchakoHost.backgroundLaunchHost,
                  let companion = installed.value.first(where: { $0.bundle == call.application }),
                  !companion.isRunning else { return }
            try companion.launch()
            await MainActor.run { _ = workspace.running.insert(companion.descriptor.bundleIdentifier) }
        }
        connector.handler.value = { socketName in
            guard let companion = installed.value.first(where: { $0.descriptor.socketName == socketName }) else {
                throw ExtensionSocketError.nothingListening
            }
            return try companion.connectInMemory()
        }
    }

    /// Installs a companion: Launch Services can now find it.
    @discardableResult
    func install(_ descriptor: ExtensionDescriptor, manifest: ExtensionManifest? = nil,
                 status: ExtensionStatusReport = ExtensionStatusReport(state: .ready),
                 commandTopics: Set<String> = []) throws -> FakeCompanion {
        let companion = try FakeCompanion(descriptor: descriptor, folder: folder.appendingPathComponent(descriptor.socketName),
                                          socketDirectory: socketDirectory, manifest: manifest, status: status,
                                          commandTopics: commandTopics)
        installed.mutate { $0.append(companion) }
        locator.apps.mutate { $0[descriptor.bundleIdentifier] = companion.bundle }
        return companion
    }

    func state(_ id: ExtensionIdentifier) -> ExtensionLifecycleState? { host.status(of: id)?.state }

    func troubleshooting(_ id: ExtensionIdentifier) -> ExtensionTroubleshooting? { host.status(of: id)?.troubleshooting }

    func tearDown() async {
        await host.stopAndWait()
        for companion in companions { companion.crash() }
        removeDirectory(folder)
    }
}

/// Polls `condition` with short real sleeps, letting other tasks run.
@MainActor
@discardableResult
func eventually(timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 3_000_000)
    }
    return condition()
}

/// Lets queued tasks run for a moment, for checks that something did not happen.
@MainActor
func settle(_ seconds: TimeInterval = 0.15) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}
#endif
