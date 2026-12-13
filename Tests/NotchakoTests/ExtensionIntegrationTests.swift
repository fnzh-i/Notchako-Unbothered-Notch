#if EXTENSION_HOST
import BrowserLiveAudioContract
import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import Testing
@testable import Notchako
#if NOTCHWHO_EXTENSION
import NotchWhoContract
#endif

#if DIRECT_DISTRIBUTION
/// Stands in for Apple Music and Spotify scripting.
@MainActor
private final class ScriptedStandIn: NowPlayingSource {
    var isAvailable = true
    var supportedApps = "Works with Apple Music and Spotify."
    private(set) var running = false
    private var update: (@MainActor (NowPlayingInfo?, Data?) -> Void)?

    func start(_ update: @escaping @MainActor (NowPlayingInfo?, Data?) -> Void) {
        running = true
        self.update = update
    }
    func stop() {
        running = false
        update = nil
    }
    func send(_ command: PlayerCommand, current: NowPlayingInfo?) {}
    func play(_ title: String) {
        update?(NowPlayingInfo(title: title, artist: "", album: "", bundleID: "com.apple.Music", appBundleID: "com.apple.Music",
                               playing: true, rate: 1, duration: nil, elapsed: nil, timestamp: nil, shuffleMode: nil,
                               repeatMode: nil, supportedCommands: []), nil)
    }
}
#endif

/// The real backend and the kit's companion server, talking over a real Unix
/// socket in a short temporary folder. The companion runs inside the test
/// process; Launch Services, NSWorkspace and signatures are fakes.
@MainActor
@Suite(.serialized) struct ExtensionIntegrationTests {
    private let audio = BrowserLiveAudioExtension.descriptor
    private let audioCommands: Set<String> = [AudioCaptureCommand.topic, NowPlayingSubscription.topic, PlaybackCommand.topic]

    private func connectedAudio() async throws -> (BackendHarness, FakeCompanion) {
        let harness = try BackendHarness(sockets: true, realClock: true)
        let companion = try harness.install(audio, commandTopics: audioCommands)
        harness.host.start()
        harness.host.setEnabled(true, for: audio.id)
        harness.host.liveAudio.setCaptureWanted(true)
        #expect(await eventually { harness.host.liveAudio.isConnected })
        return (harness, companion)
    }

    private func snapshot(_ title: String) -> NowPlayingSnapshot {
        NowPlayingSnapshot(title: title, artist: "Artist", album: "Album", bundleIdentifier: "com.apple.WebKit.GPU",
                           applicationBundleIdentifier: "com.apple.Safari", playing: true, rate: 1, duration: 200,
                           elapsed: 3, timestamp: nil, shuffleMode: nil, repeatMode: nil, supportedCommands: [0, 1, 2])
    }

    @Test func connectsOverASocketAndShowsReady() async throws {
        let (harness, companion) = try await connectedAudio()
        #expect(await eventually { harness.state(audio.id) == .ready })
        #expect(harness.host.status(of: audio.id)?.lifecycle.link == .connected)
        #expect(companion.launches.value == 1)
        #expect(harness.opener.calls.value.map(\.activates) == [false])
        #expect(await eventually { companion.received(AudioCaptureCommand.self).last?.enabled == true })
        #expect(companion.current?.host?.hello.hostVersion == ExtensionVersion(2, 0, 0))
        await harness.tearDown()
    }

    @Test func activityIsPresentedAndItsEndRestoresWhatWasThere() async throws {
        let (harness, companion) = try await connectedAudio()
        let host = harness.host
        let model = makeTestModel(extensions: host)
        let bars = ExtensionActivityRequest(kind: .visualization, priority: .ambient)
        try companion.send(bars)
        #expect(await eventually { host.presentedActivity?.id == bars.id })
        #if NOTCHWHO_EXTENSION
        let face = NotchWhoExtension.descriptor
        let mascot = try harness.install(face, commandTopics: [NotchWhoCommand.topic])
        host.refresh()
        #expect(await eventually { harness.state(face.id) == .installed })
        host.setEnabled(true, for: face.id)
        host.startTest()
        #expect(await eventually { mascot.received(NotchWhoCommand.self).map(\.action) == [.startTest] })
        let session = ExtensionActivityRequest(kind: .recognition, priority: .urgent, timeToLive: 30)
        try mascot.send(session)
        try mascot.send(NotchWhoPhaseEvent(activity: session.id, phase: .searching))
        // The session covers the bars and drives the peek.
        #expect(await eventually { model.peekKind == .notchWho(.searching) && model.state == .peek })
        #expect(host.presentedActivity?.id == session.id)
        try mascot.send(ExtensionActivityEnd(id: session.id))
        #expect(await eventually { host.presentedActivity?.id == bars.id })
        #expect(await eventually { model.state == .collapsed })
        #expect(host.notchWho.phase == .idle)
        #endif
        try companion.send(ExtensionActivityEnd(id: bars.id))
        #expect(await eventually { host.presentedActivity == nil })
        #expect(model.state == .collapsed)
        await harness.tearDown()
    }

    @Test func levelsReachTheBarsAndGoStaleAfterASecond() async throws {
        let (harness, companion) = try await connectedAudio()
        let live = harness.host.liveAudio
        #expect(!live.snapshot().live)
        // Like the real companion: the visualization starts before the first levels.
        try companion.send(ExtensionActivityRequest(kind: .visualization, priority: .ambient, timeToLive: 30))
        try companion.send(AudioLevelsEvent(levels: [0.2, 0.4, 0.6, 0.8], signal: true), replaceable: true)
        #expect(await eventually { live.snapshot().live })
        let levels = live.snapshot().levels
        #expect(levels.count == AudioBands.count)
        #expect(abs(levels[3] - 0.8) < 0.01)
        harness.hostClock.now += 1.1
        #expect(!live.snapshot().live)
        await harness.tearDown()
    }

    #if DIRECT_DISTRIBUTION
    @Test func nowPlayingSwitchesBetweenCompanionAndScriptedSource() async throws {
        let harness = try BackendHarness(sockets: true, realClock: true)
        let companion = try harness.install(audio, commandTopics: audioCommands)
        let host = harness.host
        host.start()
        host.setEnabled(true, for: audio.id)
        #expect(await eventually { harness.state(audio.id) == .ready })
        let standIn = ScriptedStandIn()
        let source = CompanionNowPlaying(companion: host.liveAudio, fallback: standIn)
        var shown: [String?] = []
        source.start { info, _ in shown.append(info?.title) }
        // Following now playing is what makes the companion wanted.
        #expect(await eventually { host.liveAudio.isConnected })
        #expect(await eventually { !standIn.running })
        #expect(source.supportedApps == host.liveAudio.supportedApps)
        try companion.send(NowPlayingEvent(info: snapshot("From the browser")))
        #expect(await eventually { shown.last == "From the browser" })
        // The companion goes away: the scripted source takes over at once.
        companion.crash()
        #expect(await eventually { standIn.running })
        #expect(shown.last == .some(nil))
        standIn.play("From Music")
        #expect(shown.last == "From Music")
        source.stop()
        await harness.tearDown()
    }
    #else
    /// App Store with companions: the companion's now-playing messages are not
    /// accepted at all, so nothing it says about other apps reaches the host,
    /// and nothing counts against it either.
    @Test func nowPlayingFromTheCompanionIsNeverAccepted() async throws {
        let (harness, companion) = try await connectedAudio()
        let host = harness.host
        #expect(companion.received(NowPlayingSubscription.self).isEmpty)
        try companion.send(ExtensionActivityRequest(kind: .visualization, priority: .ambient))
        try companion.send(NowPlayingEvent(info: snapshot("From the browser")))
        try companion.send(AudioLevelsEvent(levels: [1, 1, 1, 1], signal: true))
        #expect(await eventually { host.liveAudio.snapshot().live })
        await settle()
        #expect(harness.state(audio.id) == .ready || harness.state(audio.id) == .active)
        #expect(companion.received(NowPlayingSubscription.self).isEmpty)
        await harness.tearDown()
    }
    #endif

    @Test func companionDyingRemovesEverythingItShowed() async throws {
        let (harness, companion) = try await connectedAudio()
        let host = harness.host
        #if DIRECT_DISTRIBUTION
        host.liveAudio.start { _, _ in }
        #endif
        try companion.send(ExtensionActivityRequest(kind: .visualization, priority: .ambient))
        try companion.send(AudioLevelsEvent(levels: [1, 1, 1, 1], signal: true))
        #if DIRECT_DISTRIBUTION
        try companion.send(NowPlayingEvent(info: snapshot("Song")))
        #expect(await eventually {
            host.presentedActivity != nil && host.liveAudio.snapshot().live && host.liveAudioPlayingApplication != nil
        })
        #else
        #expect(await eventually { host.presentedActivity != nil && host.liveAudio.snapshot().live })
        #endif
        companion.crash()
        #expect(await eventually { harness.state(audio.id) == .disconnected })
        #expect(host.presentedActivity == nil)
        #expect(host.coordinator.activities.isEmpty)
        #expect(!host.liveAudio.snapshot().live)
        #expect(host.liveAudio.snapshot().levels.allSatisfy { $0 == 0 })
        #if DIRECT_DISTRIBUTION
        #expect(host.liveAudioPlayingApplication == nil)
        #endif
        #expect(!host.liveAudio.isConnected)
        await harness.tearDown()
    }

    @Test func eventFromAnOldSessionIsNotApplied() async throws {
        let harness = try BackendHarness(sockets: true, realClock: true)
        let companion = try harness.install(audio)
        let manifest = companion.manifest
        let first = Box<UUID?>(nil)
        let bars = ExtensionActivityRequest(kind: .visualization, priority: .ambient)
        let stale = ExtensionActivityRequest(kind: .visualization, priority: .ambient)
        companion.rawScript.value = { transport in
            let peer = RawPeer(transport)
            guard let session = try? await peer.welcome(manifest: manifest) else { return }
            if let old = first.value {
                // The second connection replays something stamped with the first one's session.
                try? await peer.send(.event, session: old, topic: ExtensionActivityRequest.topic,
                                     payload: try! ExtensionJSON.encode(stale))
            } else {
                first.value = session
                try? await peer.send(event: bars, session: session)
            }
            await peer.drain()
        }
        let host = harness.host
        host.start()
        host.setEnabled(true, for: audio.id)
        host.liveAudio.setCaptureWanted(true)
        #expect(await eventually { host.presentedActivity?.id == bars.id })
        // The first connection drops; its activity goes with it.
        companion.crash()
        #expect(await eventually { harness.state(audio.id) == .disconnected && host.presentedActivity == nil })
        host.refresh()
        #expect(await eventually { companion.launches.value == 2 })
        // The new connection ends at the stale frame, and nothing of it is shown.
        #expect(await eventually { harness.state(audio.id) == .disconnected && harness.host.status(of: audio.id)?.lastError != nil })
        await settle()
        #expect(host.presentedActivity == nil)
        #expect(host.coordinator.activities.isEmpty)
        #expect(harness.troubleshooting(audio.id) == .disconnected(.misbehaved))
        await harness.tearDown()
    }

    @Test func messageOverTheSizeLimitEndsTheConnection() async throws {
        let harness = try BackendHarness(sockets: true, realClock: true)
        let companion = try harness.install(audio)
        let manifest = companion.manifest
        let sent = Box(false)
        companion.rawScript.value = { transport in
            let peer = RawPeer(transport)
            guard (try? await peer.welcome(manifest: manifest)) != nil else { return }
            // A length prefix over 256 KiB, then the start of a body.
            let length = UInt32(ExtensionWire.maximumFrameBytes + 1)
            var bytes = withUnsafeBytes(of: length.bigEndian) { Data($0) }
            bytes.append(Data(repeating: 0x41, count: 4096))
            try? await transport.send(bytes)
            sent.value = true
            await peer.drain()
        }
        let host = harness.host
        host.start()
        host.setEnabled(true, for: audio.id)
        host.liveAudio.setCaptureWanted(true)
        #expect(await eventually { sent.value })
        #expect(await eventually { harness.state(audio.id) == .disconnected })
        #expect(harness.troubleshooting(audio.id) == .disconnected(.misbehaved))
        #expect(!host.liveAudio.isConnected)
        await harness.tearDown()
    }
}
#endif
