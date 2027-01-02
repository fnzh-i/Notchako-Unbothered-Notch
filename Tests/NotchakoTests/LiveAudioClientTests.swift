#if EXTENSION_HOST
import BrowserLiveAudioContract
import Foundation
import NotchakoExtensionKit
import Testing
@testable import Notchako

#if DIRECT_DISTRIBUTION
/// Stands in for Apple Music / Spotify scripting.
@MainActor
private final class FakeSource: NowPlayingSource {
    var isAvailable = true
    var supportedApps = "Works with Apple Music and Spotify."
    var update: (@MainActor (NowPlayingInfo?, Data?) -> Void)?
    var starts = 0
    var stops = 0
    var commands: [PlayerCommand] = []
    var canRetryPermissions = true
    var retries = 0
    func retryPermissions() { retries += 1 }

    func start(_ update: @escaping @MainActor (NowPlayingInfo?, Data?) -> Void) { starts += 1; self.update = update }
    func stop() { stops += 1; update = nil }
    func send(_ command: PlayerCommand, current: NowPlayingInfo?) { commands.append(command) }
}
#endif

@MainActor
@Suite struct LiveAudioClientTests {
    private let audio = BrowserLiveAudioExtension.identifier

    private func snapshot(_ title: String = "Song", app: String = "com.apple.Safari") -> NowPlayingSnapshot {
        NowPlayingSnapshot(title: title, artist: "Band", album: "Album", bundleIdentifier: "com.apple.WebKit.GPU",
                           applicationBundleIdentifier: app, playing: true, rate: 1, duration: 200, elapsed: 10,
                           timestamp: Date(timeIntervalSince1970: 1_700_000_000), shuffleMode: 1, repeatMode: 1,
                           supportedCommands: [0, 1, 2])
    }

    private func connected() -> (ExtensionHost, RecordingBackend, TestClock) {
        let clock = TestClock()
        let (host, backend, _) = makeTestHost(clock: clock)
        host.start()
        host.setEnabled(true, for: audio)
        backend.connect(audio)
        return (host, backend, clock)
    }

    /// The companion starts its visualization, as it does once capture runs.
    @discardableResult
    private func beginBars(_ backend: RecordingBackend) -> ExtensionActivityRequest {
        let bars = ExtensionActivityRequest(kind: .visualization, priority: .ambient, timeToLive: 30)
        backend.emit(bars, from: audio)
        return bars
    }

    @Test func staleLevelsAreNotLive() {
        let (host, backend, clock) = connected()
        let client = host.liveAudio
        client.setActive(true)
        beginBars(backend)
        #expect(!client.snapshot().live)
        backend.emit(AudioLevelsEvent(levels: [1, 0.5, 0.25, 0], signal: true), from: audio)
        let live = client.snapshot()
        #expect(live.live)
        #expect(live.levels.count == AudioBands.count)
        #expect(abs(live.levels[1] - 0.5) < 0.01)
        clock.now += 0.9
        #expect(client.snapshot().live)
        clock.now += 0.2
        #expect(!client.snapshot().live)
        // Silence keeps the bars on the fallback.
        backend.emit(AudioLevelsEvent(levels: [0.1, 0.1, 0.1, 0.1], signal: false), from: audio)
        #expect(!client.snapshot().live)
        // Fewer bands than the bars need are padded, never out of range.
        backend.emit(AudioLevelsEvent(levels: [0.7], signal: true), from: audio)
        #expect(client.snapshot().levels == [Float(179) / 255, 0, 0, 0])
    }

    @Test func levelsAreOnlyTakenWhileWanted() {
        let (host, backend, _) = connected()
        backend.emit(AudioLevelsEvent(levels: [1, 1, 1, 1], signal: true), from: audio)
        #expect(!host.liveAudio.snapshot().live)
    }

    @Test func snapshotIsSafeFromAnotherThread() async {
        let (host, backend, _) = connected()
        let client = host.liveAudio
        client.setActive(true)
        beginBars(backend)
        backend.emit(AudioLevelsEvent(levels: [1, 1, 1, 1], signal: true), from: audio)
        let live = await Task.detached { client.snapshot().live }.value
        #expect(live)
    }

    @Test func captureCommandAndNeedFollowTheBars() {
        let (host, backend, _) = connected()
        backend.clearSent()
        host.liveAudio.setActive(true)
        host.liveAudio.setActive(true)
        #expect(backend.needed[audio] == true)
        host.liveAudio.setActive(false)
        let capture = backend.sent(AudioCaptureCommand.self, to: audio)
        #expect(capture == [AudioCaptureCommand(enabled: true, bandCount: 4), AudioCaptureCommand(enabled: false, bandCount: 4)])
        let replaceable = backend.sent.filter { $0.command.carries(AudioCaptureCommand.self) }.map(\.replaceable)
        #expect(replaceable == [true, true])
        #expect(backend.needed[audio] == false)
    }

    @Test func revokeZerosFrameAndDiscardsLateEventsAndWishes() async {
        let (host, backend, _) = connected()
        let client = host.liveAudio
        client.setCaptureWanted(true)
        beginBars(backend)
        backend.emit(AudioLevelsEvent(levels: [1, 1, 1, 1], signal: true), from: audio)
        #expect(client.snapshot().live)
        // Queue a request from a detached caller while MainActor is occupied.
        let wasQueued = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            client.setActive(true)
            wasQueued.signal()
        }
        #expect(wasQueued.wait(timeout: .now() + 1) == .success)
        client.setCapturePresentationAllowed(false)
        #expect(!client.captureWanted)
        #expect(client.snapshot().levels == [0, 0, 0, 0])
        #expect(!client.snapshot().live)
        backend.clearSent()
        client.setCaptureWanted(true)
        client.companionResumed()
        backend.emit(AudioLevelsEvent(levels: [1, 1, 1, 1], signal: true), from: audio)
        await Task.yield()
        #expect(!client.captureWanted && !client.snapshot().live)
        #expect(backend.sent(AudioCaptureCommand.self, to: audio).allSatisfy { !$0.enabled })
        client.setCapturePresentationAllowed(true)
        #expect(!client.captureWanted)
        #expect(!client.snapshot().live)
        client.setCaptureWanted(true)
        #expect(client.captureWanted)
        #expect(backend.sent(AudioCaptureCommand.self, to: audio).last?.enabled == true)
    }

    #if DIRECT_DISTRIBUTION
    @Test func wishesAreRepeatedOnConnect() {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: audio)
        host.liveAudio.setActive(true)
        host.liveAudio.start { _, _ in }
        backend.clearSent()
        backend.connect(audio)
        #expect(backend.sent(AudioCaptureCommand.self, to: audio).map(\.enabled) == [true])
        #expect(backend.sent(NowPlayingSubscription.self, to: audio).map(\.enabled) == [true])
        // A companion that comes back after a crash hears them again.
        backend.disconnect(audio)
        backend.clearSent()
        backend.connect(audio)
        #expect(backend.sent(AudioCaptureCommand.self, to: audio).count == 1)
        #expect(backend.sent(NowPlayingSubscription.self, to: audio).count == 1)
    }

    @Test func sharedArtworkIsReusedAndChangedArtworkIsCleared() {
        let (host, backend, _) = connected()
        var updates: [(NowPlayingInfo?, Data?)] = []
        host.liveAudio.start { updates.append(($0, $1)) }
        backend.emit(NowPlayingEvent(info: snapshot("One"), artworkID: "same"), from: audio)
        let bytes = Data([1, 2, 3])
        backend.emit(NowPlayingArtworkEvent(artworkID: "same", data: bytes), from: audio)
        backend.emit(NowPlayingEvent(info: snapshot("Two"), artworkID: "same"), from: audio)
        #expect(updates.last?.1 == bytes)
        backend.emit(NowPlayingEvent(info: snapshot("Two"), artworkID: "new"), from: audio)
        #expect(updates.last?.1 == Data())
        backend.emit(NowPlayingArtworkEvent(artworkID: "same", data: bytes), from: audio)
        #expect(updates.last?.1 == Data())
    }

    @Test func artworkWithAStaleIdentifierIsIgnored() {
        let (host, backend, _) = connected()
        var updates: [(NowPlayingInfo?, Data?)] = []
        host.liveAudio.start { updates.append(($0, $1)) }
        backend.emit(NowPlayingEvent(info: snapshot("One"), artworkID: "art-1"), from: audio)
        backend.emit(NowPlayingEvent(info: snapshot("Two"), artworkID: "art-2"), from: audio)
        backend.emit(NowPlayingArtworkEvent(artworkID: "art-1", data: Data([1, 2, 3])), from: audio)
        #expect(updates.count == 2)
        backend.emit(NowPlayingArtworkEvent(artworkID: "art-2", data: Data([4, 5])), from: audio)
        #expect(updates.count == 3)
        #expect(updates.last?.0?.title == "Two")
        #expect(updates.last?.0?.appBundleID == "com.apple.Safari")
        #expect(updates.last?.0?.supportedCommands == [0, 1, 2])
        #expect(updates.last?.1 == Data([4, 5]))
    }
    #else
    /// App Store with companions: only the capture wish is repeated; now
    /// playing is never asked for.
    @Test func captureIsRepeatedOnConnect() {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: audio)
        host.liveAudio.setActive(true)
        backend.clearSent()
        backend.connect(audio)
        #expect(backend.sent(AudioCaptureCommand.self, to: audio).map(\.enabled) == [true])
        backend.disconnect(audio)
        backend.connect(audio)
        #expect(backend.sent(AudioCaptureCommand.self, to: audio).count == 2)
        #expect(backend.sent(NowPlayingSubscription.self, to: audio).isEmpty)
    }
    #endif

    @Test func disconnectClearsEverything() {
        let (host, backend, _) = connected()
        #if DIRECT_DISTRIBUTION
        var latest: NowPlayingInfo? = nil
        host.liveAudio.start { info, _ in latest = info }
        #endif
        host.liveAudio.setActive(true)
        beginBars(backend)
        backend.emit(AudioLevelsEvent(levels: [1, 1, 1, 1], signal: true), from: audio)
        #expect(host.liveAudio.snapshot().live)
        #if DIRECT_DISTRIBUTION
        backend.emit(NowPlayingEvent(info: snapshot()), from: audio)
        #expect(latest != nil)
        #endif
        backend.disconnect(audio)
        #if DIRECT_DISTRIBUTION
        #expect(latest == nil)
        #endif
        #expect(!host.liveAudio.isConnected)
        #expect(!host.liveAudio.snapshot().live)
        #expect(host.liveAudio.snapshot().levels == [0, 0, 0, 0])
    }

    #if DIRECT_DISTRIBUTION
    @Test func playbackCommandsEncodeCorrectly() {
        let (host, backend, _) = connected()
        var current: NowPlayingInfo?
        host.liveAudio.start { info, _ in current = info }
        backend.emit(NowPlayingEvent(info: snapshot()), from: audio)
        backend.clearSent()
        for command: PlayerCommand in [.togglePlayPause, .next, .previous, .seek(42), .shuffle(true), .repeatMode(3)] {
            host.liveAudio.send(command, current: current)
        }
        let sent = backend.sent(PlaybackCommand.self, to: audio)
        #expect(sent == [PlaybackCommand(action: .togglePlayPause), PlaybackCommand(action: .next),
                         PlaybackCommand(action: .previous), PlaybackCommand(action: .seek, position: 42),
                         PlaybackCommand(action: .shuffle, enabled: true), PlaybackCommand(action: .repeatMode, mode: 3)])
    }

    @Test func playbackCommandsRequireLiveMatchingMetadataAndNeverReplay() {
        let (host, backend, _) = connected()
        var current: NowPlayingInfo?
        host.liveAudio.start { info, _ in current = info }
        backend.emit(NowPlayingEvent(info: snapshot("First")), from: audio)
        let stale = current
        backend.emit(NowPlayingEvent(info: snapshot("Second")), from: audio)
        backend.clearSent()
        host.liveAudio.send(.next, current: stale)
        host.liveAudio.send(.next, current: nil)
        host.liveAudio.send(.seek(.infinity), current: current)
        host.liveAudio.send(.repeatMode(99), current: current)
        #expect(backend.sent(PlaybackCommand.self, to: audio).isEmpty)
        host.liveAudio.send(.seek(999), current: current)
        #expect(backend.sent(PlaybackCommand.self, to: audio) == [PlaybackCommand(action: .seek, position: 200)])
        let beforeDisconnect = current
        backend.disconnect(audio)
        host.liveAudio.send(.next, current: beforeDisconnect)
        backend.connect(audio)
        host.liveAudio.send(.previous, current: beforeDisconnect)
        #expect(backend.sent(PlaybackCommand.self, to: audio).count == 1)
        backend.emit(NowPlayingEvent(info: snapshot("Fresh")), from: audio)
        host.liveAudio.send(.previous, current: current)
        #expect(backend.sent(PlaybackCommand.self, to: audio).map(\.action) == [.seek, .previous])
    }

    // MARK: CompanionNowPlaying

    @Test func compositeUsesTheFallbackUntilTheCompanionConnects() {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: audio)
        let fallback = FakeSource()
        let source = CompanionNowPlaying(companion: host.liveAudio, fallback: fallback)
        var shown: [String?] = []
        var current: NowPlayingInfo?
        source.start { info, _ in current = info; shown.append(info?.title) }
        // Asking the companion is what makes it wanted, even before it runs.
        #expect(backend.needed[audio] == true)
        #expect(fallback.starts == 1)
        #expect(source.supportedApps == fallback.supportedApps)
        #expect(source.canRetryPermissions)
        source.retryPermissions()
        #expect(fallback.retries == 1)
        fallback.update?(NowPlayingInfo(title: "Music app", artist: "", album: "", bundleID: "com.apple.Music",
                                        appBundleID: "com.apple.Music", playing: true, rate: 1, supportedCommands: []), nil)
        source.send(.next, current: current)
        #expect(fallback.commands == [.next])

        let stale = fallback.update
        let staleTrack = current
        backend.connect(audio)
        #expect(shown.last == .some(nil))
        #expect(fallback.stops == 1)
        #expect(source.supportedApps == host.liveAudio.supportedApps)
        #expect(!source.canRetryPermissions)
        source.retryPermissions()
        #expect(fallback.retries == 1)
        stale?(nil, nil)                      // a late callback from an old fallback is dropped
        source.send(.next, current: nil)       // no companion metadata yet
        #expect(backend.sent(PlaybackCommand.self, to: audio).isEmpty)
        backend.emit(NowPlayingEvent(info: snapshot("Browser")), from: audio)
        source.send(.previous, current: staleTrack)
        #expect(backend.sent(PlaybackCommand.self, to: audio).isEmpty)
        source.send(.previous, current: current)
        #expect(fallback.commands == [.next])
        #expect(backend.sent(PlaybackCommand.self, to: audio).map(\.action) == [.previous])

        backend.disconnect(audio)
        #expect(fallback.starts == 2)
        stale?(NowPlayingInfo(title: "Stale", artist: "", album: "", bundleID: "com.apple.Music",
                              appBundleID: "com.apple.Music", playing: true, rate: 1, supportedCommands: []), nil)
        #expect(shown == ["Music app", nil, "Browser", nil])

        source.stop()
        #expect(backend.needed[audio] == false)
        #expect(fallback.stops == 2)
        backend.connect(audio)
        #expect(fallback.starts == 2)                   // stopped sources stay stopped
    }

    @Test func compositeStartsOnTheCompanionWhenAlreadyConnected() {
        let (host, _, _) = connected()
        let fallback = FakeSource()
        let source = CompanionNowPlaying(companion: host.liveAudio, fallback: fallback)
        source.start { _, _ in }
        #expect(fallback.starts == 0)
        #expect(source.isAvailable)
    }
    #endif

    @Test func levelsAreOnlyLiveWhileTheVisualizationRuns() {
        let (host, backend, _) = connected()
        let client = host.liveAudio
        client.setActive(true)
        backend.emit(AudioLevelsEvent(levels: [1, 1, 1, 1], signal: true), from: audio)
        #expect(!client.snapshot().live)
        let bars = beginBars(backend)
        // Frames received before activity begins are discarded. A fresh frame
        // is required before the new visualization can be live.
        #expect(!client.snapshot().live)
        backend.emit(AudioLevelsEvent(levels: [1, 1, 1, 1], signal: true), from: audio)
        #expect(client.snapshot().live)
        backend.emit(ExtensionActivityEnd(id: bars.id), from: audio)
        #expect(!client.snapshot().live)
        #expect(client.snapshot().levels == [0, 0, 0, 0])
        // Levels after the end stay off until a new visualization starts.
        backend.emit(AudioLevelsEvent(levels: [1, 1, 1, 1], signal: true), from: audio)
        #expect(!client.snapshot().live)
    }

    @Test func levelFramesDriveTheBarsAndEndingTheActivityIdlesThem() {
        let (host, backend, _) = connected()
        let model = makeTestModel(extensions: host)
        model.prefs.visualizerMode = .live
        let now = Date(timeIntervalSinceReferenceDate: 7)
        let idle = SyntheticLevels.levels(at: now)
        host.liveAudio.setActive(true)
        #expect(model.visualizerLevels(at: now) == idle)

        let bars = beginBars(backend)
        #expect(host.presentedActivity?.id == bars.id)
        let frame: [Float] = [0.2, 0.4, 0.6, 0.8]
        backend.emit(AudioLevelsEvent(levels: frame, signal: true), from: audio)
        let read = model.visualizerLevels(at: now)
        #expect(read != idle)
        #expect(zip(read, frame).allSatisfy { abs($0 - $1) < 0.01 })
        backend.emit(AudioLevelsEvent(levels: [0.9, 0.1, 0.9, 0.1], signal: true), from: audio)
        #expect(abs(model.visualizerLevels(at: now)[0] - 0.9) < 0.01)

        backend.emit(ExtensionActivityEnd(id: bars.id), from: audio)
        #expect(host.presentedActivity == nil)
        #expect(model.visualizerLevels(at: now) == idle)
    }

    @Test func expiredVisualizationIdlesTheBars() async throws {
        let (host, backend, clock) = connected()
        host.liveAudio.setActive(true)
        backend.emit(ExtensionActivityRequest(kind: .visualization, priority: .ambient, timeToLive: 0.5), from: audio)
        backend.emit(AudioLevelsEvent(levels: [1, 1, 1, 1], signal: true), from: audio)
        #expect(host.liveAudio.snapshot().live)
        // Not renewed: the activity runs out and the bars stop following it.
        clock.now += 0.6
        host.coordinator.removeExpired()
        #expect(!host.liveAudio.snapshot().live)
        #expect(host.liveAudio.snapshot().levels == [0, 0, 0, 0])
    }

    @Test func noCompanionMeansTodaysFallbackBars() {
        let (host, _, _) = makeTestHost()
        let model = makeTestModel(extensions: host)
        let now = Date(timeIntervalSinceReferenceDate: 3)
        #expect(model.visualizerLevels(at: now) == SyntheticLevels.levels(at: now))
    }
}
#endif
