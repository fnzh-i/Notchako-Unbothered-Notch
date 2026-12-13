#if NOTCHWHO_EXTENSION
import Foundation
import NotchakoExtensionKit
import NotchWhoContract
import Testing
@testable import Notchako

@MainActor
@Suite struct NotchWhoClientTests {
    private let face = NotchWhoExtension.identifier
    private let audio: ExtensionIdentifier = "dev.fnsh.notchako.audio"

    private func connectedHost() -> (ExtensionHost, RecordingBackend, TestClock) {
        let clock = TestClock()
        let (host, backend, _) = makeTestHost(clock: clock)
        host.start()
        host.setEnabled(true, for: face)
        host.setEnabled(true, for: audio)
        backend.connect(face)
        return (host, backend, clock)
    }

    private func beginSession(_ backend: RecordingBackend, ttl: TimeInterval = 30) -> UUID {
        let request = ExtensionActivityRequest(kind: .recognition, priority: .urgent, timeToLive: ttl)
        backend.emit(request, from: face)
        return request.id
    }

    @Test func phaseForAnUnknownOrForeignActivityIsIgnored() {
        let (host, backend, _) = connectedHost()
        var phases: [NotchWhoPhase] = []
        host.notchWho.onPhaseChange = { phases.append($0) }
        // No activity at all.
        backend.emit(NotchWhoPhaseEvent(activity: UUID(), phase: .searching), from: face)
        // An activity owned by another extension.
        backend.connect(audio)
        let bars = ExtensionActivityRequest(kind: .visualization, priority: .ambient)
        backend.emit(bars, from: audio)
        backend.emit(NotchWhoPhaseEvent(activity: bars.id, phase: .searching), from: face)
        // NotchWho's message, but sent over another companion's connection.
        let session = beginSession(backend)
        backend.emit(NotchWhoPhaseEvent(activity: session, phase: .welcome), from: audio)
        #expect(phases.isEmpty)
        #expect(host.notchWho.phase == .idle)
        backend.emit(NotchWhoPhaseEvent(activity: session, phase: .searching), from: face)
        #expect(phases == [.searching])
        #expect(host.notchWho.phase == .searching)
    }

    @Test func sessionCoversTheBarsAndIdleEndsIt() {
        let (host, backend, _) = connectedHost()
        backend.connect(audio)
        let bars = ExtensionActivityRequest(kind: .visualization, priority: .ambient)
        backend.emit(bars, from: audio)
        let session = beginSession(backend)
        #expect(host.presentedActivity?.id == session)
        backend.emit(NotchWhoPhaseEvent(activity: session, phase: .verifying), from: face)
        backend.emit(NotchWhoPhaseEvent(activity: session, phase: .idle), from: face)
        #expect(host.notchWho.phase == .idle)
        #expect(host.presentedActivity?.id == bars.id)
    }

    @Test func disconnectEndsThePeek() {
        let (host, backend, _) = connectedHost()
        var phases: [NotchWhoPhase] = []
        host.notchWho.onPhaseChange = { phases.append($0) }
        let session = beginSession(backend)
        backend.emit(NotchWhoPhaseEvent(activity: session, phase: .searching), from: face)
        backend.disconnect(face)
        #expect(phases == [.searching, .idle])
        #expect(host.coordinator.activities.isEmpty)
        // A late phase from the old session cannot bring it back.
        backend.emit(NotchWhoPhaseEvent(activity: session, phase: .welcome), from: face)
        #expect(host.notchWho.phase == .idle)
    }

    @Test func endingOrExpiryGoesIdle() async throws {
        let (host, backend, clock) = connectedHost()
        let session = beginSession(backend)
        backend.emit(NotchWhoPhaseEvent(activity: session, phase: .searching), from: face)
        backend.emit(ExtensionActivityEnd(id: session), from: face)
        #expect(host.notchWho.phase == .idle)

        let next = beginSession(backend, ttl: 0.05)
        backend.emit(NotchWhoPhaseEvent(activity: next, phase: .verifying), from: face)
        clock.now += 1
        try await Task.sleep(for: .milliseconds(200))
        #expect(host.notchWho.phase == .idle)
    }

    @Test func statusIsKept() {
        let (host, backend, _) = connectedHost()
        let status = NotchWhoStatusEvent(recognitionEnabled: true, modelsReady: false, hasProfile: true, busy: false)
        backend.emit(status, from: face)
        #expect(host.notchWho.status == status)
        backend.disconnect(face)
        #expect(host.notchWho.status == status)
    }

    @Test func commandsEncodeCorrectly() throws {
        let (host, backend, _) = connectedHost()
        backend.clearSent()
        host.notchWho.startTest()
        host.notchWho.cancel()
        host.notchWho.openEnrollment()
        host.notchWho.hostCameraChanged(inUse: true)
        host.notchWho.hostCameraChanged(inUse: true)     // no repeat
        host.notchWho.hostCameraChanged(inUse: false)
        let actions = backend.sent(NotchWhoCommand.self, to: face).map(\.action)
        #expect(actions == [.startTest, .cancel, .openEnrollment, .hostCameraBusy, .hostCameraFree])
        let wire = try #require(backend.sent.first?.command)
        #expect(wire.topic == "notchwho.command")
        #expect(String(decoding: wire.payload, as: UTF8.self) == #"{"action":"startTest"}"#)
        // An explicit action makes the companion wanted.
        #expect(backend.needed[face] == true)
        #expect(backend.needed[audio] != true)
    }

    @Test func enrollmentOpensTheAppWhenNotConnected() {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: face)
        host.notchWho.openEnrollment()
        #expect(backend.opened.count == 1)
    }

    @Test func cameraStateIsRepeatedOnConnect() {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: face)
        host.notchWho.hostCameraChanged(inUse: true)
        backend.clearSent()
        backend.connect(face)
        #expect(backend.sent(NotchWhoCommand.self, to: face).map(\.action) == [.hostCameraBusy])
    }

    // MARK: How long it stays wanted

    /// A client on its own, with short limits so the timers can be watched.
    private func timedClient(grace: TimeInterval = 0.05, launch: TimeInterval = 0.4,
                             permission: TimeInterval = 0.4)
        -> (NotchWhoExtensionClient, ExtensionActivityCoordinator, RecordingBackend) {
        let backend = RecordingBackend()
        let coordinator = ExtensionActivityCoordinator(policies: [face: .notchWho], clock: TestClock().function)
        let client = NotchWhoExtensionClient(coordinator: coordinator, channel: ExtensionChannel(id: face, backend: backend),
                                             grace: grace, launchLimit: launch, permissionLimit: permission)
        coordinator.onChange = { [weak client] in client?.activitiesChanged() }
        return (client, coordinator, backend)
    }

    private func wait(_ seconds: TimeInterval) async throws {
        try await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
    }

    @Test func graceStartsWhenTheSessionEndsNotAtTheClick() async throws {
        let (client, coordinator, backend) = timedClient(launch: 5)
        client.startTest()
        #expect(backend.needed[face] == true)
        #expect(client.waiting == .session)
        // A slow start: longer than the grace, and the companion is still wanted.
        try await wait(0.15)
        #expect(backend.needed[face] == true)
        client.companionConnected()
        try await wait(0.15)
        #expect(backend.needed[face] == true)
        // The session begins: the launch wait is over, the session holds it.
        let session = ExtensionActivityRequest(kind: .recognition, priority: .urgent, timeToLive: 30)
        coordinator.begin(session, from: face)
        #expect(client.waiting == nil)
        try await wait(0.5)
        #expect(backend.needed[face] == true)
        // It ends: let go after the grace.
        coordinator.end(session.id, from: face)
        #expect(backend.needed[face] == true)
        try await wait(0.2)
        #expect(backend.needed[face] == false)
    }

    @Test func aFirstPhaseAlsoEndsTheLaunchWait() async throws {
        let (client, coordinator, backend) = timedClient()
        client.startTest()
        client.companionConnected()
        let session = ExtensionActivityRequest(kind: .recognition, priority: .urgent, timeToLive: 30)
        coordinator.begin(session, from: face)
        client.receive(try ExtensionEvent(NotchWhoPhaseEvent(activity: session.id, phase: .searching)))
        #expect(client.phase == .searching)
        #expect(client.waiting == nil)
        client.receive(try ExtensionEvent(NotchWhoPhaseEvent(activity: session.id, phase: .idle)))
        #expect(client.phase == .idle)
        try await wait(0.2)
        #expect(backend.needed[face] == false)
    }

    @Test func aTestThatNeverStartsIsLetGoAfterTheLaunchLimit() async throws {
        let (client, _, backend) = timedClient(launch: 0.2)
        client.startTest()
        try await wait(0.1)
        #expect(backend.needed[face] == true)
        try await wait(0.3)
        #expect(backend.needed[face] == false)
        #expect(client.waiting == nil)
    }

    @Test func permissionRequestWaitsForTheAnswer() async throws {
        let (client, _, backend) = timedClient(permission: 5)
        client.requestPermission(.camera)
        #expect(client.waiting == .permission(.camera))
        client.companionConnected()
        // The macOS prompt is still open.
        client.statusChanged(connected: true, permissions: [.camera: .notDetermined])
        try await wait(0.15)
        #expect(backend.needed[face] == true)
        // A stale answer from before the connection does not count.
        client.statusChanged(connected: false, permissions: [.camera: .granted])
        #expect(client.waiting == .permission(.camera))
        // The user answered.
        client.statusChanged(connected: true, permissions: [.camera: .granted])
        #expect(client.waiting == nil)
        #expect(backend.needed[face] == true)
        try await wait(0.2)
        #expect(backend.needed[face] == false)
    }

    @Test func permissionRequestWithoutAnAnswerIsLetGoAfterItsLimit() async throws {
        let (client, _, backend) = timedClient(permission: 0.25)
        client.requestPermission(.camera)
        client.companionConnected()
        try await wait(0.1)
        #expect(backend.needed[face] == true)
        try await wait(0.3)
        #expect(backend.needed[face] == false)
    }

    @Test func windowCommandWaitsForTheConnection() async throws {
        let (client, _, backend) = timedClient(launch: 5)
        client.openSettings()
        #expect(client.waiting == .connection)
        try await wait(0.15)
        // Still starting: the queued command must not be dropped.
        #expect(backend.needed[face] == true)
        client.companionConnected()
        #expect(client.waiting == nil)
        try await wait(0.2)
        #expect(backend.needed[face] == false)
    }

    @Test func hostRoutesThePermissionAnswerToTheClient() {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: face)
        host.requestPermission(.camera, for: face)
        #expect(host.notchWho.waiting == .permission(.camera))
        backend.report(face, permissions: [.camera: .notDetermined])
        #expect(host.notchWho.waiting == .permission(.camera))
        backend.report(face, permissions: [.camera: .denied])
        #expect(host.notchWho.waiting == nil)
    }

    @Test func mirrorTellsTheCompanionWhenTheCameraIsInUse() {
        let (host, backend, _) = connectedHost()
        let model = makeTestModel(extensions: host)
        backend.clearSent()
        model.setMirrorOpen(true)
        model.setMirrorOpen(false)
        model.show(.mirror)
        model.show(.home)
        let actions = backend.sent(NotchWhoCommand.self, to: face).map(\.action)
        #expect(actions == [.hostCameraBusy, .hostCameraFree, .hostCameraBusy, .hostCameraFree])
    }
}
#endif
