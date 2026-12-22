import AppKit
import SwiftUI

/// What's playing right now, in any app (Spotify, Music, browsers…).
struct NowPlayingInfo: Equatable {
    var title: String
    var artist: String
    var album: String
    var bundleID: String
    /// The real app (e.g. Safari), even when audio plays through a helper process.
    var appBundleID: String
    var playing: Bool
    var rate: Double
    var duration: Double?
    var elapsed: Double?
    var timestamp: Date?
    var shuffleMode: Int?
    var repeatMode: Int?
    var supportedCommands: Set<Int>

    /// Current position, estimated from the last report so it can tick smoothly.
    func elapsed(at now: Date) -> Double? {
        guard let elapsed else { return nil }
        var value = elapsed
        if playing, let timestamp { value += now.timeIntervalSince(timestamp) * rate }
        if let duration { value = min(value, duration) }
        return max(value, 0)
    }

    /// Stable display identity; position, playing state and command changes do not replace artwork.
    func sameTrack(as other: NowPlayingInfo) -> Bool {
        title == other.title && artist == other.artist && album == other.album &&
        bundleID == other.bundleID && appBundleID == other.appBundleID
    }

    var shuffleOn: Bool { (shuffleMode ?? 1) != 1 }
    var canShuffle: Bool { shuffleMode != nil || supportedCommands.contains(6) }
    var canRepeat: Bool { repeatMode != nil || supportedCommands.contains(7) }
}

/// Pure parsing of the adapter's JSON lines (unit tested).
enum NowPlayingParser {
    /// Merges one stream line into `state`. Returns false if the line isn't valid.
    static func merge(_ state: inout [String: Any], line: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let payload = object["payload"] as? [String: Any]
        else { return false }
        if (object["diff"] as? Bool) == true {
            for (key, value) in payload {
                if value is NSNull { state.removeValue(forKey: key) } else { state[key] = value }
            }
        } else {
            state = payload.filter { !($0.value is NSNull) }
        }
        return true
    }

    static func info(from s: [String: Any]) -> NowPlayingInfo? {
        guard let title = s["title"] as? String, !title.isEmpty,
              let bundle = s["bundleIdentifier"] as? String
        else { return nil }
        func seconds(_ key: String) -> Double? { (s[key] as? NSNumber).map { $0.doubleValue / 1_000_000 } }
        let commands = (s["supportedCommands"] as? [[String: Any]] ?? [])
            .filter { ($0["enabled"] as? Bool) ?? true }
            .compactMap { ($0["id"] as? NSNumber)?.intValue }
        return NowPlayingInfo(
            title: title,
            artist: s["artist"] as? String ?? "",
            album: s["album"] as? String ?? "",
            bundleID: bundle,
            appBundleID: s["parentApplicationBundleIdentifier"] as? String ?? bundle,
            playing: s["playing"] as? Bool ?? false,
            rate: (s["playbackRate"] as? NSNumber)?.doubleValue ?? 1,
            duration: seconds("durationMicros").flatMap { $0 > 0 ? $0 : nil },
            elapsed: seconds("elapsedTimeMicros"),
            timestamp: seconds("timestampEpochMicros").map { Date(timeIntervalSince1970: $0) },
            shuffleMode: (s["shuffleMode"] as? NSNumber)?.intValue,
            repeatMode: (s["repeatMode"] as? NSNumber)?.intValue,
            supportedCommands: Set(commands)
        )
    }

    /// Repeat cycles off → playlist → one song → off, like Apple Music.
    static func nextRepeatMode(after mode: Int?) -> Int {
        switch mode ?? 1 {
        case 1: 3
        case 3: 2
        default: 1
        }
    }

    /// Spotify only knows repeat on/off, so it toggles between off and playlist.
    static func nextRepeatMode(for info: NowPlayingInfo) -> Int {
        if info.bundleID == ScriptedPlayer.spotify.bundleID { return (info.repeatMode ?? 1) == 1 ? 3 : 1 }
        return nextRepeatMode(after: info.repeatMode)
    }
}

/// A single thing you can ask the music app to do.
enum PlayerCommand: Equatable {
    case togglePlayPause, next, previous
    case seek(Double)
    case shuffle(Bool)
    /// 1 = off, 2 = one song, 3 = whole playlist (MediaRemote numbering).
    case repeatMode(Int)
}

/// Where Now Playing comes from. The GitHub build reads every app through
/// the bundled MediaRemote adapter; the Mac App Store build talks to Apple
/// Music and Spotify through Apple Events (public API, allowed in the sandbox).
/// The Direct edition uses Browser Live Audio when it is connected and Apple
/// Events otherwise; the App Store edition with companions uses Apple Events
/// only, exactly like the App Store edition.
@MainActor
protocol NowPlayingSource: AnyObject {
    var isAvailable: Bool { get }
    /// Which apps this source can follow, shown in Settings.
    var supportedApps: String { get }
    /// `update` gets the latest info, plus new artwork bytes when the artwork changed.
    func start(_ update: @escaping @MainActor (NowPlayingInfo?, Data?) -> Void)
    func stop()
    func send(_ command: PlayerCommand, current: NowPlayingInfo?)
}

/// What's playing, for the notch. Works the same whichever source feeds it.
@Observable
@MainActor
final class NowPlayingController {
    private(set) var info: NowPlayingInfo?
    private(set) var artwork: NSImage?
    private(set) var artworkAccent: Color?
    private(set) var appIcon: NSImage?

    @ObservationIgnored private let source: NowPlayingSource
    @ObservationIgnored private var active = false
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored var onChange: (() -> Void)?

    var isAvailable: Bool { source.isAvailable }
    var supportedApps: String { source.supportedApps }

    init(source: NowPlayingSource? = nil) {
        self.source = source ?? Self.defaultSource()
    }

    static func defaultSource() -> NowPlayingSource {
        #if EXTENSION_HOST
        NotchModel.nowPlayingSource(extensions: .shared)
        #elseif APPSTORE
        ScriptedNowPlaying()
        #else
        AdapterNowPlaying()
        #endif
    }

    // MARK: Lifecycle

    func start() {
        guard !active else { return }
        active = true
        generation &+= 1
        let current = generation
        source.start { [weak self] info, artworkData in
            guard let self, self.active, self.generation == current else { return }
            self.apply(info, artworkData: artworkData)
        }
    }

    func stop() {
        active = false
        generation &+= 1
        source.stop()
        let changed = info != nil || artwork != nil || artworkAccent != nil || appIcon != nil
        info = nil
        artwork = nil
        artworkAccent = nil
        appIcon = nil
        if changed { onChange?() }
    }

    private func apply(_ newInfo: NowPlayingInfo?, artworkData: Data?) {
        let appChanged = newInfo?.appBundleID != info?.appBundleID
        let sameTrack = info.flatMap { previous in newInfo.map { $0.sameTrack(as: previous) } } ?? false
        info = newInfo
        if newInfo == nil {
            artwork = nil
            artworkAccent = nil
        } else if let artworkData {
            artwork = NSImage(data: artworkData)
            artworkAccent = artwork.flatMap(Self.accent(of:))
        } else if !sameTrack {
            artwork = nil
            artworkAccent = nil
        }
        if appChanged {
            appIcon = newInfo.flatMap { info in
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: info.appBundleID)
                    .map { NSWorkspace.shared.icon(forFile: $0.path) }
            }
        }
        onChange?()
    }

    /// Dev tools only: show made-up music in snapshots.
    func preview(_ info: NowPlayingInfo, artwork: NSImage?) {
        self.info = info
        self.artwork = artwork
        artworkAccent = artwork.flatMap(Self.accent(of:))
        onChange?()
    }

    // MARK: Controls (optimistic: the UI updates instantly, the source confirms)

    func togglePlayPause() {
        let before = info
        if let current = info {
            var updated = current
            updated.elapsed = current.elapsed(at: .now)
            updated.timestamp = .now
            updated.playing.toggle()
            info = updated
            onChange?()
        }
        source.send(.togglePlayPause, current: before)
    }

    func nextTrack() { source.send(.next, current: info) }
    func previousTrack() { source.send(.previous, current: info) }

    func seek(to seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        info?.elapsed = seconds
        info?.timestamp = .now
        source.send(.seek(seconds), current: info)
    }

    func toggleShuffle() {
        let on = !(info?.shuffleOn ?? false)
        info?.shuffleMode = on ? 3 : 1
        source.send(.shuffle(on), current: info)
    }

    func cycleRepeat() {
        let next = info.map(NowPlayingParser.nextRepeatMode(for:)) ?? 3
        info?.repeatMode = next
        source.send(.repeatMode(next), current: info)
    }

    // MARK: Helpers

    /// The artwork's main colour, brightened so it reads well on black.
    static func accent(of image: NSImage) -> Color? {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        guard let rep else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .medium
        image.draw(in: NSRect(x: 0, y: 0, width: 1, height: 1))
        NSGraphicsContext.restoreGraphicsState()
        guard let c = rep.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB) else { return nil }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        if s < 0.12 { return nil }               // grey artwork: keep white
        return Color(hue: h, saturation: min(max(s, 0.45), 0.75), brightness: max(b, 0.9))
    }
}
