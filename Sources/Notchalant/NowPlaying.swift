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
}

/// Talks to the bundled mediaremote-adapter, which runs inside Apple's own
/// /usr/bin/perl so it is allowed to read and control system "Now Playing".
@Observable
@MainActor
final class NowPlayingController {
    private(set) var info: NowPlayingInfo?
    private(set) var artwork: NSImage?
    private(set) var artworkAccent: Color?
    private(set) var appIcon: NSImage?
    /// False when the helper files can't be found (e.g. a plain `swift build`).
    let isAvailable = NowPlayingController.resources != nil

    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private let parser = StreamParser()

    // MARK: Lifecycle

    func start() {
        wanted = true
        launch()
    }

    func stop() {
        wanted = false
        process?.terminate()
        process = nil
        if info != nil {
            info = nil
            onChange?()
        }
    }

    private func launch() {
        guard wanted, process == nil, let r = Self.resources else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [r.script.path, r.framework.path, "stream", "--micros", "--debounce=50"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        let parser = self.parser
        parser.reset()
        parser.onUpdate = { [weak self] info, artworkData in
            DispatchQueue.main.async { self?.apply(info, artworkData: artworkData) }
        }
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { parser.feed(data) }
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.processEnded() }
        }
        do {
            try p.run()
            process = p
        } catch {
            process = nil
        }
    }

    private func processEnded() {
        process = nil
        guard wanted else { return }
        // The helper stopped unexpectedly: try again shortly.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.launch() }
    }

    private func apply(_ newInfo: NowPlayingInfo?, artworkData: Data?) {
        let appChanged = newInfo?.appBundleID != info?.appBundleID
        info = newInfo
        if let artworkData {
            artwork = NSImage(data: artworkData)
            artworkAccent = artwork.flatMap(Self.accent(of:))
        } else if newInfo == nil {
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

    // MARK: Controls (optimistic: the UI updates instantly, the stream confirms)

    func togglePlayPause() {
        if let current = info {
            var updated = current
            updated.elapsed = current.elapsed(at: .now)
            updated.timestamp = .now
            updated.playing.toggle()
            info = updated
            onChange?()
        }
        run(["send", "2"])
    }

    func nextTrack() { run(["send", "4"]) }
    func previousTrack() { run(["send", "5"]) }

    func seek(to seconds: Double) {
        info?.elapsed = seconds
        info?.timestamp = .now
        run(["seek", "\(Int(seconds * 1_000_000))"])
    }

    func toggleShuffle() {
        let on = !(info?.shuffleOn ?? false)
        info?.shuffleMode = on ? 3 : 1
        run(["shuffle", on ? "3" : "1"])
    }

    func cycleRepeat() {
        let next = NowPlayingParser.nextRepeatMode(after: info?.repeatMode)
        info?.repeatMode = next
        run(["repeat", "\(next)"])
    }

    private func run(_ arguments: [String]) {
        guard let r = Self.resources else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
            p.arguments = [r.script.path, r.framework.path] + arguments
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
        }
    }

    // MARK: Helpers

    /// Finds the adapter inside Notchalant.app, or in the project folder when
    /// running a development build.
    static let resources: (script: URL, framework: URL)? = {
        let fm = FileManager.default
        var candidates: [(URL, URL)] = []
        if let res = Bundle.main.resourceURL, let fw = Bundle.main.privateFrameworksURL {
            candidates.append((res.appendingPathComponent("mediaremote-adapter.pl"),
                               fw.appendingPathComponent("MediaRemoteAdapter.framework")))
        }
        var dir = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            guard let d = dir else { break }
            candidates.append((d.appendingPathComponent("Vendor/mediaremote-adapter/bin/mediaremote-adapter.pl"),
                               d.appendingPathComponent("build/MediaRemoteAdapter.framework")))
            dir = d.deletingLastPathComponent()
        }
        return candidates.first { fm.fileExists(atPath: $0.0.path) && fm.fileExists(atPath: $0.1.path) }
            .map { (script: $0.0, framework: $0.1) }
    }()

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

/// Parses the stream off the main thread (artwork can be hundreds of KB).
private final class StreamParser: @unchecked Sendable {
    var onUpdate: ((NowPlayingInfo?, Data?) -> Void)?
    private let queue = DispatchQueue(label: "notchalant.nowplaying")
    private var buffer = Data()
    private var state: [String: Any] = [:]
    private var lastArtwork: String?

    func reset() {
        queue.async { [self] in
            buffer.removeAll()
            state.removeAll()
            lastArtwork = nil
        }
    }

    func feed(_ data: Data) {
        queue.async { [self] in
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                guard NowPlayingParser.merge(&state, line: Data(line)) else { continue }
                let info = NowPlayingParser.info(from: state)
                // Only decode artwork when it actually changed.
                var artwork: Data?
                let encoded = state["artworkData"] as? String
                if encoded != lastArtwork {
                    lastArtwork = encoded
                    artwork = encoded.flatMap { Data(base64Encoded: $0) }
                }
                onUpdate?(info, artwork)
            }
        }
    }
}
