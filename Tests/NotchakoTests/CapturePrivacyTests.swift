import AVFoundation
import Foundation
import Testing
@testable import Notchako
#if NOTCHWHO_EXTENSION
import NotchakoExtensionKit
import NotchWhoContract
#endif

/// No real AVFoundation start/stop, authorization request, audio capture,
/// Workspace notification, display change, or permission is used by this suite.
private final class PrivacyMirrorWorker: MirrorCaptureWorker {
    let session = AVCaptureSession()
    var starts = 0
    var stops = 0
    var startReply: (@Sendable (Bool) -> Void)?
    var stopReply: (@Sendable (Bool) -> Void)?
    func start(_ done: @escaping @Sendable (Bool) -> Void, onFailure: @escaping @Sendable () -> Void) { starts += 1; startReply = done }
    func stop(_ done: @escaping @Sendable (Bool) -> Void) { stops += 1; stopReply = done }
    func finishStart() { let reply = startReply; startReply = nil; reply?(true) }
    func finishStop() { let reply = stopReply; stopReply = nil; reply?(true) }
}

private final class PrivacyAudio: AudioLevelSource, @unchecked Sendable {
    private let lock = NSLock()
    private var desired = false
    var active: Bool { lock.withLock { desired } }
    func setActive(_ active: Bool) { lock.withLock { desired = active } }
    // Deliberately return stale signal even when disabled: model must not
    // present that live data while privacy is blocked.
    func snapshot() -> (levels: [Float], live: Bool) { ([0.2, 0.4, 0.6, 0.8], true) }
}

@MainActor
@Suite struct CapturePrivacyTests {
    private func fixture() -> (NotchModel, PrivacyMirrorWorker, PrivacyAudio) {
        let worker = PrivacyMirrorWorker()
        let camera = CameraController(worker: worker, authorization: { .authorized },
                                      requestAccess: { _ in Issue.record("Unexpected permission request") })
        let audio = PrivacyAudio()
        let name = "notchako.tests.capture.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: name)!
        store.set(false, forKey: "soundsEnabled")
        store.set(false, forKey: "hapticsEnabled")
        let prefs = Preferences(store: store)
        prefs.showNowPlaying = true
        prefs.visualizerMode = .live
        let shelf = ShelfStore(store: store, folder: FileManager.default.temporaryDirectory.appendingPathComponent(name))
        let layouts = LayoutStore(store: store)
        #if EXTENSION_HOST
        let (host, _, _) = makeTestHost()
        let model = NotchModel(prefs: prefs, shelf: shelf, layouts: layouts, extensions: host,
                               camera: camera, audioLevels: audio)
        #else
        let model = NotchModel(prefs: prefs, shelf: shelf, layouts: layouts, camera: camera, audioLevels: audio)
        #endif
        model.state = .expanded
        return (model, worker, audio)
    }

    private func drain() async { for _ in 0..<20 { await Task.yield() } }

    @Test func blockersOverlapAndFinalHandoffNeverClears() {
        var state = CaptureAvailability()
        #expect(state.isAllowed)
        let changed0 = state.setBlocked(true, for: .displaySleep)
        #expect(changed0)
        let changed1 = state.setBlocked(true, for: .systemSleep)
        #expect(!changed1)
        let changed2 = state.setBlocked(true, for: .sessionInactive)
        #expect(!changed2)
        let changed3 = state.setBlocked(false, for: .displaySleep)
        #expect(!changed3)
        let changed4 = state.setBlocked(false, for: .systemSleep)
        #expect(!changed4)
        #expect(!state.isAllowed)
        let changed5 = state.setBlocked(false, for: .sessionInactive)
        #expect(changed5)
        #expect(state.isAllowed)
        let changed6 = state.setBlocked(true, for: .noDisplay)
        #expect(changed6)
        let changed7 = state.setBlocked(false, for: .noDisplay)
        #expect(changed7)
        let changed8 = state.setBlocked(true, for: .handoff)
        #expect(changed8)
        let changed9 = state.setBlocked(false, for: .handoff)
        #expect(!changed9)
        #expect(!state.isAllowed)
        #expect(state.blockers == [.handoff])
    }

    @Test func explicitTinyMirrorMountAndLateCallbacksNeverRestartAfterBlock() async throws {
        let (model, worker, _) = fixture()
        model.mirrorPresentationAppeared(request: nil, tiny: true)
        #expect(worker.starts == 0)
        model.setMirrorOpen(true)
        let old = try #require(model.mirrorRequest)
        #expect(worker.starts == 0) // Only actual matching presentation can start.
        model.mirrorPresentationAppeared(request: old, tiny: true)
        model.mirrorPresentationAppeared(request: old, tiny: true)
        #expect(worker.starts == 1)
        worker.finishStart(); await drain()
        #expect(model.camera.status == .running)
        model.setCaptureBlocked(true, for: .displaySleep)
        #expect(model.camera.status == .idle)
        #expect(model.camera.hasCaptureLease)
        #expect(worker.stops == 1)
        #expect(!model.tinyMirrorLive && model.page == .home && model.mirrorRequest == nil)
        model.setCaptureBlocked(true, for: .systemSleep)
        model.setCaptureBlocked(true, for: .sessionInactive)
        model.setCaptureBlocked(false, for: .displaySleep)
        model.setCaptureBlocked(false, for: .systemSleep)
        model.setMirrorOpen(true)
        #expect(!model.tinyMirrorLive)
        model.setCaptureBlocked(false, for: .sessionInactive)
        model.state = .expanded
        model.mirrorPresentationAppeared(request: old, tiny: true)
        model.setMirrorOpen(true) // Previous physical stop has not ACKed.
        #expect(!model.tinyMirrorLive && worker.starts == 1)
        worker.finishStop(); await drain()
        #expect(!model.camera.hasCaptureLease)
        model.setMirrorOpen(true)
        let fresh = try #require(model.mirrorRequest)
        #expect(fresh != old)
        model.mirrorPresentationAppeared(request: fresh, tiny: true)
        model.mirrorPresentationDisappeared(request: old)
        #expect(worker.starts == 2 && model.tinyMirrorLive)
        worker.finishStart(); await drain()
        model.setMirrorOpen(false)
        worker.finishStop(); await drain()
        #expect(!model.camera.hasCaptureLease)
    }

    @Test func pendingPresentationAndFullMirrorPreferenceChangeAreOneShot() async throws {
        let (model, worker, _) = fixture()
        model.setMirrorOpen(true)
        let old = try #require(model.mirrorRequest)
        model.setCaptureBlocked(true, for: .displaySleep)
        model.setCaptureBlocked(false, for: .displaySleep)
        model.state = .expanded
        model.mirrorPresentationAppeared(request: old, tiny: true)
        #expect(worker.starts == 0)
        model.prefs.mirrorStyle = .full
        model.show(.mirror)
        let fresh = try #require(model.mirrorRequest)
        model.mirrorPresentationAppeared(request: fresh, tiny: false)
        #expect(worker.starts == 1)
        worker.finishStart(); await drain()
        model.prefs.showCameraButton = false
        model.mirrorPreferencesChanged()
        #expect(model.page == .home && model.mirrorRequest == nil)
        #expect(worker.stops == 1)
        worker.finishStop(); await drain()
        model.prefs.showCameraButton = true
        model.mirrorPreferencesChanged()
        model.mirrorPresentationAppeared(request: fresh, tiny: false)
        #expect(worker.starts == 1 && model.page == .home)
    }

    @Test func visibleAudioStopsAcrossReasonsAndStaleLevelsAreHidden() {
        let (model, _, audio) = fixture()
        model.startMusicPreview(NowPlayingInfo(title: "Fixture", artist: "", album: "", bundleID: "fixture",
                                               appBundleID: "fixture", playing: true, rate: 1, duration: 10,
                                               elapsed: 1, timestamp: nil, shuffleMode: nil, repeatMode: nil,
                                               supportedCommands: []), artwork: nil)
        model.visualizerAppeared()
        #expect(audio.active)
        #expect(model.visualizerLevels(at: .now) == [0.2, 0.4, 0.6, 0.8])
        model.setCaptureBlocked(true, for: .displaySleep)
        #expect(!audio.active)
        #expect(model.visualizerLevels(at: .now) == [0, 0, 0, 0])
        model.setCaptureBlocked(true, for: .sessionInactive)
        model.setCaptureBlocked(false, for: .displaySleep)
        #expect(!audio.active)
        model.setCaptureBlocked(false, for: .sessionInactive)
        #expect(audio.active) // Visible playback may resume, camera never does.
        model.visualizerDisappeared()
        #expect(!audio.active)
        model.setCaptureBlocked(true, for: .terminating)
        model.setCaptureBlocked(false, for: .terminating)
        model.visualizerAppeared()
        #expect(!audio.active)
        #expect(model.visualizerLevels(at: .now) == [0, 0, 0, 0])
    }

    #if NOTCHWHO_EXTENSION
    @Test func privacyCancelsRecognitionAndRequiresFreshExplicitTest() {
        let face = NotchWhoExtension.identifier
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: face)
        backend.connect(face)
        host.startTest()
        let old = ExtensionActivityRequest(kind: .recognition, priority: .urgent, timeToLive: 30)
        backend.emit(old, from: face)
        backend.emit(NotchWhoPhaseEvent(activity: old.id, phase: .searching), from: face)
        #expect(host.notchWho.phase == .searching)
        host.setCapturePresentationAllowed(false)
        #expect(host.notchWho.phase == .idle && host.notchWho.waiting == nil)
        #expect(host.coordinator.activities.isEmpty && backend.needed[face] == false)
        #expect(backend.sent(NotchWhoCommand.self, to: face).map(\.action).contains(.cancel))
        host.startTest()
        host.requestPermission(.camera, for: face)
        backend.emit(old, from: face)
        #expect(host.notchWho.waiting == nil && host.coordinator.activities.isEmpty)
        host.setCapturePresentationAllowed(true)
        backend.emit(old, from: face)
        let unsolicited = ExtensionActivityRequest(kind: .recognition, priority: .urgent, timeToLive: 30)
        backend.emit(unsolicited, from: face)
        #expect(host.coordinator.activities.isEmpty)
        host.startTest()
        backend.emit(old, from: face)
        #expect(host.coordinator.activities.isEmpty)
        backend.emit(unsolicited, from: face)
        backend.emit(NotchWhoPhaseEvent(activity: unsolicited.id, phase: .verifying), from: face)
        #expect(host.notchWho.phase == .verifying)
        host.stop()
    }
    #endif
}
