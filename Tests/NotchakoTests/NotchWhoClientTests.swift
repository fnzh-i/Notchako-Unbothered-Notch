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
