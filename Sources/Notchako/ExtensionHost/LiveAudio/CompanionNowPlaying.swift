#if DIRECT_DISTRIBUTION
import Foundation

/// Now Playing for the Direct edition. While Browser Live Audio is connected it
/// follows every app through the companion; otherwise it follows Apple Music
/// and Spotify itself, like the App Store build. Only one of the two feeds the
/// notch at a time. App Store builds with companions never use it: their now
/// playing is exactly the App Store edition's.
@MainActor
final class CompanionNowPlaying: NowPlayingSource {
    private enum Feed { case none, companion, fallback }

    private let companion: LiveAudioExtensionClient
    private let fallback: NowPlayingSource
    private var feed = Feed.none
    private var started = false
    private var fallbackGeneration: UInt64 = 0
    private var companionInfo: NowPlayingInfo?
    private var fallbackInfo: NowPlayingInfo?
    private var sourceGeneration: UInt64 = 0
    private var update: (@MainActor (NowPlayingInfo?, Data?) -> Void)?

    init(companion: LiveAudioExtensionClient, fallback: NowPlayingSource? = nil) {
        self.companion = companion
        self.fallback = fallback ?? ScriptedNowPlaying()
    }

    var isAvailable: Bool { feed == .companion ? true : fallback.isAvailable }
    var supportedApps: String { feed == .companion ? companion.supportedApps : fallback.supportedApps }
    var canRetryPermissions: Bool { started && feed == .fallback && companion.presentationAllowed && fallback.canRetryPermissions }
    func retryPermissions() { if canRetryPermissions { fallback.retryPermissions() } }

    func start(_ update: @escaping @MainActor (NowPlayingInfo?, Data?) -> Void) {
        self.update = update
        guard !started else { return }
        started = true
        sourceGeneration &+= 1
        let generation = sourceGeneration
        companion.onConnectionChange = { [weak self] connected in self?.connectionChanged(connected) }
        companion.onPresentationAllowedChange = { [weak self] allowed in self?.presentationChanged(allowed) }
        if companion.presentationAllowed {
            if companion.isConnected { feed = .companion } else { startFallback() }
        }
        // Always ask the companion: that is what makes it wanted while it is on.
        companion.start { [weak self] info, artwork in
            guard let self, self.started, self.sourceGeneration == generation, self.feed == .companion,
                  self.companion.presentationAllowed, self.companion.isConnected else { return }
            self.companionInfo = info
            self.update?(info, artwork)
        }
    }

    func stop() {
        started = false
        sourceGeneration &+= 1
        feed = .none
        fallbackGeneration &+= 1
        companionInfo = nil
        fallbackInfo = nil
        update = nil
        companion.onConnectionChange = nil
        companion.onPresentationAllowedChange = nil
        companion.stop()
        fallback.stop()
    }

    func send(_ command: PlayerCommand, current: NowPlayingInfo?) {
        guard started, companion.presentationAllowed, let current else { return }
        switch feed {
        case .companion:
            guard companion.isConnected, let actual = companionInfo, current.sameTrack(as: actual) else { return }
            companion.send(command, current: current)
        case .fallback:
            guard !companion.isConnected, let actual = fallbackInfo, current.sameTrack(as: actual) else { return }
            fallback.send(command, current: current)
        case .none: break
        }
    }

    private func startFallback() {
        feed = .fallback
        fallbackInfo = nil
        fallbackGeneration &+= 1
        let generation = fallbackGeneration
        fallback.start { [weak self] info, artwork in
            guard let self, self.started, self.feed == .fallback, self.fallbackGeneration == generation,
                  self.companion.presentationAllowed, !self.companion.isConnected else { return }
            self.fallbackInfo = info
            self.update?(info, artwork)
        }
    }

    private func presentationChanged(_ allowed: Bool) {
        guard started else { return }
        if !allowed {
            let wasFallback = feed == .fallback
            feed = .none
            fallbackGeneration &+= 1
            companionInfo = nil
            fallbackInfo = nil
            if wasFallback { fallback.stop() }
            update?(nil, nil)
        } else if feed == .none {
            if companion.isConnected { feed = .companion } else { startFallback() }
        }
    }

    private func connectionChanged(_ connected: Bool) {
        guard started, companion.presentationAllowed, feed != .none else { return }
        if connected {
            guard feed != .companion else { return }
            // The companion sends what is playing as soon as it hears the subscription.
            feed = .companion
            fallbackGeneration &+= 1
            companionInfo = nil
            fallbackInfo = nil
            fallback.stop()
            update?(nil, nil)
        } else if feed == .companion {
            // The client already cleared what it showed.
            companionInfo = nil
            startFallback()
        }
    }
}
#endif
