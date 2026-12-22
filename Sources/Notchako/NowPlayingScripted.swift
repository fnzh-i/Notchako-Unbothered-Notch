import AppKit
import CoreServices

/// A music app Notchako can talk to with Apple Events (AppleScript), the
/// public, sandbox-friendly way. Used by the Mac App Store build.
enum ScriptedPlayer: CaseIterable, Sendable {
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
        return wrap("set s to character id 31\n" + body, fallback: "return \"\"")
    }

    /// Music hands over the artwork bytes; Spotify gives a URL instead (see `parse`).
    var artworkScript: String? {
        switch self {
        case .music:
            wrap("return raw data of artwork 1 of current track", fallback: "return missing value")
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
        return wrap(line, fallback: "return")
    }

    /// Wraps a script so a busy app can't freeze the notch, and errors stay quiet.
    private func wrap(_ body: String, fallback: String) -> String {
        """
        tell application id "\(bundleID)"
            with timeout of 2 seconds
                try
                    \(body.replacingOccurrences(of: "\n", with: "\n            "))
                on error
                    \(fallback)
                end try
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
        guard f.count >= expected, !f[0].isEmpty else { return nil }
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
            supportedCommands: [6, 7]
        )
        let artworkURL = self == .spotify ? URL(string: f[9]).flatMap { $0.scheme == "https" ? $0 : nil } : nil
        return ScriptedTrack(info: info, trackID: f[8].isEmpty ? f[0] + f[1] : f[8], artworkURL: artworkURL)
    }
}

/// One reading of a music app.
struct ScriptedTrack: Equatable {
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
        return a != b || trackID != other.trackID || drift > 1.5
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

/// Mac App Store source: follows Apple Music and Spotify. Each app posts a
/// notification on every change, and a slow timer catches anything missed.
/// Apps are only asked for anything while they are already running, so
/// Notchako never launches them by itself.
@MainActor
final class ScriptedNowPlaying: NowPlayingSource {
    let isAvailable = true

    var supportedApps: String {
        if !denied.isEmpty {
            return "Allow Notchako in System Settings → Privacy & Security → Automation to show your music."
        }
        return "Works with Apple Music and Spotify."
    }

    private var update: (@MainActor (NowPlayingInfo?, Data?) -> Void)?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var timer: Timer?
    private var shown: ScriptedTrack?
    private var generation: UInt64 = 0
    private var scripts: [String: NSAppleScript] = [:]
    private var allowed: Set<String> = []
    private var denied: Set<String> = []
    private var asking: Set<String> = []
    private let permissionCheck: @Sendable (String, Bool) -> OSStatus

    init(permissionCheck: @escaping @Sendable (String, Bool) -> OSStatus = {
        ScriptedNowPlaying.permission(for: $0, ask: $1)
    }) {
        self.permissionCheck = permissionCheck
    }

    func start(_ update: @escaping @MainActor (NowPlayingInfo?, Data?) -> Void) {
        self.update = update
        guard timer == nil else { return }
        generation &+= 1
        asking.removeAll()
        let distributed = DistributedNotificationCenter.default()
        for player in ScriptedPlayer.allCases {
            let token = distributed.addObserver(forName: .init(player.changeNotification), object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { [weak self] in self?.refresh() }
            }
            observers.append((distributed, token))
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let token = workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { [weak self] in self?.refresh() }
            }
            observers.append((workspace, token))
        }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in self?.refresh() }
        }
        refresh()
    }

    func stop() {
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        timer?.invalidate()
        timer = nil
        update = nil
        generation &+= 1
        asking.removeAll()
        shown = nil
    }

    func send(_ command: PlayerCommand, current: NowPlayingInfo?) {
        guard update != nil, let player = ScriptedPlayer.allCases.first(where: { $0.bundleID == current?.bundleID }),
              isRunning(player), allowed.contains(player.bundleID) else { return }
        _ = run(player.commandScript(command))
        let generation = self.generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.generation == generation else { return }
            self.refresh()
        }
    }

    // MARK: Reading

    private func refresh() {
        guard update != nil else { return }
        let tracks = ScriptedPlayer.allCases.compactMap { player -> ScriptedTrack? in
            guard isRunning(player), canAsk(player),
                  let text = run(player.stateScript)?.stringValue else { return nil }
            return player.parse(text)
        }
        let next = ScriptedTrack.pick(tracks, current: shown?.info.bundleID)
        guard next?.differs(from: shown) ?? (shown != nil) else { return }
        let songChanged = next?.trackID != shown?.trackID || next?.info.bundleID != shown?.info.bundleID
        shown = next
        guard let next else {
            update?(nil, nil)
            return
        }
        guard songChanged else {
            update?(next.info, nil)
            return
        }
        // New song: clear the old cover, then load the new one.
        update?(next.info, Data())
        loadArtwork(for: next)
    }

    private func loadArtwork(for track: ScriptedTrack) {
        guard let player = ScriptedPlayer.allCases.first(where: { $0.bundleID == track.info.bundleID }) else { return }
        if let script = player.artworkScript {
            if let data = run(script)?.data, !data.isEmpty { update?(track.info, data) }
            return
        }
        guard let url = track.artworkURL else { return }
        let id = track.trackID
        let bundle = track.info.bundleID
        let generation = self.generation
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == generation, let shown = self.shown,
                      shown.trackID == id, shown.info.bundleID == bundle else { return }
                self.update?(shown.info, data)
            }
        }.resume()
    }

    // MARK: Apple Events

    private func isRunning(_ player: ScriptedPlayer) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID).isEmpty
    }

    /// macOS asks once per app ("Notchako wants to control Spotify"). The
    /// Both permission preflight and consent can block inside Apple Events.
    /// Keep both off the main thread so the notch remains responsive.
    func canAsk(_ player: ScriptedPlayer) -> Bool {
        let id = player.bundleID
        if allowed.contains(id) { return true }
        if denied.contains(id) || asking.contains(id) { return false }
        asking.insert(id)
        let check = permissionCheck
        let generation = self.generation
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let status = check(id, false)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == generation else { return }
                if status == OSStatus(errAEEventWouldRequireUserConsent) {
                    // Never start consent based on a preflight from a stopped source.
                    guard self.update != nil else { self.asking.remove(id); return }
                    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                        let result = check(id, true)
                        DispatchQueue.main.async { [weak self] in
                            self?.finishPermission(id, result: result, asked: true, generation: generation)
                        }
                    }
                } else {
                    self.finishPermission(id, result: status, asked: false, generation: generation)
                }
            }
        }
        return false
    }

    private func finishPermission(_ id: String, result: OSStatus, asked: Bool, generation: UInt64) {
        guard self.generation == generation else { return }
        asking.remove(id)
        if result == noErr {
            allowed.insert(id)
            refresh()
        } else if asked || result == OSStatus(errAEEventNotPermitted) {
            denied.insert(id)
        }
    }

    nonisolated private static func permission(for bundleID: String, ask: Bool) -> OSStatus {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let desc = target.aeDesc else { return OSStatus(procNotFound) }
        return AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
    }

    private func run(_ source: String) -> NSAppleEventDescriptor? {
        let script = scripts[source] ?? NSAppleScript(source: source)
        scripts[source] = script
        var error: NSDictionary?
        let result = script?.executeAndReturnError(&error)
        return error == nil ? result : nil
    }
}
