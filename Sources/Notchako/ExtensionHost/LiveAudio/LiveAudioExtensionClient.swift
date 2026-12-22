import BrowserLiveAudioContract
import Foundation
import NotchakoExtensionKit
import os

/// Browser Live Audio, as the notch sees it: band levels for the music bars
/// and, in Direct, what is playing in any app. No audio ever reaches the host;
/// only a few bytes of levels and the track text.
///
/// - As an `AudioLevelSource` it stands in for the in-process tap: same two
///   calls, safe from any thread.
/// - In Direct, as a `NowPlayingSource` it feeds `CompanionNowPlaying`, which
///   falls back to Apple Music and Spotify while the companion is not connected.
///   App Store builds never ask it what is playing: their now playing is the
///   App Store edition's own.
@Observable
@MainActor
final class LiveAudioExtensionClient: AudioLevelSource {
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
    /// Called when the companion connects or goes away.
    @ObservationIgnored var onConnectionChange: ((Bool) -> Void)?
    #if DIRECT_DISTRIBUTION
    /// The notch wants to know what is playing.
    private(set) var nowPlayingWanted = false
    /// The app the companion says is playing (for example Safari), while it is connected.
    private(set) var playingApplication: String?
    @ObservationIgnored private var update: (@MainActor (NowPlayingInfo?, Data?) -> Void)?
    @ObservationIgnored private var info: NowPlayingInfo?
    @ObservationIgnored private var artworkID: String?
    @ObservationIgnored private var artworkBytes: Data?
    #endif

    @ObservationIgnored private let channel: ExtensionChannel

    init(channel: ExtensionChannel,
         clock: @escaping @Sendable () -> TimeInterval = { ExtensionHostClock.now() }) {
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

    #if DIRECT_DISTRIBUTION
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
        artworkBytes = nil
        setPlayingApplication(nil)
        guard nowPlayingWanted else { return }
        nowPlayingWanted = false
        channel.send(NowPlayingSubscription(enabled: false))
        updateNeeded()
    }

    func send(_ command: PlayerCommand, current: NowPlayingInfo?) {
        if case .seek(let seconds) = command, NowPlayingTiming.position(seconds) == nil { return }
        let playback: PlaybackCommand = switch command {
        case .togglePlayPause: PlaybackCommand(action: .togglePlayPause)
        case .next: PlaybackCommand(action: .next)
        case .previous: PlaybackCommand(action: .previous)
        case .seek(let seconds): PlaybackCommand(action: .seek, position: seconds.isFinite ? max(seconds, 0) : 0)
        case .shuffle(let on): PlaybackCommand(action: .shuffle, enabled: on)
        case .repeatMode(let mode): PlaybackCommand(action: .repeatMode, mode: mode)
        }
        channel.send(playback)
    }
    #endif

    // MARK: From the companion

    /// A body that does not decode is counted against the connection.
    func receive(_ event: ExtensionEvent) {
        if event.carries(AudioLevelsEvent.self) {
            guard let levels = channel.decode(event, as: AudioLevelsEvent.self), captureWanted else { return }
            let given = Array(levels.levels.prefix(AudioBands.count))
            let values = given + [Float](repeating: 0, count: AudioBands.count - given.count)
            let now = clock()
            shared.withLock { state in
                state.levels = values
                if levels.signal { state.lastSignal = now }
            }
        }
        #if DIRECT_DISTRIBUTION
        if event.carries(NowPlayingEvent.self) {
            guard let playing = channel.decode(event, as: NowPlayingEvent.self), nowPlayingWanted else { return }
            let next = playing.info.map(Self.info(from:))
            let trackChanged = info.flatMap { old in next.map { $0.sameTrack(as: old) } } != true
            let nextArtworkID = next == nil ? nil : playing.artworkID
            let artworkChanged = artworkID != nextArtworkID
            if artworkChanged || next == nil { artworkBytes = nil }
            info = next
            artworkID = nextArtworkID
            setPlayingApplication(info?.appBundleID)
            // A different artwork ID must clear any previous artwork. A new
            // track sharing the exact reported ID may reuse cached bytes.
            let data = artworkChanged ? Data() : trackChanged ? artworkBytes : nil
            update?(info, data)
        } else if event.carries(NowPlayingArtworkEvent.self) {
            // Artwork for an earlier track can arrive late; only the current one counts.
            guard let artwork = channel.decode(event, as: NowPlayingArtworkEvent.self), nowPlayingWanted,
                  info != nil, artwork.artworkID == artworkID else { return }
            artworkBytes = artwork.data
            update?(info, artwork.data)
        }
        #endif
    }

    func companionConnected() {
        guard !isConnected else { return }
        isConnected = true
        // A fresh session knows nothing: repeat what Notchako wants.
        sendCapture()
        #if DIRECT_DISTRIBUTION
        channel.send(NowPlayingSubscription(enabled: nowPlayingWanted))
        #endif
        onConnectionChange?(true)
    }

    /// The Mac woke and the companion resumed: repeat what Notchako wants.
    func companionResumed() {
        guard isConnected else { return }
        sendCapture()
        #if DIRECT_DISTRIBUTION
        channel.send(NowPlayingSubscription(enabled: nowPlayingWanted))
        #endif
    }

    func companionDisconnected() {
        clearLevels()
        #if DIRECT_DISTRIBUTION
        let showed = info != nil
        info = nil
        artworkID = nil
        artworkBytes = nil
        setPlayingApplication(nil)
        if showed { update?(nil, nil) }
        #endif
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

    #if DIRECT_DISTRIBUTION
    private func setPlayingApplication(_ bundleIdentifier: String?) {
        if playingApplication != bundleIdentifier { playingApplication = bundleIdentifier }
    }
    #endif

    /// Forgets the levels; whether the companion visualizes is the coordinator's to say.
    private func clearLevels() {
        shared.withLock { $0 = Levels(visualizing: $0.visualizing) }
    }

    /// Wanted while it is on and Notchako wants live levels (or, in Direct,
    /// now-playing data).
    private func updateNeeded() {
        #if DIRECT_DISTRIBUTION
        channel.setNeeded(captureWanted || nowPlayingWanted)
        #else
        channel.setNeeded(captureWanted)
        #endif
    }

    #if DIRECT_DISTRIBUTION
    static func info(from snapshot: NowPlayingSnapshot) -> NowPlayingInfo {
        NowPlayingInfo(title: snapshot.title, artist: snapshot.artist, album: snapshot.album,
                       bundleID: snapshot.bundleIdentifier, appBundleID: snapshot.applicationBundleIdentifier,
                       playing: snapshot.playing, rate: NowPlayingTiming.rate(snapshot.rate), duration: NowPlayingTiming.duration(snapshot.duration),
                       elapsed: NowPlayingTiming.position(snapshot.elapsed), timestamp: snapshot.timestamp, shuffleMode: snapshot.shuffleMode,
                       repeatMode: snapshot.repeatMode, supportedCommands: Set(snapshot.supportedCommands))
    }
    #endif
}

#if DIRECT_DISTRIBUTION
extension LiveAudioExtensionClient: NowPlayingSource {}
#endif
