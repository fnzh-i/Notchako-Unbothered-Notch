import AppKit
import Testing
@testable import Notchako

@MainActor
private final class ControlledMusicSource: NowPlayingSource {
    let isAvailable = true
    let supportedApps = "fixture"
    var updates: [(@MainActor (NowPlayingInfo?, Data?) -> Void)] = []
    var commands: [PlayerCommand] = []
    func start(_ update: @escaping @MainActor (NowPlayingInfo?, Data?) -> Void) { updates.append(update) }
    func stop() {}
    func send(_ command: PlayerCommand, current: NowPlayingInfo?) { commands.append(command) }
}

@MainActor
@Suite struct NowPlayingLifecycleTests {
    func track(_ title: String) -> NowPlayingInfo {
        NowPlayingInfo(title: title, artist: "artist", album: "album", bundleID: "example.player", appBundleID: "example.player", playing: true, rate: 1, supportedCommands: [])
    }
    @Test func oldArtworkClearsButPositionUpdateKeepsIt() throws {
        let source = ControlledMusicSource()
        let controller = NowPlayingController(source: source)
        controller.start()
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let data = try #require(rep.representation(using: .png, properties: [:]))
        let first = track("one")
        source.updates[0](first, data)
        #expect(controller.artwork != nil)
        var position = first
        position.elapsed = 17
        source.updates[0](position, nil)
        #expect(controller.artwork != nil)
        source.updates[0](track("two"), nil)
        #expect(controller.artwork == nil)
        #expect(controller.artworkAccent == nil)
        source.updates[0](track("two"), data)
        #expect(controller.artwork != nil)
        source.updates[0](nil, data)
        #expect(controller.artwork == nil)
    }
    @Test func callbacksFromStoppedSessionsAndInvalidSeeksAreIgnored() {
        let source = ControlledMusicSource()
        let controller = NowPlayingController(source: source)
        controller.start()
        source.updates[0](track("old"), nil)
        controller.stop()
        source.updates[0](track("late"), nil)
        #expect(controller.info == nil)
        controller.start()
        source.updates[0](track("stale"), nil)
        #expect(controller.info == nil)
        source.updates[1](track("new"), nil)
        #expect(controller.info?.title == "new")
        controller.seek(to: .nan)
        controller.seek(to: -.infinity)
        controller.seek(to: -3)
        #expect(source.commands.isEmpty)
        controller.seek(to: 4)
        #expect(source.commands == [.seek(4)])
    }
}
