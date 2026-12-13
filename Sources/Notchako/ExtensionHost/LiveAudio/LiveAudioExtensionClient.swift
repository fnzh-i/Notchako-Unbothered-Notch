import BrowserLiveAudioContract
import Foundation
import NotchakoExtensionKit
import os

/// Browser Live Audio, as the notch sees it: band levels for the music bars
/// and what is playing in any app. No audio ever reaches the host; only a few
/// bytes of levels and the track text.
///
/// - As an `AudioLevelSource` it stands in for the in-process tap: same two
///   calls, safe from any thread.
/// - As a `NowPlayingSource` it feeds `CompanionNowPlaying`, which falls back to
///   Apple Music and Spotify while the companion is not connected.
@Observable
@MainActor
final class LiveAudioExtensionClient: AudioLevelSource, NowPlayingSource {
    nonisolated static let identifier = BrowserLiveAudioExtension.identifier
    /// Levels older than this are not live any more (same as the tap).
    nonisolated static let staleAfter: TimeInterval = 1

    private struct Levels {
        var levels = [Float](repeating: 0, count: AudioBands.count)
        var lastSignal = -TimeInterval.infinity
        /// The companion holds its visualization activity. Levels are only
        /// live while it does, so ending the activity stops the live bars.
        var visualizing = false
    }
    nonisolated private let shared = OSAllocatedUnfairLock(initialState: Levels())
    nonisolated private let clock: @Sendable () -> TimeInterval

    /// A trusted companion is connected right now.
    private(set) var isConnected = false
    /// The bars want live levels.
    private(set) var captureWanted = false
    /// The notch wants to know what is playing.
    private(set) var nowPlayingWanted = false
    /// The app the companion says is playing (for example Safari), while it is connected.
    private(set) var playingApplication: String?
    /// Called when the companion connects or goes away.
    @ObservationIgnored var onConnectionChange: ((Bool) -> Void)?

    @ObservationIgnored private let channel: ExtensionChannel
    @ObservationIgnored private var update: (@MainActor (NowPlayingInfo?, Data?) -> Void)?
    @ObservationIgnored private var info: NowPlayingInfo?
    @ObservationIgnored private var artworkID: String?

    init(channel: ExtensionChannel,
         clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.channel = channel
        self.clock = clock
    }

    // MARK: AudioLevelSource

    nonisolated func snapshot() -> (levels: [Float], live: Bool) {
        let now = clock()
        return shared.withLock { ($0.levels, $0.visualizing && now - $0.lastSignal < Self.staleAfter) }
    }

    nonisolated func setActive(_ active: Bool) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { setCaptureWanted(active) }
        } else {
            Task { @MainActor in self.setCaptureWanted(active) }
        }
    }

    func setCaptureWanted(_ wanted: Bool) {
        guard wanted != captureWanted else { return }
        captureWanted = wanted
        sendCapture()
        if !wanted { clearLevels() }
        updateNeeded()
    }

    // MARK: NowPlayingSource

    var isAvailable: Bool { isConnected }
    let supportedApps = "Works with Spotify, Apple Music, browsers and more."

    func start(_ update: @escaping @MainActor (NowPlayingInfo?, Data?) -> Void) {
        self.update = update
        guard !nowPlayingWanted else { return }
        nowPlayingWanted = true
        channel.send(NowPlayingSubscription(enabled: true))
        updateNeeded()
    }

    func stop() {
        update = nil
        info = nil
        artworkID = nil
        setPlayingApplication(nil)
        guard nowPlayingWanted else { return }
        nowPlayingWanted = false
        channel.send(NowPlayingSubscription(enabled: false))
        updateNeeded()
    }

    func send(_ command: PlayerCommand, current: NowPlayingInfo?) {
        let playback: PlaybackCommand = switch command {
        case .togglePlayPause: PlaybackCommand(action: .togglePlayPause)
        case .next: PlaybackCommand(action: .next)
        case .previous: PlaybackCommand(action: .previous)
        case .seek(let seconds): PlaybackCommand(action: .seek, position: max(seconds, 0))
        case .shuffle(let on): PlaybackCommand(action: .shuffle, enabled: on)
        case .repeatMode(let mode): PlaybackCommand(action: .repeatMode, mode: mode)
        }
        channel.send(playback)
    }

    // MARK: From the companion

    func receive(_ event: ExtensionEvent) {
        if event.carries(AudioLevelsEvent.self) {
            guard captureWanted, let levels = try? event.decode(AudioLevelsEvent.self) else { return }
            let given = Array(levels.levels.prefix(AudioBands.count))
            let values = given + [Float](repeating: 0, count: AudioBands.count - given.count)
            let now = clock()
            shared.withLock { state in
                state.levels = values
                if levels.signal { state.lastSignal = now }
            }
        } else if event.carries(NowPlayingEvent.self) {
            guard nowPlayingWanted, let playing = try? event.decode(NowPlayingEvent.self) else { return }
            info = playing.info.map(Self.info(from:))
            artworkID = info == nil ? nil : playing.artworkID
            setPlayingApplication(info?.appBundleID)
            update?(info, nil)
        } else if event.carries(NowPlayingArtworkEvent.self) {
            // Artwork for an earlier track can arrive late; only the current one counts.
            guard nowPlayingWanted, let artwork = try? event.decode(NowPlayingArtworkEvent.self),
                  info != nil, artwork.artworkID == artworkID else { return }
            update?(info, artwork.data)
        }
    }

    func companionConnected() {
        guard !isConnected else { return }
        isConnected = true
        // A fresh session knows nothing: repeat what Notchako wants.
        sendCapture()
        channel.send(NowPlayingSubscription(enabled: nowPlayingWanted))
        onConnectionChange?(true)
    }

    /// The Mac woke and the companion resumed: repeat what Notchako wants.
    func companionResumed() {
        guard isConnected else { return }
        sendCapture()
        channel.send(NowPlayingSubscription(enabled: nowPlayingWanted))
    }

    func companionDisconnected() {
        clearLevels()
        let showed = info != nil
        info = nil
        artworkID = nil
        setPlayingApplication(nil)
        if showed { update?(nil, nil) }
        guard isConnected else { return }
        isConnected = false
        onConnectionChange?(false)
    }

    /// The host's activity coordinator gained or lost this companion's
    /// visualization activity (begun, ended, expired or dropped on disconnect).
    func visualizationChanged(_ active: Bool) {
        let ended = shared.withLock { state -> Bool in
            let was = state.visualizing
            state.visualizing = active
            return was && !active
        }
        if ended { clearLevels() }
    }

    // MARK: Helpers

    private func sendCapture() {
        channel.send(AudioCaptureCommand(enabled: captureWanted, bandCount: AudioBands.count), replaceable: true)
    }

    private func setPlayingApplication(_ bundleIdentifier: String?) {
        if playingApplication != bundleIdentifier { playingApplication = bundleIdentifier }
    }

    /// Forgets the levels; whether the companion visualizes is the coordinator's to say.
    private func clearLevels() {
        shared.withLock { $0 = Levels(visualizing: $0.visualizing) }
    }

    /// Wanted while it is on and Notchako wants now-playing data or live levels.
    private func updateNeeded() {
        channel.setNeeded(captureWanted || nowPlayingWanted)
    }

    static func info(from snapshot: NowPlayingSnapshot) -> NowPlayingInfo {
        NowPlayingInfo(title: snapshot.title, artist: snapshot.artist, album: snapshot.album,
                       bundleID: snapshot.bundleIdentifier, appBundleID: snapshot.applicationBundleIdentifier,
                       playing: snapshot.playing, rate: snapshot.rate, duration: snapshot.duration,
                       elapsed: snapshot.elapsed, timestamp: snapshot.timestamp, shuffleMode: snapshot.shuffleMode,
                       repeatMode: snapshot.repeatMode, supportedCommands: Set(snapshot.supportedCommands))
    }
}
