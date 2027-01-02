#if !APPSTORE && !EXTENSION_HOST
import Foundation
import Testing
@testable import Notchako

@MainActor
private final class FixtureAdapterChild: AdapterChild {
    let arguments: [String]
    let streaming: Bool
    var input: (@Sendable (Data) -> Void)?
    var completion: (@Sendable () -> Void)?
    var terminations: [Bool] = []

    init(_ arguments: [String], _ streaming: Bool) { self.arguments = arguments; self.streaming = streaming }
    func start(data: @escaping @Sendable (Data) -> Void, ended: @escaping @Sendable () -> Void) throws {
        input = data; completion = ended
    }
    func terminate(force: Bool) { terminations.append(force) }
    func emit(_ data: Data) { input?(data) }
    func finish() { let callback = completion; completion = nil; callback?() }
}

@MainActor
@Suite struct AdapterRuntimeTests {
    private func frame(_ title: String) -> Data {
        Data(("{\"payload\":{\"title\":\"\(title)\",\"bundleIdentifier\":\"fixture\",\"playing\":true,\"durationMicros\":10000000}}\n").utf8)
    }

    private func drain() async { for _ in 0..<20 { await Task.yield() } }

    @Test func parserCoalescesAndRetainsArtworkUntilPublication() throws {
        let parser = BoundedAdapterStreamParser()
        let first = Data("{\"payload\":{\"title\":\"Song\",\"bundleIdentifier\":\"fixture\",\"artworkData\":\"iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEklEQVR4nGMMSOlhYGBgYgADAA7uAUR0MYz4AAAAAElFTkSuQmCC\"}}\n".utf8)
        #expect(parser.feed(first))
        for index in 0..<1000 {
            let diff = Data("{\"diff\":true,\"payload\":{\"elapsedTimeMicros\":\(index * 1000),\"unknown\":\"ignored\"}}\n".utf8)
            #expect(!parser.feed(diff))
        }
        let latest = try #require(parser.takeLatest())
        #expect(latest.info?.title == "Song")
        #expect(latest.info?.elapsed == 0.999)
        #expect(latest.artwork?.isEmpty == false)
        #expect(parser.takeLatest() == nil)
        let clear = Data("{\"diff\":true,\"payload\":{\"artworkData\":null}}\n".utf8)
        #expect(parser.feed(clear))
        #expect(parser.takeLatest()?.artwork == Data())
        parser.invalidate()
        #expect(!parser.feed(frame("Stale")))
        #expect(parser.takeLatest() == nil)
    }

    @Test func oversizedOrCorruptLineRequiresFreshFullSnapshot() throws {
        let parser = BoundedAdapterStreamParser(lineLimit: 256)
        #expect(parser.feed(frame("First")))
        #expect(parser.takeLatest()?.info?.title == "First")
        #expect(parser.feed(Data(repeating: 120, count: 1024)))
        #expect(parser.takeLatest()?.info == nil)
        #expect(parser.currentInfo() == nil)
        #expect(!parser.feed(Data("\n{\"diff\":true,\"payload\":{\"title\":\"StaleDiff\"}}\n".utf8)))
        #expect(parser.takeLatest() == nil)
        #expect(parser.feed(frame("Fresh")))
        #expect(parser.takeLatest()?.info?.title == "Fresh")
        #expect(parser.feed(Data("bad json\n".utf8)))
        #expect(parser.takeLatest()?.info == nil)
        #expect(!parser.feed(Data("{\"diff\":true,\"payload\":{\"title\":\"Invalid\"}}\n".utf8)))
        #expect(parser.feed(frame("Recovered")))
        #expect(parser.takeLatest()?.info?.title == "Recovered")
    }

    @Test func helperSlotsStayBoundedAndOldGenerationsCannotPublishOrReplay() async throws {
        var children: [FixtureAdapterChild] = []
        let source = AdapterNowPlaying(factory: { args, streaming in
            let child = FixtureAdapterChild(args, streaming); children.append(child); return child
        }, commandDeadline: 10, terminateGrace: 0.02)
        var reported: [NowPlayingInfo?] = []
        source.start { info, _ in reported.append(info) }
        #expect(children.count == 1 && children[0].streaming)
        let oldStream = children[0]
        source.send(.next, current: nil)
        #expect(children.count == 1)
        oldStream.emit(frame("First")); await drain()
        let first = try #require(reported.last ?? nil)
        source.send(.seek(50), current: first)
        #expect(children.count == 2 && children[1].arguments == ["seek", "10000000"])
        let oldCommand = children[1]
        for _ in 0..<50 { source.send(.next, current: first) }
        #expect(children.count == 2)
        oldCommand.finish(); await drain()
        #expect(reported.count == 1) // Helper exit is not playback confirmation.
        oldStream.emit(frame("Second"))
        // The newer frame is known to the parser before its UI publication.
        source.send(.next, current: first)
        #expect(children.count == 2)
        await drain()
        let second = try #require(reported.last ?? nil)
        source.send(.next, current: second)
        #expect(children.count == 3)
        let drainingCommand = children[2]
        source.stop()
        source.start { info, _ in reported.append(info) }
        #expect(children.count == 3)
        oldStream.emit(frame("Stale")); await drain()
        #expect((reported.last ?? nil)?.title == "Second")
        oldStream.finish(); await drain()
        #expect(children.count == 4 && children[3].streaming)
        children[3].emit(frame("Fresh")); await drain()
        let fresh = try #require(reported.last ?? nil)
        #expect(fresh.title == "Fresh")
        source.send(.next, current: fresh) // Still one command child draining.
        #expect(children.count == 4)
        drainingCommand.finish(); await drain()
        source.send(.next, current: fresh)
        #expect(children.count == 5)
        source.stop()
        children[3].finish(); children[4].finish(); await drain()
    }

    @Test func timeoutEscalatesOnceAndNeverSpawnsAnotherUntilExitAck() async throws {
        var children: [FixtureAdapterChild] = []
        let source = AdapterNowPlaying(factory: { args, streaming in
            let child = FixtureAdapterChild(args, streaming); children.append(child); return child
        }, commandDeadline: 0.025, terminateGrace: 0.025)
        var current: NowPlayingInfo?
        source.start { info, _ in current = info }
        children[0].emit(frame("Song")); await drain()
        source.send(.next, current: current)
        #expect(children.count == 2)
        try await Task.sleep(for: .milliseconds(150))
        #expect(children[1].terminations == [false, true])
        source.send(.next, current: current)
        #expect(children.count == 2)
        children[1].finish(); await drain()
        source.send(.next, current: current)
        #expect(children.count == 3)
        source.stop()
        try await Task.sleep(for: .milliseconds(100))
        #expect(children[0].terminations == [false, true])
        #expect(children[2].terminations == [false, true])
        children[0].finish(); children[2].finish(); await drain()
    }
}
#endif
