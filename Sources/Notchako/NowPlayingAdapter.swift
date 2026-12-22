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
    private var generation: UInt64 = 0
    private var retryCount = 0

    func start(_ update: @escaping @MainActor (NowPlayingInfo?, Data?) -> Void) {
        self.update = update
        if !wanted { retryCount = 0 }
        wanted = true
        launch()
    }

    func stop() {
        wanted = false
        update = nil
        generation &+= 1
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
        generation &+= 1
        let generation = self.generation
        let parser = StreamParser()
        parser.onUpdate = { [weak self] info, artworkData in
            DispatchQueue.main.async {
                guard let self, self.wanted, self.generation == generation else { return }
                self.retryCount = 0
                self.update?(info, artworkData)
            }
        }
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { parser.feed(data) }
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.processEnded(generation: generation) }
        }
        do {
            try p.run()
            process = p
        } catch {
            processEnded(generation: generation)
        }
    }

    private func processEnded(generation: UInt64) {
        guard generation == self.generation else { return }
        process = nil
        self.generation &+= 1
        guard wanted else { return }
        update?(nil, nil)
        // Reject callbacks from the dead helper and bound retries while a broken
        // helper keeps failing. New user activation or valid data resets the budget.
        guard retryCount < 6 else { return }
        retryCount += 1
        let token = self.generation
        let delay = min(pow(2, Double(retryCount - 1)) * 3, 30)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.generation == token else { return }
            self.launch()
        }
    }

    func send(_ command: PlayerCommand, current: NowPlayingInfo?) {
        guard wanted else { return }
        switch command {
        case .togglePlayPause: run(["send", "2"])
        case .next: run(["send", "4"])
        case .previous: run(["send", "5"])
        case .seek(let seconds):
            guard seconds.isFinite, seconds >= 0, let micros = Int(exactly: (seconds * 1_000_000).rounded(.towardZero)) else { return }
            run(["seek", "\(micros)"])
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
            do { try p.run(); p.waitUntilExit() } catch { return }
        }
    }

    /// Finds the adapter inside Notchako.app, or in the project folder when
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
    private let queue = DispatchQueue(label: "notchako.nowplaying")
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
