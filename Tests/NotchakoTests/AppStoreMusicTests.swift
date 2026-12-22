import AppKit
import Foundation
import CoreServices
import os
import Testing
@testable import Notchako

/// The Mac App Store build's music source (Apple Music and Spotify via Apple Events).
@Suite struct AppStoreMusicTests {
    @MainActor @Test func permissionPreflightDoesNotBlockTheUI() {
        let began = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let source = ScriptedNowPlaying { _, ask in
            #expect(!Thread.isMainThread)
            #expect(!ask)
            began.signal()
            _ = release.wait(timeout: .now() + 2)
            return OSStatus(errAEEventNotPermitted)
        }
        let start = Date()
        #expect(!source.canAsk(.spotify))
        #expect(Date().timeIntervalSince(start) < 1)
        #expect(began.wait(timeout: .now() + 1) == .success)
        // An in-flight check must not schedule another permission request.
        #expect(!source.canAsk(.spotify))
    }

    @MainActor @Test func stoppedPermissionPreflightDoesNotRequestConsent() async {
        let began = OSAllocatedUnfairLock(initialState: false)
        let finish = DispatchSemaphore(value: 0)
        let asked = OSAllocatedUnfairLock(initialState: false)
        let source = ScriptedNowPlaying { _, ask in
            if ask { asked.withLock { $0 = true }; return noErr }
            began.withLock { $0 = true }
            _ = finish.wait(timeout: .now() + 2)
            return OSStatus(errAEEventWouldRequireUserConsent)
        }
        #expect(!source.canAsk(.spotify))
        for _ in 0..<100 {
            if began.withLock({ $0 }) { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(began.withLock { $0 })
        source.stop()
        finish.signal()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(asked.withLock { !$0 })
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
