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
        var wanted = false
        var presentationAllowed = true
        var generation: UInt64 = 0

        mutating func zero() {
            levels = [Float](repeating: 0, count: AudioBands.count)
            lastSignal = -TimeInterval.infinity
            visualizing = false
        }
    }
    nonisolated private let shared = OSAllocatedUnfairLock(initialState: Levels())
    nonisolated private let clock: @Sendable () -> TimeInterval

    /// A trusted companion is connected right now.
    private(set) var isConnected = false
    /// The bars want live levels.
    private(set) var captureWanted = false
    private(set) var presentationAllowed = true
    @ObservationIgnored var onPresentationAllowedChange: ((Bool) -> Void)?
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
        return shared.withLock { ($0.levels, $0.presentationAllowed && $0.wanted && $0.visualizing && now - $0.lastSignal < Self.staleAfter) }
    }

    nonisolated private func requestCapture(_ wanted: Bool) -> UInt64 {
        shared.withLock {
            let desired = wanted && $0.presentationAllowed
            if $0.wanted != desired {
                $0.wanted = desired
                $0.generation &+= 1
            }
            if !desired { $0.zero() }
            return $0.generation
        }
    }

    nonisolated func setActive(_ active: Bool) {
        // Record the newest request and synchronously zero a revoked frame.
        // An older off-main start waiting for MainActor cannot win afterwards.
        let generation = requestCapture(active)
        if Thread.isMainThread {
            MainActor.assumeIsolated { applyCapture(generation: generation) }
        } else {
            Task { @MainActor in self.applyCapture(generation: generation) }
        }
    }

    func setCaptureWanted(_ wanted: Bool) {
        applyCapture(generation: requestCapture(wanted))
    }

    private func applyCapture(generation: UInt64) {
        let current = shared.withLock { state -> Bool? in
            state.generation == generation ? state.wanted : nil
        }
        guard let current, current != captureWanted else { return }
        captureWanted = current
        sendCapture()
        updateNeeded()
    }

    /// Revoking permission to present capture invalidates both queued wishes
    /// and displayed frames. Reopening the gate does not restore capture.
    func setCapturePresentationAllowed(_ allowed: Bool) {
        guard allowed != presentationAllowed else { return }
        let generation = shared.withLock {
            $0.presentationAllowed = allowed
            $0.wanted = false
            $0.generation &+= 1
            $0.zero()
            return $0.generation
        }
        presentationAllowed = allowed
        applyCapture(generation: generation)
        #if DIRECT_DISTRIBUTION
        if !allowed {
            channel.send(NowPlayingSubscription(enabled: false), replaceable: true)
            let hadInfo = info != nil
            info = nil
            artworkID = nil
            artworkBytes = nil
            setPlayingApplication(nil)
            if hadInfo { update?(nil, nil) }
        }
        #endif
        onPresentationAllowedChange?(allowed)
        updateNeeded()
        #if DIRECT_DISTRIBUTION
        if allowed && nowPlayingWanted {
            channel.send(NowPlayingSubscription(enabled: true), replaceable: true)
        }
        #endif
    }

    #if DIRECT_DISTRIBUTION
    // MARK: NowPlayingSource

    var isAvailable: Bool { isConnected }
    let supportedApps = "Works with Spotify, Apple Music, browsers and more."

    func start(_ update: @escaping @MainActor (NowPlayingInfo?, Data?) -> Void) {
        self.update = update
        guard !nowPlayingWanted else { return }
        nowPlayingWanted = true
        if presentationAllowed { channel.send(NowPlayingSubscription(enabled: true), replaceable: true) }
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
        channel.send(NowPlayingSubscription(enabled: false), replaceable: true)
        updateNeeded()
    }

    func send(_ command: PlayerCommand, current: NowPlayingInfo?) {
        guard presentationAllowed, nowPlayingWanted, isConnected,
              let actual = info, let current, current.sameTrack(as: actual) else { return }
        let playback: PlaybackCommand
        switch command {
        case .togglePlayPause: playback = PlaybackCommand(action: .togglePlayPause)
        case .next: playback = PlaybackCommand(action: .next)
        case .previous: playback = PlaybackCommand(action: .previous)
        case .seek(let seconds):
            guard let value = NowPlayingTiming.position(seconds) else { return }
            playback = PlaybackCommand(action: .seek, position: min(value, actual.playableDuration ?? value))
        case .shuffle(let on): playback = PlaybackCommand(action: .shuffle, enabled: on)
        case .repeatMode(let mode):
            guard (1...3).contains(mode) else { return }
            playback = PlaybackCommand(action: .repeatMode, mode: mode)
        }
        // The protocol has no per-command playback acknowledgement. Accepting
        // this local write is not proof it changed the player; only observed
        // metadata updates change displayed player state.
        channel.sendConnected(playback)
    }
    #endif

    // MARK: From the companion

    /// A body that does not decode is counted against the connection.
    func receive(_ event: ExtensionEvent) {
        guard presentationAllowed, isConnected else { return }
        if event.carries(AudioLevelsEvent.self) {
            guard let levels = channel.decode(event, as: AudioLevelsEvent.self), captureWanted else { return }
            let given = Array(levels.levels.prefix(AudioBands.count))
            let values = given + [Float](repeating: 0, count: AudioBands.count - given.count)
            let now = clock()
            shared.withLock { state in
                guard state.presentationAllowed, state.wanted, state.visualizing else { return }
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
        // A fresh, allowed session can receive the current (not stale) wish.
        if presentationAllowed {
            sendCapture()
            #if DIRECT_DISTRIBUTION
            channel.send(NowPlayingSubscription(enabled: nowPlayingWanted), replaceable: true)
            #endif
        }
        onConnectionChange?(true)
    }

    /// The Mac woke and the companion resumed: repeat what Notchako wants.
    func companionResumed() {
        guard isConnected, presentationAllowed else { return }
        sendCapture()
        #if DIRECT_DISTRIBUTION
        channel.send(NowPlayingSubscription(enabled: nowPlayingWanted), replaceable: true)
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
        let connected = isConnected
        shared.withLock { state in
            if active && state.presentationAllowed && state.wanted && connected {
                state.visualizing = true
            } else {
                state.zero()
            }
        }
    }

    // MARK: Helpers

    private func sendCapture() {
        let desired = shared.withLock { $0.presentationAllowed && $0.wanted }
        channel.send(AudioCaptureCommand(enabled: desired, bandCount: AudioBands.count), replaceable: true)
    }

    #if DIRECT_DISTRIBUTION
    private func setPlayingApplication(_ bundleIdentifier: String?) {
        if playingApplication != bundleIdentifier { playingApplication = bundleIdentifier }
    }
    #endif

    /// A connection end invalidates its frame and visualization activity.
    private func clearLevels() {
        shared.withLock { $0.zero() }
    }

    /// Wanted while it is on and Notchako wants live levels (or, in Direct,
    /// now-playing data).
    private func updateNeeded() {
        #if DIRECT_DISTRIBUTION
        channel.setNeeded(presentationAllowed && (captureWanted || nowPlayingWanted))
        #else
        channel.setNeeded(presentationAllowed && captureWanted)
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
