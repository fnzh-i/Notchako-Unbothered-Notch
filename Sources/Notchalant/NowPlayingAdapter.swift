#if !APPSTORE
import AppKit

/// GitHub build: reads Now Playing from any app (Spotify, Music, browsers…)
/// through the bundled mediaremote-adapter, which runs inside Apple's own
/// /usr/bin/perl. Not used in the Mac App Store build, which may only use
/// public APIs.
@MainActor
final class AdapterNowPlaying: NowPlayingSource {
    let isAvailable = AdapterNowPlaying.resources != nil
    let supportedApps = "Works with Spotify, Apple Music, browsers and more."

    private var process: Process?
    private var wanted = false
    private var update: (@MainActor (NowPlayingInfo?, Data?) -> Void)?
    private let parser = StreamParser()

    func start(_ update: @escaping @MainActor (NowPlayingInfo?, Data?) -> Void) {
        self.update = update
        wanted = true
        launch()
    }

    func stop() {
        wanted = false
        process?.terminate()
        process = nil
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
            DispatchQueue.main.async { self?.update?(info, artworkData) }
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

    func send(_ command: PlayerCommand, current: NowPlayingInfo?) {
        switch command {
        case .togglePlayPause: run(["send", "2"])
        case .next: run(["send", "4"])
        case .previous: run(["send", "5"])
        case .seek(let seconds): run(["seek", "\(Int(seconds * 1_000_000))"])
        case .shuffle(let on): run(["shuffle", on ? "3" : "1"])
        case .repeatMode(let mode): run(["repeat", "\(mode)"])
        }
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
#endif
