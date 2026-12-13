import Foundation
import Testing
@testable import Notchako
#if EXTENSION_HOST
import BrowserLiveAudioContract
import NotchakoExtensionKit
#endif

/// Where now playing comes from in each edition. Nothing here starts a source,
/// so no music app is asked for anything.
@MainActor
@Suite struct NowPlayingEditionTests {
    #if !EXTENSION_HOST
    @Test func editionsWithoutExtensionsKeepTheirOwnSource() {
        let source = NowPlayingController.defaultSource()
        #if APPSTORE
        // The App Store edition: Apple Music and Spotify through Apple Events.
        #expect(source is ScriptedNowPlaying)
        #else
        // The GitHub build: every app through the bundled adapter.
        #expect(source is AdapterNowPlaying)
        #endif
    }
    #endif

    #if EXTENSION_HOST && DIRECT_DISTRIBUTION
    @Test func directFollowsEveryAppThroughTheCompanion() {
        let (host, _, _) = makeTestHost()
        #expect(NotchModel.nowPlayingSource(extensions: host) is CompanionNowPlaying)
        let topics = ExtensionHost.eventTopics(for: BrowserLiveAudioExtension.identifier)
        #expect(topics == [AudioLevelsEvent.topic, NowPlayingEvent.topic, NowPlayingArtworkEvent.topic])
        #expect(ExtensionsPane.musicNote.contains("browser music"))
    }
    #endif

    #if EXTENSION_HOST && !DIRECT_DISTRIBUTION
    private let audio = BrowserLiveAudioExtension.identifier

    /// App Store with companions: now playing is exactly the App Store
    /// edition's (same source, same players, same text).
    @Test func appStoreWithCompanionsUsesTheAppStoreSource() {
        let (host, _, _) = makeTestHost()
        let source = NotchModel.nowPlayingSource(extensions: host)
        #expect(source is ScriptedNowPlaying)
        #expect(source.supportedApps == ScriptedNowPlaying().supportedApps)
        let model = makeTestModel(extensions: host)
        #expect(model.nowPlaying.supportedApps == "Works with Apple Music and Spotify.")
        // The companion is only ever heard for levels.
        #expect(ExtensionHost.eventTopics(for: audio) == [AudioLevelsEvent.topic])
        #expect(!ExtensionsPane.musicNote.contains("browser"))
        #expect(!host.card(for: host.status(of: audio)!).summary.contains("browser"))
    }

    @Test func theCompanionIsNeverAskedWhatIsPlaying() {
        let (host, backend, _) = makeTestHost()
        let model = makeTestModel(extensions: host)
        host.start()
        host.setEnabled(true, for: audio)
        host.liveAudio.setActive(true)
        backend.connect(audio)
        backend.emit(ExtensionActivityRequest(kind: .visualization, priority: .ambient, timeToLive: 30), from: audio)
        // Even a now-playing message that got through changes nothing.
        let snapshot = NowPlayingSnapshot(title: "From the browser", artist: "", album: "",
                                          bundleIdentifier: "com.apple.WebKit.GPU",
                                          applicationBundleIdentifier: "com.apple.Safari", playing: true, rate: 1,
                                          duration: nil, elapsed: nil, timestamp: nil, shuffleMode: nil,
                                          repeatMode: nil, supportedCommands: [])
        backend.emit(NowPlayingEvent(info: snapshot), from: audio)
        backend.disconnect(audio)
        backend.connect(audio)
        #expect(model.nowPlaying.info == nil)
        #expect(backend.sent(NowPlayingSubscription.self, to: audio).isEmpty)
        #expect(backend.sent(PlaybackCommand.self, to: audio).isEmpty)
        #expect(backend.sent(AudioCaptureCommand.self, to: audio).map(\.enabled) == [true, true, true])
        // Only the bars make it wanted.
        #expect(backend.needed[audio] == true)
        host.liveAudio.setActive(false)
        #expect(backend.needed[audio] == false)
    }
    #endif
}
