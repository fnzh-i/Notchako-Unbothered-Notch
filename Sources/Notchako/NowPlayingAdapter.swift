#if !APPSTORE
import AppKit
import Darwin

/// A single helper child. The production wrapper never waits on a thread;
/// tests inject a child which only records lifecycle callbacks.
@MainActor
protocol AdapterChild: AnyObject {
    func start(data: @escaping @Sendable (Data) -> Void, ended: @escaping @Sendable () -> Void) throws
    func terminate(force: Bool)
}

@MainActor
private final class PerlAdapterChild: AdapterChild {
    private let process = Process()
    private let pipe: Pipe?

    init(arguments: [String], streaming: Bool) {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        pipe = streaming ? Pipe() : nil
        if let pipe { process.standardOutput = pipe }
        else { process.standardOutput = FileHandle.nullDevice }
    }

    func start(data: @escaping @Sendable (Data) -> Void, ended: @escaping @Sendable () -> Void) throws {
        let reader = pipe?.fileHandleForReading
        reader?.readabilityHandler = { handle in
            let bytes = handle.availableData
            if bytes.isEmpty { handle.readabilityHandler = nil }
            else { data(bytes) }
        }
        process.terminationHandler = { _ in
            reader?.readabilityHandler = nil
            ended()
        }
        do { try process.run() }
        catch {
            reader?.readabilityHandler = nil
            process.terminationHandler = nil
            throw error
        }
    }

    func terminate(force: Bool) {
        pipe?.fileHandleForReading.readabilityHandler = nil
        guard process.isRunning else { return }
        if force {
            // Only our own still-running child, never a named/system process.
            // The slot remains occupied until its termination callback.
            let pid = process.processIdentifier
            if pid > 0 { _ = Darwin.kill(pid, SIGKILL) }
        } else { process.terminate() }
    }
}

/// Legacy/GitHub bundled MediaRemote adapter (not used by the App Store).
/// Direct's primary source is the separately guarded companion/fallback. At
/// most one stream and one short-lived command child are owned at any time.
@MainActor
final class AdapterNowPlaying: NowPlayingSource {
    typealias ChildFactory = @MainActor (_ arguments: [String], _ streaming: Bool) -> (any AdapterChild)?

    let isAvailable: Bool
    let supportedApps = "Works with Spotify, Apple Music, browsers and more."
    private let makeChild: ChildFactory
    private let commandDeadline: TimeInterval
    private let terminateGrace: TimeInterval

    private struct Stream {
        let id: UUID
        let generation: UInt64
        let child: any AdapterChild
        let parser: BoundedAdapterStreamParser
        let began: TimeInterval
    }
    private struct Command {
        let id: UUID
        let child: any AdapterChild
    }
    private var stream: Stream?
    private var commandChild: Command?
    private var wanted = false
    private var update: (@MainActor (NowPlayingInfo?, Data?) -> Void)?
    private var latest: NowPlayingInfo?
    private var generation: UInt64 = 0
    private var retryCount = 0
    private var retryWork: DispatchWorkItem?
    private var streamForce: DispatchWorkItem?
    private var commandTimeout: DispatchWorkItem?
    private var commandForce: DispatchWorkItem?

    init(factory: ChildFactory? = nil, commandDeadline: TimeInterval = 2,
         terminateGrace: TimeInterval = 0.5) {
        let resources = Self.resources
        isAvailable = factory != nil || resources != nil
        makeChild = factory ?? { arguments, streaming in
            guard let resources else { return nil }
            return PerlAdapterChild(arguments: [resources.script.path, resources.framework.path] + arguments,
                                    streaming: streaming)
        }
        self.commandDeadline = max(0.01, commandDeadline)
        self.terminateGrace = max(0.01, terminateGrace)
    }

    func start(_ update: @escaping @MainActor (NowPlayingInfo?, Data?) -> Void) {
        self.update = update
        guard !wanted else { return }
        wanted = true
        generation &+= 1
        retryCount = 0
        latest = nil
        launchStream()
    }

    func stop() {
        wanted = false
        update = nil
        latest = nil
        generation &+= 1
        retryWork?.cancel(); retryWork = nil
        if let stream {
            stream.parser.invalidate()
            terminateStream(stream.id)
        }
        if let commandChild { terminateCommand(commandChild.id) }
    }

    private func launchStream() {
        guard wanted, stream == nil, retryWork == nil,
              let child = makeChild(["stream", "--micros", "--debounce=50"], true) else { return }
        let id = UUID(), token = generation
        let parser = BoundedAdapterStreamParser()
        stream = Stream(id: id, generation: token, child: child, parser: parser, began: ProcessInfo.processInfo.systemUptime)
        do {
            try child.start(data: { [weak self] bytes in
                if parser.feed(bytes) {
                    // One pending main-actor publication at a time; a flood
                    // replaces the pending snapshot instead of growing tasks.
                    Task { @MainActor [weak self] in self?.publish(parser: parser, id: id, generation: token) }
                }
            }, ended: { [weak self] in
                Task { @MainActor [weak self] in self?.streamEnded(id: id) }
            })
        } catch { streamEnded(id: id) }
    }

    private func publish(parser: BoundedAdapterStreamParser, id: UUID, generation token: UInt64) {
        guard let output = parser.takeLatest(), wanted, generation == token, stream?.id == id else { return }
        latest = output.info
        update?(output.info, output.artwork)
    }

    private func streamEnded(id: UUID) {
        guard let old = stream, old.id == id else { return }
        old.parser.invalidate()
        stream = nil
        streamForce?.cancel(); streamForce = nil
        latest = nil
        if let commandChild { terminateCommand(commandChild.id) }
        guard wanted else { return }
        // A stop/start while the old helper drained must not spawn a parallel
        // stream. Launch the new explicit activation only after that ACK.
        if old.generation != generation { launchStream(); return }
        update?(nil, nil)
        if ProcessInfo.processInfo.systemUptime - old.began >= 30 { retryCount = 0 }
        guard retryCount < 6 else { return }
        retryCount += 1
        let token = generation
        let delay = min(pow(2, Double(retryCount - 1)) * 3, 30)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, self.wanted else { return }
            self.retryWork = nil
            self.launchStream()
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func terminateStream(_ id: UUID) {
        guard let stream, stream.id == id, streamForce == nil else { return }
        stream.child.terminate(force: false)
        let work = DispatchWorkItem { [weak self] in
            guard let self, let stream = self.stream, stream.id == id else { return }
            stream.child.terminate(force: true)
        }
        streamForce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + terminateGrace, execute: work)
    }

    func send(_ command: PlayerCommand, current: NowPlayingInfo?) {
        guard wanted, let stream, stream.generation == generation, commandChild == nil,
              let current, let actual = latest, current.sameTrack(as: actual),
              let observed = stream.parser.currentInfo(), current.sameTrack(as: observed),
              let arguments = Self.arguments(command, actual: actual), let child = makeChild(arguments, false) else { return }
        // No queue of track-sensitive commands. A click during a command or
        // disconnected/stale state is dropped, never replayed later.
        let id = UUID()
        commandChild = Command(id: id, child: child)
        do {
            try child.start(data: { _ in }, ended: { [weak self] in
                Task { @MainActor [weak self] in self?.commandEnded(id) }
            })
        } catch { commandEnded(id); return }
        let timeout = DispatchWorkItem { [weak self] in self?.terminateCommand(id) }
        commandTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + commandDeadline, execute: timeout)
        // A successful local launch is not a media-app acknowledgement. Only
        // the stream's next actual snapshot updates the displayed state.
    }

    private static func arguments(_ command: PlayerCommand, actual: NowPlayingInfo) -> [String]? {
        switch command {
        case .togglePlayPause: return ["send", "2"]
        case .next: return ["send", "4"]
        case .previous: return ["send", "5"]
        case .seek(let seconds):
            guard let value = NowPlayingTiming.position(seconds),
                  let micros = Int(exactly: (min(value, actual.playableDuration ?? value) * 1_000_000).rounded(.towardZero)) else { return nil }
            return ["seek", "\(micros)"]
        case .shuffle(let on): return ["shuffle", on ? "3" : "1"]
        case .repeatMode(let mode): return (1...3).contains(mode) ? ["repeat", "\(mode)"] : nil
        }
    }

    private func terminateCommand(_ id: UUID) {
        guard let commandChild, commandChild.id == id, commandForce == nil else { return }
        commandTimeout?.cancel(); commandTimeout = nil
        commandChild.child.terminate(force: false)
        let work = DispatchWorkItem { [weak self] in
            guard let self, let current = self.commandChild, current.id == id else { return }
            current.child.terminate(force: true)
        }
        commandForce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + terminateGrace, execute: work)
    }

    private func commandEnded(_ id: UUID) {
        guard commandChild?.id == id else { return }
        commandChild = nil
        commandTimeout?.cancel(); commandTimeout = nil
        commandForce?.cancel(); commandForce = nil
    }

    /// Finds the bundled helper or the existing development build; no lookup
    /// outside the previously supported locations.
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

/// Parsing happens synchronously on the pipe reader, not an unbounded queue.
/// Only a bounded partial line, known fields and one latest publication survive.
final class BoundedAdapterStreamParser: @unchecked Sendable {
    struct Output { let info: NowPlayingInfo?; let artwork: Data? }
    static let maxLineBytes = 4 * 1024 * 1024
    static let maxArtworkBytes = 2 * 1024 * 1024
    private static let maxEncodedArtwork = 4 * ((maxArtworkBytes + 2) / 3)
    // The pipe reader owns parse state. The main actor only takes the tiny
    // publication lock; it never waits behind JSON or image decoding.
    private let parseLock = NSLock()
    private let publicationLock = NSLock()
    private var buffer = Data()
    private var discarding = false
    private var requiresFull = false
    private var invalidated = false
    private var state: [String: Any] = [:]
    private var lastArtwork: String?
    private var artwork: Data?
    private var lastInfo: NowPlayingInfo?
    private var pending: Output?
    private var publishedCurrent: NowPlayingInfo?
    private var scheduled = false
    private let lineLimit: Int

    init(lineLimit: Int = BoundedAdapterStreamParser.maxLineBytes) { self.lineLimit = max(1, lineLimit) }

    /// True only when the caller should schedule a publication. Further chunks
    /// coalesce while the main actor is busy; artwork changes are preserved.
    func feed(_ data: Data) -> Bool {
        parseLock.withLock {
            guard publicationLock.withLock({ !invalidated }) else { return false }
            var start = data.startIndex
            while start < data.endIndex {
                let newline = data[start...].firstIndex(of: 10)
                let end = newline ?? data.endIndex
                let count = data.distance(from: start, to: end)
                if !discarding {
                    if count <= lineLimit - buffer.count {
                        buffer.append(contentsOf: data[start..<end])
                    } else {
                        buffer.removeAll(keepingCapacity: false)
                        discarding = true
                        lostFrame()
                    }
                }
                guard let newline else { break }
                if !discarding && !buffer.isEmpty { parseLine(buffer) }
                buffer.removeAll(keepingCapacity: true)
                discarding = false
                start = data.index(after: newline)
            }
            return publicationLock.withLock {
                guard !invalidated, pending != nil, !scheduled else { return false }
                scheduled = true
                return true
            }
        }
    }

    func currentInfo() -> NowPlayingInfo? { publicationLock.withLock { invalidated ? nil : publishedCurrent } }

    func takeLatest() -> Output? {
        publicationLock.withLock {
            scheduled = false
            defer { pending = nil }
            return pending
        }
    }

    func invalidate() {
        // The generation is closed immediately without waiting for the pipe
        // reader. Its bounded parse storage dies with the retired child.
        publicationLock.withLock {
            invalidated = true
            pending = nil; publishedCurrent = nil; scheduled = false
        }
    }

    private func lostFrame() {
        requiresFull = true
        state.removeAll(); lastArtwork = nil; artwork = nil; lastInfo = nil
        publish(info: nil, artwork: Data())
    }

    private func parseLine(_ line: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let payload = object["payload"] as? [String: Any] else { lostFrame(); return }
        let diff = (object["diff"] as? Bool) == true
        guard !requiresFull || !diff else { return }
        if !diff { state.removeAll(); requiresFull = false }
        // Bound retained fields even when a long-lived helper sends diffs.
        let texts: Set<String> = ["title", "artist", "album", "bundleIdentifier", "parentApplicationBundleIdentifier", "uniqueIdentifier", "contentItemIdentifier"]
        let numbers: Set<String> = ["playing", "playbackRate", "durationMicros", "elapsedTimeMicros", "timestampEpochMicros", "shuffleMode", "repeatMode"]
        for (key, value) in payload {
            if texts.contains(key) {
                state[key] = (value as? String).flatMap { $0.utf8.count <= 4096 ? $0 : nil }
            } else if numbers.contains(key) {
                state[key] = (value as? NSNumber).flatMap { $0.doubleValue.isFinite ? $0 : nil }
            } else if key == "artworkData" {
                state[key] = (value as? String).flatMap { $0.utf8.count <= Self.maxEncodedArtwork ? $0 : nil }
            } else if key == "supportedCommands" {
                state[key] = (value as? [[String: Any]]).map { commands in
                    Array(commands.prefix(128)).compactMap { command -> [String: Any]? in
                        guard let id = command["id"] as? NSNumber else { return nil }
                        return ["id": id, "enabled": command["enabled"] as? Bool ?? true]
                    }
                }
            }
        }
        let info = NowPlayingParser.info(from: state)
        let encoded = state["artworkData"] as? String
        let artworkChanged = encoded != lastArtwork
        if artworkChanged {
            lastArtwork = encoded
            artwork = encoded.flatMap { Data(base64Encoded: $0) }
                .flatMap { $0.count <= Self.maxArtworkBytes ? ScriptedArtworkPolicy.normalized($0) : nil }
        }
        let trackChanged = lastInfo.flatMap { old in info.map { !$0.sameTrack(as: old) } } ?? true
        lastInfo = info
        let bytes: Data? = artworkChanged || trackChanged ? (artwork ?? Data()) : nil
        publish(info: info, artwork: bytes)
    }

    private func publish(info: NowPlayingInfo?, artwork: Data?) {
        publicationLock.withLock {
            guard !invalidated else { return }
            publishedCurrent = info
            pending = Output(info: info, artwork: artwork ?? pending?.artwork)
        }
    }
}
#endif
