import AppKit
import Foundation
import Testing
@testable import Notchako

@MainActor @Suite struct ShelfCustodyTests {
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shelf-custody-\(UUID())")
        let suite = "notchako.shelf.custody.\(UUID())"
        var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
        var folder: URL { root.appendingPathComponent("Shelf", isDirectory: true) }
        var recovered: URL { root.appendingPathComponent("Recovery", isDirectory: true) }
        init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        deinit {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        var io: ShelfIO {
            var io = ShelfIO.live
            io.thumbnail = nil
            let recovered = self.recovered
            io.trash = { url in
                try FileManager.default.createDirectory(at: recovered, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: url, to: recovered.appendingPathComponent(url.lastPathComponent))
            }
            return io
        }
        @MainActor func shelf(_ io: ShelfIO? = nil) -> ShelfStore { ShelfStore(store: defaults, folder: folder, keepsTemporaryFiles: false, io: io ?? self.io) }
        func file(_ name: String, data: Data = Data("user-created".utf8)) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try data.write(to: url, options: .withoutOverwriting)
            return url
        }
    }

    @Test func historicalUserOriginalInsideShelfIsNeverDeleted() throws {
        let f = try Fixture(), file = try f.file("original.txt")
        let s = f.shelf(); s.add([file])
        #expect(!s.isOwned(file)); #expect(s.items.count == 1)
        s.remove(try #require(s.items.first))
        #expect(try Data(contentsOf: file) == Data("user-created".utf8)); #expect(s.items.isEmpty)
    }

    @Test func legacyMigrationConservativelyPreservesReferencesAndStableIdentity() throws {
        let f = try Fixture(), file = try f.file("old.txt")
        f.defaults.set([file.path], forKey: "shelfItems")
        f.defaults.set([Data()], forKey: "shelfBookmarks")
        let first = f.shelf()
        let item = try #require(first.items.first)
        #expect(!item.isGenerated && item.isAvailable)
        #expect(f.shelf().items.first?.id == item.id)
        first.remove(item)
        #expect(try Data(contentsOf: file) == Data("user-created".utf8))
        #expect(f.defaults.stringArray(forKey: "shelfItems") == [file.path]) // legacy recovery untouched
        #expect(f.shelf().items.isEmpty)
    }

    @Test func malformedStateFailsClosed() throws {
        let f = try Fixture(), original = try f.file("original.txt")
        let invalid = Data("not a valid state".utf8)
        f.defaults.set(invalid, forKey: ShelfStore.stateKey)
        let s = f.shelf()
        #expect(s.lastError != nil)
        s.add([original]); s.clear()
        #expect(s.addData(Data([1]), name: "must-not-exist") == nil)
        #expect(f.defaults.data(forKey: ShelfStore.stateKey) == invalid)
        #expect(try Data(contentsOf: original) == Data("user-created".utf8))
        #expect(s.lastError != nil)
    }

    @Test func generatedCopySurvivesRestartAndMovesToRecovery() throws {
        let f = try Fixture()
        let first = f.shelf(), data = Data([0, 1, 2, 3])
        let url = try #require(first.addData(data, name: "generated.bin"))
        let id = try #require(first.items.first?.id)
        let reopened = f.shelf()
        #expect(reopened.items.first?.id == id && reopened.isOwned(url))
        reopened.remove(try #require(reopened.items.first))
        #expect(reopened.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(try Data(contentsOf: f.recovered.appendingPathComponent("generated.bin")) == data)
    }

    @Test func replacedOrSymlinkedGeneratedLocationNeverTrashesUserOriginal() throws {
        let f = try Fixture(), s = f.shelf()
        let generated = try #require(s.addData(Data([1]), name: "generated.bin"))
        let old = f.root.appendingPathComponent("old.bin")
        try FileManager.default.moveItem(at: generated, to: old)
        let original = try f.file("generated.bin")
        #expect(!s.isOwned(original))
        s.remove(try #require(s.items.first))
        #expect(try Data(contentsOf: original) == Data("user-created".utf8))
        let second = try #require(s.addData(Data([2]), name: "second.bin"))
        try FileManager.default.moveItem(at: second, to: f.root.appendingPathComponent("second-old.bin"))
        try FileManager.default.createSymbolicLink(at: second, withDestinationURL: original)
        s.remove(try #require(s.items.first))
        #expect(try Data(contentsOf: original) == Data("user-created".utf8))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: second.path)) != nil)
    }

    @Test func trashFailureAndActiveTransferKeepGeneratedBytes() throws {
        let f = try Fixture(); var io = f.io
        var calls = 0
        io.trash = { _ in calls += 1; throw CocoaError(.fileWriteNoPermission) }
        let s = f.shelf(io), url = try #require(s.addData(Data([9]), name: "keep.bin"))
        let item = try #require(s.items.first)
        var operation = s.access(item)
        #expect(operation?.url == url)
        s.remove(item)
        #expect(calls == 0 && s.lastError != nil && s.items.count == 1)
        operation = nil
        s.clear()
        #expect(calls == 1 && s.lastError != nil && s.items.count == 1)
        #expect(try Data(contentsOf: url) == Data([9]))
    }

    @Test func replacementBetweenPrecheckAndQuarantineNeverReachesTrash() throws {
        let f = try Fixture(); var io = f.io
        var originalURL: URL?, trashCalls = 0
        let originalMoved = f.root.appendingPathComponent("generated-preserved.bin")
        io.bookmark = { _ in Data([7]) }
        io.resolve = { _ in originalURL.map { ($0, false) } }
        io.trash = { _ in trashCalls += 1; throw CocoaError(.fileWriteNoPermission) }
        io.beforeQuarantineMove = { url in
            try! FileManager.default.moveItem(at: url, to: originalMoved)
            try! Data("unrelated replacement".utf8).write(to: url, options: .withoutOverwriting)
        }
        let s = f.shelf(io), url = try #require(s.addData(Data([42]), name: "race.bin"))
        originalURL = url
        s.remove(try #require(s.items.first))
        #expect(trashCalls == 0 && s.items.count == 1 && s.lastError != nil)
        #expect(try Data(contentsOf: originalMoved) == Data([42]))
        #expect(try Data(contentsOf: url) == Data("unrelated replacement".utf8))
        #expect(s.access(try #require(s.items.first)) == nil)
        #expect(s.items.first?.isAvailable == false && s.items.first?.isGenerated == true)
    }

    @Test func trashFailureWithOccupiedRestorePathPreservesQuarantineAcrossRestart() throws {
        let f = try Fixture(); var io = f.io
        var original: URL?
        io.trash = { _ in
            try Data("other user's file".utf8).write(to: #require(original), options: .withoutOverwriting)
            throw CocoaError(.fileWriteNoPermission)
        }
        let s = f.shelf(io), url = try #require(s.addData(Data([99]), name: "restore-race.bin"))
        original = url
        let id = try #require(s.items.first?.id)
        s.remove(try #require(s.items.first))
        let recovered = try #require(s.items.first)
        #expect(recovered.id == id && !recovered.isGenerated && recovered.url != url && s.lastError != nil)
        #expect(try Data(contentsOf: recovered.url) == Data([99]))
        #expect(try Data(contentsOf: url) == Data("other user's file".utf8))
        let reopened = f.shelf()
        #expect(reopened.items.first?.url == recovered.url && reopened.items.first?.id == id)
        #expect(try Data(contentsOf: recovered.url) == Data([99]))
    }

    @Test func interruptedRemovalJournalRestoresWithoutTrash() throws {
        struct Persisted: Encodable { let version: Int; let items: [ShelfItem] }
        let f = try Fixture(); var io = f.io; var calls = 0
        io.trash = { _ in calls += 1; throw CocoaError(.fileWriteNoPermission) }
        let original = f.shelf(io), url = try #require(original.addData(Data([17]), name: "interrupt.bin"))
        var item = try #require(original.items.first)
        let stage = f.folder.appendingPathComponent(".notchako-recovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        item.pendingRemoval = ShelfPendingRemoval(stage: stage, stageIdentity: try #require(ShelfFileIdentity.read(stage)))
        f.defaults.set(try JSONEncoder().encode(Persisted(version: 1, items: [item])), forKey: ShelfStore.stateKey)
        try FileManager.default.moveItem(at: url, to: stage.appendingPathComponent(url.lastPathComponent))
        let reopened = f.shelf(io)
        #expect(calls == 0 && reopened.items.first?.pendingRemoval == nil && reopened.items.first?.id == item.id)
        #expect(try Data(contentsOf: url) == Data([17]))
        #expect(!FileManager.default.fileExists(atPath: stage.path))
    }

    @Test func actionRevalidatesBookmarkAndIdentityBeforeNativeHandoff() throws {
        let f = try Fixture(), file = try f.file("reference.txt")
        let moved = f.root.appendingPathComponent("actual-original.txt")
        var resolvedURL = file, io = f.io
        io.bookmark = { _ in Data([8]) }
        io.resolve = { _ in (resolvedURL, false) }
        let s = f.shelf(io); s.add([file]); let item = try #require(s.items.first)
        try FileManager.default.moveItem(at: file, to: moved)
        try Data("replacement".utf8).write(to: file, options: .withoutOverwriting)
        #expect(s.access(item) == nil)
        #expect(s.items.first?.isAvailable == false)
        resolvedURL = moved
        #expect(s.access(item)?.url == moved)
        #expect(s.items.first?.id == item.id && s.items.first?.isAvailable == true)
        #expect(try Data(contentsOf: file) == Data("replacement".utf8))
    }

    @Test func scopesBalancedAcrossMissingRetryRemovalAndConsumerLifetime() throws {
        let f = try Fixture(), url = try f.file("scope.txt")
        var starts = 0, stops = 0, readable = true
        var io = f.io
        io.securityScoped = true
        io.start = { _ in starts += 1; return true }
        io.stop = { _ in stops += 1 }
        io.readable = { _ in readable }
        io.bookmark = { _ in Data([1]) }
        io.resolve = { _ in (url, false) }
        var s: ShelfStore? = f.shelf(io)
        s?.add([url]); #expect(starts == 1 && stops == 0)
        s?.prune(); #expect(starts == 1 && stops == 0)
        let item = try #require(s?.items.first)
        var operation = s?.access(item)
        #expect(operation != nil)
        s?.remove(item); #expect(stops == 0)
        operation = nil; #expect(stops == 1)
        s?.add([url]); #expect(starts == 2)
        readable = false
        s?.prune(); #expect(starts == 3 && stops == 3)
        #expect(s?.items.first?.isAvailable == false)
        readable = true
        s?.prune(); #expect(starts == 4 && stops == 3)
        #expect(s?.items.first?.isAvailable == true)
        s = nil; #expect(stops == 4)
        #expect(try Data(contentsOf: url) == Data("user-created".utf8))
    }

    @Test func failedBookmarkDoesNotSilentlyBindReplacementPath() throws {
        let f = try Fixture(), url = try f.file("bookmark.txt")
        var resolves = true, io = f.io
        io.bookmark = { _ in Data([4]) }
        io.resolve = { _ in resolves ? (url, false) : nil }
        let s = f.shelf(io); s.add([url]); let id = try #require(s.items.first?.id)
        resolves = false
        s.prune()
        #expect(s.items.first?.id == id && s.items.first?.isAvailable == false)
        #expect(s.access(try #require(s.items.first)) == nil)
        resolves = true
        s.prune()
        #expect(s.items.first?.id == id && s.items.first?.isAvailable == true)
    }

    @Test func generatedOperationRemainsProtectedAcrossScopeRefresh() throws {
        let f = try Fixture(); var io = f.io
        var readable = true
        io.readable = { _ in readable }
        let s = f.shelf(io), url = try #require(s.addData(Data([8]), name: "active.bin"))
        let item = try #require(s.items.first)
        var operation = s.access(item)
        #expect(operation != nil)
        readable = false; s.prune()
        readable = true; s.prune()
        s.remove(item)
        #expect(s.items.count == 1 && s.lastError != nil)
        #expect(try Data(contentsOf: url) == Data([8]))
        operation = nil
        s.remove(item)
        #expect(s.items.isEmpty)
        #expect(try Data(contentsOf: f.recovered.appendingPathComponent("active.bin")) == Data([8]))
    }

    @Test func delayedThumbnailKeepsScopeAndCannotReinsertRemovedRow() async throws {
        let f = try Fixture(), url = try f.file("thumbnail.txt")
        var starts = 0, stops = 0
        var callback: ((NSImage?) -> Void)?
        var io = f.io
        io.securityScoped = true
        io.start = { _ in starts += 1; return true }
        io.stop = { _ in stops += 1 }
        io.thumbnail = { _, completion in callback = completion }
        let s = f.shelf(io)
        s.add([url]); #expect(starts == 1 && callback != nil)
        s.remove(try #require(s.items.first)); #expect(stops == 0)
        callback?(NSImage(size: CGSize(width: 1, height: 1)))
        callback = nil
        for _ in 0..<20 where stops == 0 { await Task.yield() }
        #expect(stops == 1)
        #expect(s.items.isEmpty && s.thumbnails[url] == nil)
    }

    @Test func concurrentSameNameNeverOverwrites() async throws {
        let f = try Fixture(), folder = f.folder
        let outputs = await withTaskGroup(of: (URL?, Data).self) { group in
            for i in 0..<24 {
                group.addTask {
                    let bytes = Data("synthetic-\(i)".utf8)
                    return (ShelfStore.writeUnique(bytes, name: "same.txt", in: folder), bytes)
                }
            }
            var result: [(URL?, Data)] = []
            for await output in group { result.append(output) }
            return result
        }
        #expect(Set(outputs.compactMap { $0.0 }).count == 24)
        for (url, bytes) in outputs { #expect(try Data(contentsOf: #require(url)) == bytes) }
    }
}
