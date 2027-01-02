import AppKit
import CoreServices
import ImageIO
import UniformTypeIdentifiers

/// A music app Notchako can talk to with Apple Events (AppleScript), the
/// public, sandbox-friendly way. Used by the Mac App Store build.
enum ScriptedPlayer: CaseIterable, Sendable {
    static let commandSuccess = "notchako-command-ok"
    case music, spotify

    var bundleID: String {
        switch self {
        case .music: "com.apple.Music"
        case .spotify: "com.spotify.client"
        }
    }

    /// Posted by the app whenever playback changes, so the notch updates instantly.
    var changeNotification: String {
        switch self {
        case .music: "com.apple.Music.playerInfo"
        case .spotify: "com.spotify.client.PlaybackStateChanged"
        }
    }

    /// Fields are separated by ASCII 31 (unit separator), which never shows up in titles.
    static let separator: Character = "\u{1F}"

    /// Returns "" when nothing is loaded, otherwise the fields `parse` expects.
    var stateScript: String {
        let body: String
        switch self {
        case .music:
            body = """
                if player state is stopped then return ""
                set t to current track
                return (name of t) & s & (artist of t) & s & (album of t) & s & (player state as text) & s ¬
                    & (player position as text) & s & (duration of t as text) & s & (shuffle enabled as text) & s ¬
                    & (song repeat as text) & s & (persistent ID of t)
                """
        case .spotify:
            body = """
                if player state is stopped then return ""
                set t to current track
                return (name of t) & s & (artist of t) & s & (album of t) & s & (player state as text) & s ¬
                    & (player position as text) & s & ((duration of t) / 1000 as text) & s & (shuffling as text) & s ¬
                    & (repeating as text) & s & (id of t) & s & (artwork url of t)
                """
        }
        return wrap("set s to character id 31\n" + body)
    }

    /// Music hands over the artwork bytes; Spotify gives a URL instead (see `parse`).
    var artworkScript: String? {
        switch self {
        case .music:
            wrap("set t to current track\nreturn {persistent ID of t, raw data of artwork 1 of t}")
        case .spotify:
            nil
        }
    }

    func commandScript(_ command: PlayerCommand) -> String {
        let line: String
        switch command {
        case .togglePlayPause: line = "playpause"
        case .next: line = "next track"
        case .previous: line = "previous track"
        case .seek(let seconds): line = "set player position to \(Self.number(seconds))"
        case .shuffle(let on):
            line = self == .music ? "set shuffle enabled to \(on)" : "set shuffling to \(on)"
        case .repeatMode(let mode):
            if self == .music {
                line = "set song repeat to " + (mode == 2 ? "one" : mode == 3 ? "all" : "off")
            } else {
                line = "set repeating to \(mode != 1)"
            }
        }
        return wrap(line + "\nreturn \"\(Self.commandSuccess)\"")
    }

    /// Timeout each Apple Event. Errors propagate to the worker; a failed
    /// reading is distinct from the explicit empty "stopped" response.
    private func wrap(_ body: String) -> String {
        """
        if application id "\(bundleID)" is not running then return missing value
        tell application id "\(bundleID)"
            with timeout of 2 seconds
                \(body.replacingOccurrences(of: "\n", with: "\n        "))
            end timeout
        end tell
        """
    }

    /// AppleScript-safe number with a dot, whatever the Mac's region is.
    static func number(_ value: Double) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), max(value, 0))
    }

    /// Turns the state script's output into Now Playing info (unit tested).
    func parse(_ output: String, at now: Date = .now) -> ScriptedTrack? {
        let f = output.split(separator: Self.separator, omittingEmptySubsequences: false).map(String.init)
        let expected = self == .music ? 9 : 10
        guard f.count == expected, !f[0].isEmpty, ["playing", "paused"].contains(f[3]) else { return nil }
        func seconds(_ text: String) -> Double? {
            Double(text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
        }
        let shuffle = f[6] == "true"
        let repeatMode: Int
        if self == .music {
            repeatMode = f[7] == "one" ? 2 : f[7] == "all" ? 3 : 1
        } else {
            repeatMode = f[7] == "true" ? 3 : 1
        }
        let trackID = f[8].isEmpty ? [f[0], f[1], f[2]].joined(separator: "\u{1F}") : f[8]
        let info = NowPlayingInfo(
            title: f[0],
            artist: f[1],
            album: f[2],
            bundleID: bundleID,
            appBundleID: bundleID,
            playing: f[3] == "playing",
            rate: 1,
            duration: NowPlayingTiming.duration(seconds(f[5])),
            elapsed: NowPlayingTiming.position(seconds(f[4])),
            timestamp: now,
            shuffleMode: shuffle ? 3 : 1,
            repeatMode: repeatMode,
            supportedCommands: [6, 7], sourceTrackID: f[8].isEmpty ? nil : trackID
        )
        let artworkURL = self == .spotify ? URL(string: f[9]).flatMap { ScriptedArtworkPolicy.allows($0) ? $0 : nil } : nil
        return ScriptedTrack(info: info, trackID: trackID, artworkURL: artworkURL)
    }
}

/// One reading of a music app.
struct ScriptedTrack: Equatable, @unchecked Sendable {
    var info: NowPlayingInfo
    /// Changes when the song changes (used to refetch artwork).
    var trackID: String
    var artworkURL: URL?

    /// True when the notch would look different (ignores normal clock drift).
    func differs(from other: ScriptedTrack?, at now: Date = .now) -> Bool {
        guard let other else { return true }
        var a = info, b = other.info
        let drift = abs((a.elapsed(at: now) ?? 0) - (b.elapsed(at: now) ?? 0))
        a.elapsed = nil; a.timestamp = nil
        b.elapsed = nil; b.timestamp = nil
        return a != b || trackID != other.trackID || artworkURL != other.artworkURL || drift > 1.5
    }

    /// Picks what the notch shows when several apps have music: something
    /// playing wins, and the app already shown wins a tie.
    static func pick(_ tracks: [ScriptedTrack], current: String?) -> ScriptedTrack? {
        let playing = tracks.filter(\.info.playing)
        if let same = playing.first(where: { $0.info.bundleID == current }) { return same }
        if let first = playing.first { return first }
        if let same = tracks.first(where: { $0.info.bundleID == current }) { return same }
        return tracks.first
    }
}

/// Values crossing the serial worker boundary contain only copied metadata,
/// never NSAppleScript or NSAppleEventDescriptor objects.
struct ScriptedExecution: Sendable {
    var text: String? = nil
    var artworkID: String? = nil
    var data: Data? = nil
    var error: OSStatus? = nil
}

final class ScriptedRunToken: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true
    var active: Bool { lock.lock(); defer { lock.unlock() }; return valid }
    func cancel() { lock.lock(); valid = false; lock.unlock() }
}

/// Explicit consent is bound to a running process, not merely a bundle ID.
/// PID plus launch date also distinguishes a reused PID when macOS supplies it.
struct ScriptedProcessIdentity: Equatable, Sendable {
    let pid: Int32
    let launchDate: Date?
}

/// macOS AppleScript objects are created, executed, and destroyed on a single
/// serial worker. There is no unbounded cache of dynamic seek script strings.
private final class ScriptedWorker: @unchecked Sendable {
    let queue = DispatchQueue(label: "notchako.scripted-music", qos: .userInitiated)
    let execute: (String) -> ScriptedExecution
    let identity: (ScriptedPlayer) -> ScriptedProcessIdentity?
    let permission: @Sendable (String, ScriptedProcessIdentity, Bool) -> OSStatus

    init(execute: @escaping (String) -> ScriptedExecution, identity: @escaping (ScriptedPlayer) -> ScriptedProcessIdentity?,
         permission: @escaping @Sendable (String, ScriptedProcessIdentity, Bool) -> OSStatus) {
        self.execute = execute; self.identity = identity; self.permission = permission
    }

    static func liveIdentity(_ player: ScriptedPlayer) -> ScriptedProcessIdentity? {
        NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID)
            .filter { !$0.isTerminated }.sorted { $0.processIdentifier < $1.processIdentifier }.first.map {
                ScriptedProcessIdentity(pid: $0.processIdentifier, launchDate: $0.launchDate)
            }
    }

    static func liveExecute(_ source: String) -> ScriptedExecution {
        let script = NSAppleScript(source: source)
        var error: NSDictionary?
        let result = script?.executeAndReturnError(&error)
        if let error { return ScriptedExecution(error: (error["NSAppleScriptErrorNumber"] as? NSNumber)?.int32Value ?? -1) }
        guard let result else { return ScriptedExecution(error: -1) }
        if result.numberOfItems == 2 {
            let data = result.atIndex(2)?.data
            return ScriptedExecution(artworkID: result.atIndex(1)?.stringValue,
                                     data: data.flatMap { ScriptedArtworkPolicy.normalized($0) })
        }
        return ScriptedExecution(text: result.stringValue)
    }
}

@MainActor final class ScriptedNowPlaying: NowPlayingSource {
    let isAvailable = true
    private enum Permission { case unknown, checking, allowed, needsConsent, denied, unavailable }
    private enum Reading: Sendable { case stopped, failed(OSStatus?, ScriptedProcessIdentity), track(ScriptedTrack, ScriptedProcessIdentity) }
    private struct PendingCommand: @unchecked Sendable {
        let player: ScriptedPlayer
        let trackID: String
        let process: ScriptedProcessIdentity
        let command: PlayerCommand
    }
    private struct ArtworkKey: Hashable { let bundle: String; let track: String; let url: URL? }

    private let worker: ScriptedWorker
    private let fetchArtwork: @Sendable (URL) async -> Data?
    private var token: ScriptedRunToken?
    // Busy is deliberately not reset on stop: a started Apple Event can't be
    // recalled, and no next job is queued until its completion returns.
    private var workerBusy = false
    private var update: (@MainActor (NowPlayingInfo?, Data?) -> Void)?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var timer: Timer?
    private var permissions: [ScriptedPlayer: Permission] = [:]
    private var permissionOwners: [ScriptedPlayer: ScriptedProcessIdentity] = [:]
    private var retryTargets: [ScriptedPlayer: ScriptedProcessIdentity] = [:]
    private var tracks: [ScriptedPlayer: ScriptedTrack] = [:]
    private var shown: ScriptedTrack?
    private var pendingRefresh = false
    private var confirmRefresh = false
    private var confirmationWaiting = false
    private var commands: [PendingCommand] = []
    private var artworkPending: ScriptedTrack?
    private var artworkTask: Task<Void, Never>?
    private var artworkCache: [(ArtworkKey, Data)] = []
    private var artworkEpoch: UInt64 = 0
    private var readingFailed = false
    private var commandFailed = false
    static let commandLimit = 8

    var canRetryPermissions: Bool { permissions.values.contains { $0 == .needsConsent || $0 == .denied || $0 == .unavailable } }
    var supportedApps: String {
        if permissions.values.contains(.denied) { return "Allow Notchako in System Settings → Privacy & Security → Automation, then retry music access." }
        if permissions.values.contains(.needsConsent) { return "Music access needs your permission. Choose Retry music access to continue." }
        if permissions.values.contains(.unavailable) { return "Music access could not be checked. Retry music access when the player is running." }
        if commandFailed { return "The player did not confirm the last control. Showing its last reported state." }
        if readingFailed { return "Music status is temporarily unavailable. Showing the last reported state." }
        return "Works with Apple Music and Spotify."
    }

    init(permissionCheck: (@Sendable (String, Bool) -> OSStatus)? = nil,
         running: ((ScriptedPlayer) -> Bool)? = nil,
         runningIdentity: ((ScriptedPlayer) -> ScriptedProcessIdentity?)? = nil,
         execute: @escaping (String) -> ScriptedExecution = { ScriptedWorker.liveExecute($0) },
         fetchArtwork: @escaping @Sendable (URL) async -> Data? = { await ScriptedArtworkPolicy.load($0) }) {
        let identity: (ScriptedPlayer) -> ScriptedProcessIdentity?
        if let runningIdentity { identity = runningIdentity }
        else if let running { identity = { running($0) ? ScriptedProcessIdentity(pid: 1, launchDate: nil) : nil } }
        else { identity = ScriptedWorker.liveIdentity }
        worker = ScriptedWorker(execute: execute, identity: identity, permission: { bundle, process, ask in
            if let permissionCheck { return permissionCheck(bundle, ask) }
            return ScriptedNowPlaying.permission(for: process, ask: ask)
        })
        self.fetchArtwork = fetchArtwork
    }

    func start(_ update: @escaping @MainActor (NowPlayingInfo?, Data?) -> Void) {
        self.update = update
        guard token == nil else { return }
        token = ScriptedRunToken()
        permissions.removeAll(); permissionOwners.removeAll(); tracks.removeAll(); retryTargets.removeAll()
        readingFailed = false; commandFailed = false
        let distributed = DistributedNotificationCenter.default()
        for player in ScriptedPlayer.allCases {
            let observer = distributed.addObserver(forName: .init(player.changeNotification), object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { [weak self] in self?.requestRefresh() }
            }
            observers.append((distributed, observer))
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let observer = workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { [weak self] in self?.requestRefresh() }
            }
            observers.append((workspace, observer))
        }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in self?.requestRefresh() }
        }
        requestRefresh()
    }

    func stop() {
        token?.cancel(); token = nil
        for (center, observer) in observers { center.removeObserver(observer) }
        observers.removeAll(); timer?.invalidate(); timer = nil
        update = nil; shown = nil; commands.removeAll(); pendingRefresh = false; confirmRefresh = false; confirmationWaiting = false
        retryTargets.removeAll(); permissions.removeAll(); permissionOwners.removeAll(); tracks.removeAll()
        artworkPending = nil; artworkEpoch &+= 1; artworkTask?.cancel(); artworkTask = nil; artworkCache.removeAll()
        commandFailed = false; readingFailed = false
    }

    func retryPermissions() {
        guard token != nil else { return }
        for player in ScriptedPlayer.allCases {
            if let process = worker.identity(player), permissions[player] != .allowed || permissionOwners[player] != process {
                retryTargets[player] = process
            }
        }
        pendingRefresh = true; pump()
    }

    func send(_ command: PlayerCommand, current: NowPlayingInfo?) {
        guard token != nil, let shown, shown.info.sourceTrackID != nil, let current, current.sourceTrackID == shown.info.sourceTrackID, current.sameTrack(as: shown.info),
              let player = ScriptedPlayer.allCases.first(where: { $0.bundleID == shown.info.bundleID }),
              let process = worker.identity(player), permissionOwners[player] == process, permissions[player] == .allowed else { return }
        if case .seek(let value) = command, NowPlayingTiming.position(value) == nil { return }
        if case .repeatMode(let mode) = command, !(1...3).contains(mode) { return }
        let next = PendingCommand(player: player, trackID: shown.trackID, process: process, command: command)
        if case .seek = command, let last = commands.last, last.player == player, last.trackID == shown.trackID, last.process == process,
           case .seek = last.command { commands[commands.count - 1] = next }
        else if commands.count < Self.commandLimit { commands.append(next) }
        else { commandFailed = true; update?(shown.info, nil); return }
        pump()
    }

    /// Exposed internally for deterministic notification-burst fixtures.
    func requestRefresh() {
        guard token != nil else { return }
        pendingRefresh = true; pump()
    }

    private func synchronizeProcesses() {
        var changed = false
        for player in ScriptedPlayer.allCases {
            let process = worker.identity(player)
            if let retry = retryTargets[player], retry != process { retryTargets[player] = nil }
            if permissionOwners[player] != process {
                permissionOwners[player] = process
                permissions[player] = nil
                if tracks.removeValue(forKey: player) != nil { changed = true }
            }
        }
        if changed { apply([:], force: true) }
    }

    private func pump() {
        guard let token, token.active, !workerBusy, !confirmationWaiting else { return }
        synchronizeProcesses()
        // Silent preflight only. Consent is tied to the exact process present
        // when the user pressed Retry, and never follows a relaunch.
        if let player = ScriptedPlayer.allCases.first(where: { permissionOwners[$0] != nil && (retryTargets[$0] != nil || permissions[$0] == nil || permissions[$0] == .unknown) }),
           let process = permissionOwners[player] {
            let explicit = retryTargets.removeValue(forKey: player) == process
            permissions[player] = .checking
            perform(token, work: { worker, token -> OSStatus in
                guard token.active, worker.identity(player) == process else { return OSStatus(procNotFound) }
                let preflight = worker.permission(player.bundleID, process, false)
                if explicit, preflight == OSStatus(errAEEventWouldRequireUserConsent), token.active, worker.identity(player) == process {
                    return worker.permission(player.bundleID, process, true)
                }
                return preflight
            }, then: { [weak self] status in
                guard let self else { return }
                guard self.worker.identity(player) == process else {
                    self.permissions[player] = nil; self.permissionOwners[player] = nil
                    self.pendingRefresh = true; return
                }
                switch status {
                case noErr: self.permissions[player] = .allowed
                case OSStatus(errAEEventWouldRequireUserConsent): self.permissions[player] = .needsConsent
                case OSStatus(errAEEventNotPermitted): self.permissions[player] = .denied
                default: self.permissions[player] = .unavailable
                }
                self.pendingRefresh = true
                self.update?(self.shown?.info, nil)
            }); return
        }
        if confirmRefresh || (pendingRefresh && commands.isEmpty) {
            let force = confirmRefresh
            confirmRefresh = false; pendingRefresh = false
            let authorized = permissionOwners.filter { permissions[$0.key] == .allowed }
            perform(token, work: { worker, token -> [ScriptedPlayer: Reading] in
                var values: [ScriptedPlayer: Reading] = [:]
                for player in ScriptedPlayer.allCases {
                    guard token.active else { break }
                    guard let process = worker.identity(player) else { values[player] = .stopped; continue }
                    guard authorized[player] == process else { continue }
                    let result = worker.execute(player.stateScript)
                    guard worker.identity(player) == process else { values[player] = .stopped; continue }
                    if let error = result.error { values[player] = .failed(error, process) }
                    else if result.text == "" { values[player] = .stopped }
                    else if let text = result.text, let track = player.parse(text) { values[player] = .track(track, process) }
                    else { values[player] = .failed(nil, process) }
                }
                return values
            }, then: { [weak self] readings in self?.apply(readings, force: force) }); return
        }
        while !commands.isEmpty {
            let next = commands.removeFirst()
            guard let shown, shown.trackID == next.trackID, shown.info.bundleID == next.player.bundleID,
                  permissions[next.player] == .allowed, permissionOwners[next.player] == next.process else { continue }
            perform(token, work: { worker, token -> Bool in
                guard token.active, worker.identity(next.player) == next.process else { return false }
                // Refresh exact track identity on the worker immediately before
                // a command; never send a queued seek/control to a new song.
                let state = worker.execute(next.player.stateScript)
                guard token.active, state.error == nil, let text = state.text,
                      next.player.parse(text)?.trackID == next.trackID, worker.identity(next.player) == next.process else { return false }
                let result = worker.execute(next.player.commandScript(next.command))
                return result.error == nil && result.text == ScriptedPlayer.commandSuccess
            }, then: { [weak self] succeeded in
                guard let self else { return }
                self.commandFailed = !succeeded
                self.confirmationWaiting = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    guard let self, self.token === token, token.active else { return }
                    self.confirmationWaiting = false
                    self.confirmRefresh = true
                    self.pump()
                }
            }); return
        }
        if let track = artworkPending {
            artworkPending = nil
            guard let player = ScriptedPlayer.allCases.first(where: { $0.bundleID == track.info.bundleID }), let script = player.artworkScript else { return }
            let epoch = artworkEpoch
            guard let process = permissionOwners[player], permissions[player] == .allowed else { return }
            perform(token, work: { worker, token -> ScriptedExecution in
                guard token.active, worker.identity(player) == process else { return ScriptedExecution(error: -1) }
                return worker.execute(script)
            }, then: { [weak self] result in
                guard result.artworkID == track.trackID, let data = result.data else { return }
                self?.deliverArtwork(data, for: track, epoch: epoch)
            })
        }
    }

    private func perform<T: Sendable>(_ token: ScriptedRunToken, work: @escaping @Sendable (ScriptedWorker, ScriptedRunToken) -> T,
                            then: @escaping @MainActor @Sendable (T) -> Void) {
        workerBusy = true
        let worker = self.worker
        worker.queue.async { [weak self] in
            let result = token.active ? work(worker, token) : nil
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.workerBusy = false
                if self.token === token, token.active, let result { then(result) }
                self.pump()
            }
        }
    }

    private func apply(_ readings: [ScriptedPlayer: Reading], force: Bool) {
        let oldFailed = readingFailed
        readingFailed = false
        for (player, reading) in readings {
            switch reading {
            case .track(let track, let process):
                if worker.identity(player) == process { tracks[player] = track }
                else { tracks[player] = nil }
            case .stopped: tracks[player] = nil
                if worker.identity(player) == nil { permissions[player] = nil; permissionOwners[player] = nil; retryTargets[player] = nil }
            case .failed(let error, let process):
                guard worker.identity(player) == process else { tracks[player] = nil; continue }
                readingFailed = true
                if error == OSStatus(errAEEventNotPermitted) { permissions[player] = .denied; tracks[player] = nil }
            }
        }
        let ordered = ScriptedPlayer.allCases.compactMap { tracks[$0] }
        let next = ScriptedTrack.pick(ordered, current: shown?.info.bundleID)
        let changed = next?.differs(from: shown) ?? (shown != nil)
        let songChanged = next?.trackID != shown?.trackID || next?.info.bundleID != shown?.info.bundleID || next?.artworkURL != shown?.artworkURL
        // Always retain the newest genuine timing sample for later commands.
        shown = next
        if force || changed || oldFailed != readingFailed { update?(next?.info, songChanged ? Data() : nil) }
        guard songChanged else { return }
        artworkEpoch &+= 1; artworkPending = nil; artworkTask?.cancel(); artworkTask = nil
        if let next { loadArtwork(for: next) }
    }

    private func key(_ track: ScriptedTrack) -> ArtworkKey { ArtworkKey(bundle: track.info.bundleID, track: track.trackID, url: track.artworkURL) }
    private func loadArtwork(for track: ScriptedTrack) {
        if let cached = artworkCache.first(where: { $0.0 == key(track) })?.1 {
            deliverArtwork(cached, for: track, epoch: artworkEpoch); return
        }
        if track.info.bundleID == ScriptedPlayer.music.bundleID { artworkPending = track; return }
        guard let url = track.artworkURL else { return }
        let epoch = artworkEpoch, fetch = fetchArtwork
        artworkTask = Task { [weak self] in
            let data = await fetch(url)
            guard !Task.isCancelled, let data else { return }
            self?.deliverArtwork(data, for: track, epoch: epoch)
        }
    }

    private func deliverArtwork(_ data: Data, for track: ScriptedTrack, epoch: UInt64) {
        guard token != nil, epoch == artworkEpoch, let shown, key(shown) == key(track),
              !data.isEmpty, data.count <= ScriptedArtworkPolicy.maxBytes else { return }
        artworkCache.removeAll { $0.0 == key(track) }
        artworkCache.append((key(track), data))
        while artworkCache.count > 8 || artworkCache.reduce(0, { $0 + $1.1.count }) > 8 * 1024 * 1024 { artworkCache.removeFirst() }
        update?(shown.info, data)
    }

    nonisolated private static func permission(for process: ScriptedProcessIdentity, ask: Bool) -> OSStatus {
        let target = NSAppleEventDescriptor(processIdentifier: process.pid)
        guard let desc = target.aeDesc else { return OSStatus(procNotFound) }
        return AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
    }
}
