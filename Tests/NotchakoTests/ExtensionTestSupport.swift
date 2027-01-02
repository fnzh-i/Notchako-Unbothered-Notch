#if EXTENSION_HOST
import Foundation
import NotchakoExtensionKit
@testable import Notchako

/// A backend that only records what the host asks of it, and lets a test play
/// the companion's side. Nothing real is found, launched or connected.
@MainActor
final class RecordingBackend: ExtensionHostBackend {
    var onStatusChange: ((ExtensionBackendReport) -> Void)?
    var onEvent: ((ExtensionIdentifier, ExtensionEvent) -> Void)?
    var onDisconnect: ((ExtensionIdentifier) -> Void)?
    var onResume: ((ExtensionIdentifier) -> Void)?

    private(set) var started: [ExtensionIdentifier] = []
    private(set) var stops = 0
    private(set) var refreshes = 0
    private(set) var preferences: [ExtensionIdentifier: ExtensionLifecycle.Preference] = [:]
    private(set) var needed: [ExtensionIdentifier: Bool] = [:]
    private(set) var neededChanges: [(ExtensionIdentifier, Bool)] = []
    private(set) var sent: [(id: ExtensionIdentifier, command: ExtensionCommand, replaceable: Bool)] = []
    private(set) var opened: [(ExtensionIdentifier, Bool)] = []
    private(set) var userActions: [ExtensionIdentifier] = []
    /// Events that failed to decode, per companion, as the host reported them.
    private(set) var schemaFailures: [ExtensionIdentifier] = []
    /// What `send` answers: true while the pretend companion is connected.
    var delivers = false

    func start(descriptors: [ExtensionDescriptor]) { started = descriptors.map(\.id) }
    func stop() { stops += 1 }
    func waitUntilStopped(timeout: TimeInterval) async {}
    func noteUserAction(for id: ExtensionIdentifier) { userActions.append(id) }
    func refresh() { refreshes += 1 }
    func setPreference(_ preference: ExtensionLifecycle.Preference, for id: ExtensionIdentifier) {
        preferences[id] = preference
    }
    func setNeeded(_ needed: Bool, for id: ExtensionIdentifier) {
        self.needed[id] = needed
        neededChanges.append((id, needed))
    }
    func send(_ command: ExtensionCommand, to id: ExtensionIdentifier, replaceable: Bool) -> Bool {
        sent.append((id, command, replaceable))
        return delivers
    }
    func sendConnected(_ command: ExtensionCommand, to id: ExtensionIdentifier) -> Bool {
        guard delivers, preferences[id] == .enabled else { return false }
        sent.append((id, command, false))
        return true
    }
    func open(_ id: ExtensionIdentifier, settings: Bool) { opened.append((id, settings)) }
    func reportSchemaFailure(for id: ExtensionIdentifier) { schemaFailures.append(id) }

    func clearSent() { sent.removeAll() }

    func sent<P: ExtensionPayload>(_ type: P.Type, to id: ExtensionIdentifier) -> [P] {
        sent.filter { $0.id == id && $0.command.carries(type) }.compactMap { try? $0.command.decode(type) }
    }

    // MARK: The companion's side

    func connect(_ id: ExtensionIdentifier) {
        delivers = true
        var report = ExtensionBackendReport(id: id)
        report.installation = .present
        report.link = .connected
        report.reported = .ready
        report.isRunning = true
        report.installedVersion = ExtensionVersion(1, 0, 0)
        onStatusChange?(report)
    }

    func disconnect(_ id: ExtensionIdentifier) {
        delivers = false
        onDisconnect?(id)
        var report = ExtensionBackendReport(id: id)
        report.installation = .present
        report.link = .lost
        onStatusChange?(report)
    }

    func emit<P: ExtensionPayload>(_ payload: P, from id: ExtensionIdentifier) {
        onEvent?(id, try! ExtensionEvent(payload))
    }

    /// An event whose body does not fit its topic, as a broken companion sends it.
    func emitMalformed(topic: String, from id: ExtensionIdentifier, body: String = #"{"nonsense":true}"#) {
        onEvent?(id, ExtensionEvent(topic: topic, payload: Data(body.utf8)))
    }

    /// The companion reports new facts while connected (for example a permission answer).
    func report(_ id: ExtensionIdentifier, connected: Bool = true,
                permissions: [ExtensionPermission: ExtensionPermissionStatus]) {
        var report = ExtensionBackendReport(id: id)
        report.installation = .present
        report.link = connected ? .connected : .idle
        report.reported = .ready
        report.isRunning = connected
        report.installedVersion = ExtensionVersion(1, 0, 0)
        report.permissions = permissions
        onStatusChange?(report)
    }
}

/// A clock a test moves by hand.
final class TestClock: @unchecked Sendable {
    var now: TimeInterval = 1_000
    var function: @Sendable () -> TimeInterval { { self.now } }
}

@MainActor
func makeTestHost(backend: RecordingBackend? = nil, clock: TestClock = TestClock(),
                  descriptors: [ExtensionDescriptor]? = nil) -> (ExtensionHost, RecordingBackend, UserDefaults) {
    let backend = backend ?? RecordingBackend()
    let defaults = UserDefaults(suiteName: "notchako.tests.extensions.\(UUID().uuidString)")!
    let host = ExtensionHost(backend: backend, preferences: ExtensionPreferenceStore(defaults: defaults),
                             descriptors: descriptors, clock: clock.function, reveal: { _ in })
    return (host, backend, defaults)
}

/// A notch model that keeps its preferences and shelf away from the real ones.
@MainActor
func makeTestModel(extensions: ExtensionHost) -> NotchModel {
    let name = "notchako.tests.model.\(UUID().uuidString)"
    let store = UserDefaults(suiteName: name)!
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
    let model = NotchModel(prefs: Preferences(store: store), shelf: ShelfStore(store: store, folder: folder),
                           layouts: LayoutStore(store: store), extensions: extensions)
    model.notchSize = CGSize(width: 200, height: 32)
    return model
}
#endif
