import AppKit
import Foundation
import CoreServices
import os
import Testing
@testable import Notchako

/// The Mac App Store build's music source (Apple Music and Spotify via Apple Events).
@Suite struct AppStoreMusicTests {
    @MainActor private func waitUntil(_ predicate: @escaping @MainActor () -> Bool, iterations: Int = 150) async -> Bool {
        for _ in 0..<iterations {
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return predicate()
    }

    @MainActor @Test func permissionPreflightDoesNotBlockUIAndConsentIsExplicit() async {
        let began = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let checks = OSAllocatedUnfairLock(initialState: [Bool]())
        let source = ScriptedNowPlaying(permissionCheck: { _, ask in
            #expect(!Thread.isMainThread)
            checks.withLock { $0.append(ask) }
            if ask { return noErr }
            began.withLock { $0 = true }
            _ = release.wait(timeout: .now() + 2)
            return OSStatus(errAEEventWouldRequireUserConsent)
        }, running: { $0 == .spotify }, execute: { _ in ScriptedExecution(text: "") })
        defer { source.stop() }
        let start = Date()
        source.start { _, _ in }
        #expect(Date().timeIntervalSince(start) < 0.5)
        #expect(await waitUntil { began.withLock { $0 } })
        for _ in 0..<100 { source.requestRefresh() }
        release.signal()
        #expect(await waitUntil { source.canRetryPermissions })
        #expect(checks.withLock { $0 } == [false])
        release.signal(); source.retryPermissions()
        #expect(await waitUntil { checks.withLock { $0.contains(true) } })
        #expect(checks.withLock { $0 } == [false, false, true])
    }

    @MainActor @Test func stoppedPermissionPreflightDoesNotRequestConsent() async {
        let began = OSAllocatedUnfairLock(initialState: false)
        let finish = DispatchSemaphore(value: 0)
        let asked = OSAllocatedUnfairLock(initialState: false)
        let source = ScriptedNowPlaying(permissionCheck: { _, ask in
            if ask { asked.withLock { $0 = true }; return noErr }
            began.withLock { $0 = true }
            _ = finish.wait(timeout: .now() + 2)
            return OSStatus(errAEEventWouldRequireUserConsent)
        }, running: { $0 == .spotify }, execute: { _ in ScriptedExecution(text: "") })
        source.start { _, _ in }
        #expect(await waitUntil { began.withLock { $0 } })
        source.retryPermissions()
        source.stop()
        finish.signal()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(asked.withLock { !$0 })
    }

    @MainActor @Test func explicitRetryCannotFollowSecondPlayerRelaunch() async {
        let initialMusic = ScriptedProcessIdentity(pid: 101, launchDate: Date(timeIntervalSince1970: 1))
        let initialSpotify = ScriptedProcessIdentity(pid: 102, launchDate: Date(timeIntervalSince1970: 1))
        let laterSpotify = ScriptedProcessIdentity(pid: 103, launchDate: Date(timeIntervalSince1970: 2))
        let processes = OSAllocatedUnfairLock(initialState: [.music: initialMusic, .spotify: initialSpotify] as [ScriptedPlayer: ScriptedProcessIdentity])
        let checks = OSAllocatedUnfairLock(initialState: [(String, Bool)]())
        let blockMusic = OSAllocatedUnfairLock(initialState: false)
        let entered = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        let source = ScriptedNowPlaying(permissionCheck: { bundle, ask in
            checks.withLock { $0.append((bundle, ask)) }
            if ask { return noErr }
            if bundle == ScriptedPlayer.music.bundleID, blockMusic.withLock({ $0 }) {
                entered.withLock { $0 = true }; _ = release.wait(timeout: .now() + 2)
            }
            return OSStatus(errAEEventWouldRequireUserConsent)
        }, runningIdentity: { player in processes.withLock { $0[player] } }, execute: { _ in ScriptedExecution(text: "") })
        defer { source.stop(); release.signal() }
        source.start { _, _ in }
        #expect(await waitUntil { checks.withLock { $0.count >= 2 } && source.canRetryPermissions })
        blockMusic.withLock { $0 = true }
        source.retryPermissions()
        #expect(await waitUntil { entered.withLock { $0 } })
        processes.withLock { $0[.spotify] = laterSpotify }
        release.signal()
        #expect(await waitUntil { checks.withLock { events in events.filter { $0.0 == ScriptedPlayer.spotify.bundleID && !$0.1 }.count >= 2 } })
        #expect(checks.withLock { events in events.contains { $0.0 == ScriptedPlayer.music.bundleID && $0.1 } })
        #expect(checks.withLock { events in !events.contains { $0.0 == ScriptedPlayer.spotify.bundleID && $0.1 } })
    }

    @MainActor @Test func explicitRetryDoesNotPromptRelaunchedTargetAfterBlockedPreflight() async {
        let initial = ScriptedProcessIdentity(pid: 201, launchDate: Date(timeIntervalSince1970: 1))
        let replacement = ScriptedProcessIdentity(pid: 201, launchDate: Date(timeIntervalSince1970: 2))
        let process = OSAllocatedUnfairLock(initialState: initial)
        let checks = OSAllocatedUnfairLock(initialState: [Bool]())
        let entered = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        let source = ScriptedNowPlaying(permissionCheck: { _, ask in
            let count = checks.withLock { $0.append(ask); return $0.count }
            if count == 2 { entered.withLock { $0 = true }; _ = release.wait(timeout: .now() + 2) }
            return OSStatus(errAEEventWouldRequireUserConsent)
        }, runningIdentity: { $0 == .spotify ? process.withLock { $0 } : nil }, execute: { _ in ScriptedExecution(text: "") })
        defer { source.stop(); release.signal() }
        source.start { _, _ in }
        #expect(await waitUntil { source.canRetryPermissions })
        source.retryPermissions()
        #expect(await waitUntil { entered.withLock { $0 } })
        process.withLock { $0 = replacement }; release.signal()
        #expect(await waitUntil { checks.withLock { $0.count >= 3 } })
        #expect(checks.withLock { $0 } == [false, false, false])
    }

    @MainActor @Test func missingCommandResultIsFailureNotSuccess() async {
        let state = fields("S", "A", "B", "paused", "1", "100", "false", "false", "id", "")
        let source = ScriptedNowPlaying(permissionCheck: { _, _ in noErr }, running: { $0 == .spotify }, execute: { script in
            if script.contains("playpause") { return ScriptedExecution() } // missing value, no AppleScript error
            return ScriptedExecution(text: state)
        })
        defer { source.stop() }
        var current: NowPlayingInfo?
        source.start { info, _ in current = info }
        #expect(await waitUntil { current != nil })
        source.send(.togglePlayPause, current: current)
        #expect(await waitUntil { source.supportedApps.contains("did not confirm") })
        #expect(current?.playing == false)
        #expect(ScriptedPlayer.spotify.commandScript(.togglePlayPause).contains(ScriptedPlayer.commandSuccess))
    }

    @MainActor @Test func refreshBurstIsCoalescedAndStoppedCallbacksCannotPublish() async {
        let entered = OSAllocatedUnfairLock(initialState: 0)
        let release = DispatchSemaphore(value: 0)
        let state = fields("S", "A", "B", "paused", "1", "100", "false", "false", "id", "")
        let source = ScriptedNowPlaying(permissionCheck: { _, _ in noErr }, running: { $0 == .spotify }, execute: { script in
            #expect(!Thread.isMainThread)
            let count = entered.withLock { $0 += 1; return $0 }
            if count == 1 { _ = release.wait(timeout: .now() + 2) }
            return ScriptedExecution(text: state)
        })
        var reports = 0
        source.start { info, _ in if info != nil { reports += 1 } }
        #expect(await waitUntil { entered.withLock { $0 } == 1 })
        for _ in 0..<300 { source.requestRefresh() }
        release.signal()
        #expect(await waitUntil { entered.withLock { $0 } >= 2 })
        try? await Task.sleep(for: .milliseconds(90))
        #expect(entered.withLock { $0 } == 2)
        #expect(reports == 1)
        source.stop()
        try? await Task.sleep(for: .milliseconds(90))
        #expect(reports == 1)
    }

    @MainActor @Test func failedAndUnchangedCommandsPublishActualStateAndCoalesceSeeks() async {
        let state = fields("S", "A", "B", "paused", "1", "100", "false", "false", "id", "")
        let commands = OSAllocatedUnfairLock(initialState: [String]())
        let entered = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        let source = ScriptedNowPlaying(permissionCheck: { _, _ in noErr }, running: { $0 == .spotify }, execute: { script in
            if script.contains("set player position") || script.contains("playpause") {
                commands.withLock { $0.append(script) }
                if script.contains("playpause") {
                    entered.withLock { $0 = true }
                    _ = release.wait(timeout: .now() + 2)
                    return ScriptedExecution(error: -1)
                }
                return ScriptedExecution(text: ScriptedPlayer.commandSuccess)
            }
            return ScriptedExecution(text: state)
        })
        defer { source.stop(); release.signal() }
        var reports: [NowPlayingInfo] = []
        source.start { info, _ in if let info { reports.append(info) } }
        #expect(await waitUntil { !reports.isEmpty })
        let current = reports[0]
        source.send(.togglePlayPause, current: current)
        #expect(await waitUntil { entered.withLock { $0 } })
        for value in 1...90 { source.send(.seek(Double(value)), current: current) }
        release.signal()
        #expect(await waitUntil { commands.withLock { $0.count == 2 } })
        #expect(await waitUntil { reports.count >= 3 })
        #expect(commands.withLock { $0.last?.contains("90.000") == true })
        #expect(reports.allSatisfy { !$0.playing && $0.elapsed == 1 })
    }

    @MainActor @Test func stoppedQueuedCommandDoesNotExecuteAndTrackChangeRejectsOldCommand() async {
        let first = fields("S", "A", "B", "paused", "1", "100", "false", "false", "id", "")
        let second = fields("New", "A", "B", "paused", "3", "100", "false", "false", "other", "")
        let state = OSAllocatedUnfairLock(initialState: first)
        let commands = OSAllocatedUnfairLock(initialState: [String]())
        let block = OSAllocatedUnfairLock(initialState: false)
        let entered = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        let source = ScriptedNowPlaying(permissionCheck: { _, _ in noErr }, running: { $0 == .spotify }, execute: { script in
            if script.contains("playpause") { commands.withLock { $0.append(script) }; return ScriptedExecution(text: ScriptedPlayer.commandSuccess) }
            if block.withLock({ $0 }) { entered.withLock { $0 = true }; _ = release.wait(timeout: .now() + 2) }
            return ScriptedExecution(text: state.withLock { $0 })
        })
        var current: NowPlayingInfo?
        source.start { current = $0; _ = $1 }
        #expect(await waitUntil { current != nil })
        let old = current
        block.withLock { $0 = true }; source.requestRefresh()
        #expect(await waitUntil { entered.withLock { $0 } })
        source.send(.togglePlayPause, current: old)
        source.stop(); block.withLock { $0 = false }; state.withLock { $0 = second }; release.signal()
        current = nil
        source.start { current = $0; _ = $1 }
        #expect(await waitUntil { current?.title == "New" })
        source.send(.togglePlayPause, current: old)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(commands.withLock { $0.isEmpty })
        source.stop()
    }

    @MainActor @Test func failedReadingKeepsLastConfirmedTrackButExplicitStoppedClearsIt() async {
        let state = fields("S", "A", "B", "paused", "1", "100", "false", "false", "id", "")
        let result = OSAllocatedUnfairLock(initialState: ScriptedExecution(text: state))
        let source = ScriptedNowPlaying(permissionCheck: { _, _ in noErr }, running: { $0 == .spotify }, execute: { _ in result.withLock { $0 } })
        defer { source.stop() }
        var current: NowPlayingInfo?, callbacks = 0
        source.start { info, _ in current = info; callbacks += 1 }
        #expect(await waitUntil { current != nil })
        let previous = current
        let beforeFailure = callbacks
        result.withLock { $0 = ScriptedExecution(error: -1) }
        source.requestRefresh()
        #expect(await waitUntil { callbacks > beforeFailure })
        #expect(current == previous)
        #expect(source.supportedApps.contains("temporarily unavailable"))
        result.withLock { $0 = ScriptedExecution(text: "") }
        source.requestRefresh()
        #expect(await waitUntil { current == nil })
    }

    @MainActor @Test func artworkFromEarlierTrackAndStoppedSourceCannotPublish() async {
        let first = fields("One", "A", "B", "paused", "1", "100", "false", "false", "one", "https://i.scdn.co/image/one")
        let second = fields("Two", "A", "B", "paused", "2", "100", "false", "false", "two", "https://i.scdn.co/image/two")
        let state = OSAllocatedUnfairLock(initialState: first)
        let pending = OSAllocatedUnfairLock(initialState: [URL: CheckedContinuation<Data?, Never>]())
        let source = ScriptedNowPlaying(permissionCheck: { _, _ in noErr }, running: { $0 == .spotify }, execute: { _ in ScriptedExecution(text: state.withLock { $0 }) }, fetchArtwork: { url in
            await withCheckedContinuation { continuation in pending.withLock { $0[url] = continuation } }
        })
        let one = URL(string: "https://i.scdn.co/image/one")!, two = URL(string: "https://i.scdn.co/image/two")!
        var art: [(String, Data)] = []
        source.start { info, data in if let info, let data, !data.isEmpty { art.append((info.title, data)) } }
        #expect(await waitUntil { pending.withLock { $0[one] != nil } })
        state.withLock { $0 = second }; source.requestRefresh()
        #expect(await waitUntil { pending.withLock { $0[two] != nil } })
        pending.withLock { $0.removeValue(forKey: one) }?.resume(returning: Data([1]))
        pending.withLock { $0.removeValue(forKey: two) }?.resume(returning: Data([2]))
        #expect(await waitUntil { art.count == 1 })
        #expect(art.first?.0 == "Two" && art.first?.1 == Data([2]))
        state.withLock { $0 = first }; source.requestRefresh()
        #expect(await waitUntil { pending.withLock { $0[one] != nil } })
        source.stop()
        pending.withLock { $0.removeValue(forKey: one) }?.resume(returning: Data([1]))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(art.count == 1)
    }

    @Test func artworkURLPolicyRejectsUnsafeTargets() {
        #expect(ScriptedArtworkPolicy.allows(URL(string: "https://i.scdn.co/image/abc")!))
        for url in ["https://localhost/image/abc", "https://127.0.0.1/image/abc", "https://i.scdn.co.evil.example/image/abc", "https://user:pw@i.scdn.co/image/abc", "https://i.scdn.co:444/image/abc", "http://i.scdn.co/image/abc", "https://i.scdn.co/other/abc", "https://i.scdn.co/image/abc?token=hidden"] {
            #expect(!ScriptedArtworkPolicy.allows(URL(string: url)!))
        }
        #expect(ScriptedArtworkPolicy.normalized(Data([0, 1, 2])) == nil)
        #expect(ScriptedArtworkPolicy.normalized(Data(repeating: 0, count: ScriptedArtworkPolicy.maxBytes + 1)) == nil)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        #expect(ScriptedArtworkPolicy.normalized(rep.representation(using: .png, properties: [:])!) != nil)
    }

    private func fields(_ parts: String...) -> String { parts.joined(separator: "\u{1F}") }

    @Test func parsesAppleMusic() throws {
        let now = Date()
        let track = try #require(ScriptedPlayer.music.parse(
            fields("Song", "Band", "Album", "playing", "83.5", "214", "true", "all", "ABC123"), at: now))
        #expect(track.info.title == "Song")
        #expect(track.info.artist == "Band")
        #expect(track.info.bundleID == "com.apple.Music")
        #expect(track.info.playing)
        #expect(track.info.elapsed == 83.5)
        #expect(track.info.duration == 214)
        #expect(track.info.shuffleOn)
        #expect(track.info.repeatMode == 3)
        #expect(track.trackID == "ABC123")
        #expect(track.artworkURL == nil)
    }

    @Test func parsesSpotifyWithCommaDecimalsAndArtwork() throws {
        let track = try #require(ScriptedPlayer.spotify.parse(
            fields("Song", "Band", "Album", "paused", "12,25", "180,5", "false", "true",
                   "spotify:track:1", "https://i.scdn.co/image/abc")))
        #expect(!track.info.playing)
        #expect(track.info.elapsed == 12.25)
        #expect(track.info.duration == 180.5)
        #expect(!track.info.shuffleOn)
        #expect(track.info.repeatMode == 3)
        #expect(track.artworkURL?.absoluteString == "https://i.scdn.co/image/abc")
    }

    @Test func rejectsEmptyOrBrokenOutput() {
        #expect(ScriptedPlayer.music.parse("") == nil)
        #expect(ScriptedPlayer.music.parse(fields("Song", "Band")) == nil)
        #expect(ScriptedPlayer.spotify.parse(fields("", "a", "b", "playing", "1", "2", "false", "false", "id", "")) == nil)
        // Only https artwork is fetched.
        let t = ScriptedPlayer.spotify.parse(fields("S", "A", "B", "playing", "1", "2", "false", "false", "id", "http://x"))
        #expect(t?.artworkURL == nil)
    }

    @Test func repeatModesMapBothWays() {
        #expect(ScriptedPlayer.music.parse(fields("S", "A", "B", "playing", "1", "2", "false", "one", "id"))?.info.repeatMode == 2)
        #expect(ScriptedPlayer.music.parse(fields("S", "A", "B", "playing", "1", "2", "false", "off", "id"))?.info.repeatMode == 1)
        #expect(ScriptedPlayer.music.commandScript(.repeatMode(2)).contains("set song repeat to one"))
        #expect(ScriptedPlayer.music.commandScript(.repeatMode(3)).contains("set song repeat to all"))
        #expect(ScriptedPlayer.spotify.commandScript(.repeatMode(1)).contains("set repeating to false"))
        // Spotify only has on/off, so the button toggles.
        let spotify = ScriptedPlayer.spotify.parse(fields("S", "A", "B", "playing", "1", "2", "false", "false", "id", ""))!
        #expect(NowPlayingParser.nextRepeatMode(for: spotify.info) == 3)
        let music = ScriptedPlayer.music.parse(fields("S", "A", "B", "playing", "1", "2", "false", "all", "id"))!
        #expect(NowPlayingParser.nextRepeatMode(for: music.info) == 2)
    }

    @Test func commandsUseDotDecimalsAndTargetTheRightApp() {
        let seek = ScriptedPlayer.spotify.commandScript(.seek(83.5))
        #expect(seek.contains("set player position to 83.500"))
        #expect(seek.contains(#"tell application id "com.spotify.client""#))
        #expect(ScriptedPlayer.music.commandScript(.shuffle(true)).contains("set shuffle enabled to true"))
        #expect(ScriptedPlayer.spotify.commandScript(.shuffle(false)).contains("set shuffling to false"))
        #expect(ScriptedPlayer.music.commandScript(.togglePlayPause).contains("playpause"))
        #expect(ScriptedPlayer.music.stateScript.contains("with timeout of 2 seconds"))
    }

    @Test func playingAppWinsAndCurrentAppWinsTies() {
        let music = ScriptedPlayer.music.parse(fields("M", "A", "B", "paused", "1", "2", "false", "off", "m"))!
        let spotify = ScriptedPlayer.spotify.parse(fields("S", "A", "B", "playing", "1", "2", "false", "false", "s", ""))!
        #expect(ScriptedTrack.pick([music, spotify], current: "com.apple.Music")?.info.title == "S")
        var musicPlaying = music
        musicPlaying.info.playing = true
        #expect(ScriptedTrack.pick([musicPlaying, spotify], current: "com.apple.Music")?.info.title == "M")
        #expect(ScriptedTrack.pick([music], current: nil)?.info.title == "M")
        #expect(ScriptedTrack.pick([], current: nil) == nil)
    }

    @Test func ignoresNormalClockDriftButNotJumps() {
        let start = Date()
        let a = ScriptedPlayer.music.parse(fields("M", "A", "B", "playing", "10", "200", "false", "off", "m"), at: start)!
        let later = ScriptedPlayer.music.parse(fields("M", "A", "B", "playing", "13", "200", "false", "off", "m"),
                                               at: start.addingTimeInterval(3))!
        #expect(!later.differs(from: a, at: start.addingTimeInterval(3)))
        let jumped = ScriptedPlayer.music.parse(fields("M", "A", "B", "playing", "90", "200", "false", "off", "m"),
                                                at: start.addingTimeInterval(3))!
        #expect(jumped.differs(from: a, at: start.addingTimeInterval(3)))
        #expect(a.differs(from: nil))
    }

    /// The scripts must be valid AppleScript (compiled against the real app dictionaries).
    @Test(arguments: ScriptedPlayer.allCases)
    @MainActor func scriptsCompile(player: ScriptedPlayer) throws {
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: player.bundleID) != nil else { return }
        var sources = [player.stateScript, player.commandScript(.togglePlayPause), player.commandScript(.seek(1)),
                       player.commandScript(.shuffle(true)), player.commandScript(.repeatMode(3))]
        if let art = player.artworkScript { sources.append(art) }
        for source in sources {
            var error: NSDictionary?
            let script = try #require(NSAppleScript(source: source))
            let compiled = script.compileAndReturnError(&error)
            let message = "\(player): \(error ?? [:])"
            #expect(compiled, "\(message)")
        }
    }
}
