import Foundation
import Testing
@testable import Notchako

@MainActor
private final class SeekTestSource: NowPlayingSource {
    let isAvailable = true
    let supportedApps = "Synthetic"
    var update: (@MainActor (NowPlayingInfo?, Data?) -> Void)?
    var commands: [(PlayerCommand, NowPlayingInfo?)] = []
    func start(_ update: @escaping @MainActor (NowPlayingInfo?, Data?) -> Void) { self.update = update }
    func stop() { update = nil }
    func send(_ command: PlayerCommand, current: NowPlayingInfo?) { commands.append((command, current)) }
}

@MainActor @Suite struct AccessibleSeekTests {
    private func track(id: String? = "original") -> NowPlayingInfo {
        NowPlayingInfo(title: "Identical song name", artist: "Artist", album: "Album",
                       bundleID: "fixture.player", appBundleID: "fixture.player",
                       playing: true, rate: 1, duration: 100, elapsed: 20,
                       supportedCommands: [], sourceTrackID: id)
    }

    @Test func keyboardAndVoiceOverStepBoundsAndTrackFenceUseAuthoritativeSource() {
        let source = SeekTestSource()
        let player = NowPlayingController(source: source)
        player.start()
        let expected = track()
        source.update?(expected, nil)
        let intent = MusicSeekIntent(track: expected)
        #expect(intent.adjustedFraction(elapsed: 20, step: 5) == 0.25)
        #expect(intent.adjustedFraction(elapsed: 2, step: -5) == 0)
        #expect(intent.adjustedFraction(elapsed: 98, step: 5) == 1)
        #expect(intent.adjustedFraction(elapsed: .nan, step: 5) == nil)
        intent.sendIfCurrent(fraction: 0.25, player: player)
        #expect(source.commands.map { $0.0 } == [.seek(25)])
        #expect(player.info?.elapsed == 20) // UI waits for source confirmation
        var moved = expected
        moved.elapsed = 25
        source.update?(moved, nil)
        intent.sendIfCurrent(fraction: 0.3, player: player)
        #expect(source.commands.map { $0.0 } == [.seek(25), .seek(30)])
        // Same title/artist/duration but a different exact track ID.
        source.update?(track(id: "replacement"), nil)
        intent.sendIfCurrent(fraction: 0.8, player: player)
        source.update?(track(id: nil), nil)
        intent.sendIfCurrent(fraction: 0.8, player: player)
        #expect(source.commands.count == 2)
        source.update?(nil, nil)
        intent.sendIfCurrent(fraction: 0.8, player: player)
        #expect(source.commands.count == 2)
        player.stop()
    }

    @Test func changedSourceDurationOrInvalidFractionIsNotSeekable() {
        let original = track()
        let intent = MusicSeekIntent(track: original)
        var changed = original
        changed.appBundleID = "other.player"
        #expect(intent.target(fraction: 0.5, current: changed) == nil)
        changed = original; changed.duration = 120
        #expect(intent.target(fraction: 0.5, current: changed) == nil)
        #expect(intent.target(fraction: .infinity, current: original) == nil)
        #expect(intent.target(fraction: -0.2, current: original) == 0)
        #expect(intent.target(fraction: 1.2, current: original) == 100)
    }
}

@Suite struct AccessibleWidgetPoliciesTests {
    @Test func reorderUsesStableIdentityAndStopsAtEdges() {
        let ids = ["one", "two", "three"]
        #expect(WidgetReorderTarget.index(id: "two", in: ids, offset: -1) == 0)
        #expect(WidgetReorderTarget.index(id: "two", in: ids, offset: 1) == 2)
        #expect(WidgetReorderTarget.index(id: "one", in: ids, offset: -1) == nil)
        #expect(WidgetReorderTarget.index(id: "three", in: ids, offset: 1) == nil)
        #expect(WidgetReorderTarget.index(id: "removed", in: ids, offset: 1) == nil)
        #expect(WidgetReorderTarget.index(id: "two", in: ids, offset: 0) == nil)
    }

    @Test func compactAndNormalShortcutsRetainEveryStoredPath() {
        let apps = (0..<17).map { "/synthetic/App\($0).app" }
        for width: CGFloat in [49, 98, 146, 194, 400, .greatestFiniteMagnitude] {
            let plan = ShortcutGridPlan(width: width, apps: apps, editing: false)
            #expect(plan.columns >= 1)
            #expect(plan.visible + plan.overflow == apps)
            let used = plan.visible.count + (plan.showAdd || !plan.overflow.isEmpty ? 1 : 0)
            #expect(used <= plan.columns * 2)
        }
        let empty = ShortcutGridPlan(width: 49, apps: [], editing: false)
        #expect(empty.showAdd)
        #expect(!ShortcutGridPlan(width: 49, apps: [], editing: true).showAdd)
        let full = ShortcutGridPlan(width: 49, apps: Array(apps.prefix(2)), editing: false)
        #expect(full.visible.count == 1 && full.overflow.count == 1)
    }

    @Test func calendarOwnerLifetimeIsIdempotentAndEndsOnlyAtLastCard() {
        var owners = CalendarVisibleOwners()
        let a = UUID(), b = UUID()
        let firstAttach = owners.attach(a)
        #expect(firstAttach)
        let duplicateAttach = owners.attach(a)
        #expect(!duplicateAttach)
        let secondAttach = owners.attach(b)
        #expect(!secondAttach)
        let firstDetach = owners.detach(a)
        #expect(!firstDetach)
        #expect(owners.isVisible)
        let duplicateDetach = owners.detach(a)
        #expect(!duplicateDetach)
        let lastDetach = owners.detach(b)
        #expect(lastDetach)
        #expect(!owners.isVisible)
        let repeatedLastDetach = owners.detach(b)
        #expect(!repeatedLastDetach)
    }

    @Test func reduceMotionAndSnapshotsDoNotMountCaptureConsumer() {
        #expect(AudioBarsPresentationPolicy.usesLiveView(snapshot: false, reduceMotion: false))
        #expect(!AudioBarsPresentationPolicy.usesLiveView(snapshot: false, reduceMotion: true))
        #expect(!AudioBarsPresentationPolicy.usesLiveView(snapshot: true, reduceMotion: false))
        #expect(!AudioBarsPresentationPolicy.usesLiveView(snapshot: true, reduceMotion: true))
    }
}
