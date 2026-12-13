#if EXTENSION_HOST
import Foundation
import NotchakoExtensionKit
import Testing
@testable import Notchako

@MainActor
@Suite struct ExtensionActivityCoordinatorTests {
    private let face: ExtensionIdentifier = "dev.fnsh.notchwho"
    private let audio: ExtensionIdentifier = "dev.fnsh.notchako.audio"
    private let stranger: ExtensionIdentifier = "com.example.other"

    private func coordinator(_ clock: TestClock) -> ExtensionActivityCoordinator {
        ExtensionActivityCoordinator(policies: [face: .notchWho, audio: .browserLiveAudio], clock: clock.function)
    }

    private func recognition(_ id: UUID = UUID(), ttl: TimeInterval? = 30,
                             priority: ExtensionActivityPriority = .urgent) -> ExtensionActivityRequest {
        ExtensionActivityRequest(id: id, kind: .recognition, priority: priority, timeToLive: ttl)
    }

    private func bars(_ id: UUID = UUID(), ttl: TimeInterval? = nil,
                      priority: ExtensionActivityPriority = .ambient) -> ExtensionActivityRequest {
        ExtensionActivityRequest(id: id, kind: .visualization, priority: priority, timeToLive: ttl)
    }

    @Test func ownerComesFromTheConnectionAndUnknownSendersAreRefused() throws {
        let c = coordinator(TestClock())
        let activity = try c.begin(bars(), from: audio).get()
        #expect(activity.owner == audio)
        #expect(c.begin(bars(), from: stranger) == .failure(.unknownOwner))
        #expect(c.activities.count == 1)
    }

    @Test func eachExtensionIsLimitedToItsKindsPriorityAndLifetime() throws {
        let clock = TestClock()
        let c = coordinator(clock)
        // Browser Live Audio may only draw bars, and only as ambient decoration.
        #expect(c.begin(recognition(), from: audio) == .failure(.kindNotAllowed))
        let loud = try c.begin(bars(priority: .urgent), from: audio).get()
        #expect(loud.priority == .ambient)
        // Bars that are never renewed still go away after a minute.
        #expect(loud.expiresAt == clock.now + 60)
        // NotchWho may only show the mascot, and never longer than 60 s between renewals.
        #expect(c.begin(bars(), from: face) == .failure(.kindNotAllowed))
        let long = try c.begin(recognition(ttl: 120), from: face).get()
        #expect(long.priority == .urgent)
        #expect(long.expiresAt == clock.now + 60)
        let forever = try c.begin(recognition(ttl: nil), from: face).get()
        #expect(forever.expiresAt == clock.now + 60)
        let short = try c.begin(recognition(ttl: 5), from: face).get()
        #expect(short.expiresAt == clock.now + 5)
        // A request that fails its own validation never gets in.
        #expect(c.begin(recognition(ttl: 500), from: face) == .failure(.malformed))
    }

    @Test func barsCannotOutliveTheirRenewals() throws {
        let clock = TestClock()
        let c = coordinator(clock)
        // Browser Live Audio asks for 30 s and renews every 20 s: untouched.
        let asked = try c.begin(bars(ttl: 30), from: audio).get()
        #expect(asked.expiresAt == clock.now + 30)
        // Asking for longer, or for no end at all, is capped at a minute.
        #expect(try c.begin(bars(ttl: 120), from: audio).get().expiresAt == clock.now + 60)
        let forever = try c.begin(bars(ttl: nil), from: audio).get()
        #expect(forever.expiresAt == clock.now + 60)
        // A companion that stops renewing loses its bars.
        clock.now += 60
        c.removeExpired()
        #expect(!c.holds(forever.id, ownedBy: audio))
        // Renewed in time, they stay.
        clock.now += 1
        let renewed = try c.begin(bars(ttl: 30), from: audio).get()
        clock.now += 20
        _ = try c.begin(bars(renewed.id, ttl: 30), from: audio).get()
        clock.now += 20
        #expect(c.holds(renewed.id, ownedBy: audio))
    }

    @Test func oneOwnerHoldsAtMostFourActivities() throws {
        let c = coordinator(TestClock())
        let held = try (0..<ExtensionActivityCoordinator.maximumActivitiesPerOwner).map { _ in
            try c.begin(bars(), from: audio).get()
        }
        #expect(held.count == 4)
        #expect(c.begin(bars(), from: audio) == .failure(.tooMany))
        #expect(c.activities.count == 4)
        // Renewing one it already has is still fine.
        #expect((try? c.begin(bars(held[0].id), from: audio).get()) != nil)
        // The cap is per owner: another extension is not affected.
        #expect((try? c.begin(recognition(), from: face).get()) != nil)
        // Once one ends there is room again.
        c.end(held[1].id, from: audio)
        #expect((try? c.begin(bars(), from: audio).get()) != nil)
        #expect(c.begin(bars(), from: audio) == .failure(.tooMany))
    }

    @Test func identifiersAreUniqueAcrossOwners() throws {
        let c = coordinator(TestClock())
        let id = UUID()
        _ = try c.begin(bars(id), from: audio).get()
        #expect(c.begin(recognition(id), from: face) == .failure(.identifierTaken))
        #expect(c.activity(id)?.owner == audio)
        #expect(c.begin(recognition(id), from: audio) == .failure(.kindNotAllowed))
    }

    @Test func recognitionCoversTheBarsWhichComeBackAfterwards() throws {
        let clock = TestClock()
        let c = coordinator(clock)
        let music = try c.begin(bars(), from: audio).get()
        #expect(c.presented == music)
        clock.now += 1
        let session = try c.begin(recognition(), from: face).get()
        #expect(c.presented == session)
        // Newer ambient activity still waits behind the urgent one.
        clock.now += 1
        let more = try c.begin(bars(), from: audio).get()
        #expect(c.presented == session)
        #expect(c.end(session.id, from: face))
        // The most recent of what waited comes back.
        #expect(c.presented == more)
        #expect(c.end(more.id, from: audio))
        #expect(c.presented == music)
    }

    @Test func equalPriorityPresentsTheMostRecent() throws {
        let clock = TestClock()
        let c = coordinator(clock)
        let first = try c.begin(bars(), from: audio).get()
        let second = try c.begin(bars(), from: audio).get()   // same instant: arrival order decides
        #expect(c.presented == second)
        clock.now += 1
        _ = try c.begin(bars(first.id), from: audio).get()     // a renewal keeps its place
        #expect(c.presented == second)
    }

    @Test func activitiesExpireUnlessRenewed() throws {
        let clock = TestClock()
        let c = coordinator(clock)
        var changes = 0
        c.onChange = { changes += 1 }
        let session = try c.begin(recognition(ttl: 10), from: face).get()
        #expect(c.nextExpiry == clock.now + 10)
        clock.now += 8
        let renewed = try c.begin(recognition(session.id, ttl: 10), from: face).get()
        #expect(renewed.startedAt == session.startedAt)
        #expect(renewed.expiresAt == clock.now + 10)
        clock.now += 9
        #expect(c.holds(session.id, ownedBy: face))
        clock.now += 1
        #expect(!c.holds(session.id, ownedBy: face))
        #expect(c.presented == nil)
        let before = changes
        c.removeExpired()
        #expect(c.activities.isEmpty)
        #expect(changes == before + 1)
        #expect(c.nextExpiry == nil)
        // A renewal that arrives too late starts a new activity.
        let again = try c.begin(recognition(session.id, ttl: 10), from: face).get()
        #expect(again.startedAt == clock.now)
    }

    @Test func onlyTheOwnerCanCancel() throws {
        let c = coordinator(TestClock())
        let music = try c.begin(bars(), from: audio).get()
        #expect(!c.end(music.id, from: face))
        #expect(!c.end(music.id, from: stranger))
        #expect(c.presented == music)
        #expect(c.end(music.id, from: audio))
        #expect(!c.end(music.id, from: audio))
        #expect(c.presented == nil)
    }

    @Test func disconnectRemovesEverythingTheOwnerHad() throws {
        let c = coordinator(TestClock())
        let music = try c.begin(bars(), from: audio).get()
        _ = try c.begin(recognition(), from: face).get()
        _ = try c.begin(recognition(), from: face).get()
        var changes = 0
        c.onChange = { changes += 1 }
        c.removeAll(ownedBy: face)
        #expect(c.activities.map(\.id) == [music.id])
        #expect(c.presented == music)
        #expect(changes == 1)
        c.removeAll(ownedBy: face)          // nothing left: no change reported
        #expect(changes == 1)
    }

    @Test func renewalCannotChangeTheKind() throws {
        let c = coordinator(TestClock())
        let id = UUID()
        _ = try c.begin(bars(id), from: audio).get()
        let policies: [ExtensionIdentifier: ExtensionActivityPolicy] = [
            audio: ExtensionActivityPolicy(allowedKinds: [.visualization, .recognition], maximumPriority: .ambient,
                                           maximumTimeToLive: nil),
        ]
        let wide = ExtensionActivityCoordinator(policies: policies, clock: TestClock().function)
        _ = try wide.begin(bars(id), from: audio).get()
        #expect(wide.begin(recognition(id), from: audio) == .failure(.kindChanged))
    }

    @Test func changeCallbackFiresOnlyWhenSomethingChanged() throws {
        let c = coordinator(TestClock())
        var changes = 0
        c.onChange = { changes += 1 }
        let music = try c.begin(bars(), from: audio).get()
        #expect(changes == 1)
        _ = try c.begin(bars(music.id), from: audio).get()   // identical renewal
        #expect(changes == 1)
        _ = c.begin(recognition(), from: audio)             // refused
        #expect(changes == 1)
        c.end(music.id, from: audio)
        #expect(changes == 2)
    }
}
#endif
