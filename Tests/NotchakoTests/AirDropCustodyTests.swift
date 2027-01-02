import AppKit
import Foundation
import Testing
@testable import Notchako

@MainActor
private final class FakeAirDropService: AirDropSharingService {
    var accepts = true
    var urls: [URL] = []
    var completion: ((AirDropOutcome) -> Void)?

    func perform(_ urls: [URL], completion: @escaping (AirDropOutcome) -> Void) -> Bool {
        self.urls = urls
        self.completion = completion
        return accepts
    }

    func finish(_ result: AirDropOutcome) { completion?(result) }
}

@MainActor @Suite(.serialized) struct AirDropCustodyTests {
    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notchako-airdrop-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    @Test func sessionsRetainAccessAndStageUntilAuthoritativeCompletion() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original.txt")
        try Data("original".utf8).write(to: original)
        let stagingRoot = root.appendingPathComponent("staging")
        let stage = try AirDropStaging.make(in: stagingRoot)
        let generated = stage.folder.appendingPathComponent("generated.txt")
        try Data("generated".utf8).write(to: generated)
        try stage.record(generated: [generated])

        let service = FakeAirDropService()
        let coordinator = AirDropCoordinator(folder: stagingRoot) { service }
        var leases: [ShelfAccessLease]? = [
            try #require(ShelfAccessLease.acquire(original)),
            try #require(ShelfAccessLease.acquire(generated))
        ]
        weak var originalLease = leases?.first
        var outcomes: [AirDropOutcome] = []
        #expect(coordinator.send(try #require(leases), staging: stage) { outcomes.append($0) })
        leases = nil
        #expect(originalLease != nil)
        #expect(service.urls == [original, generated])
        #expect(coordinator.pendingCount == 1)
        #expect(outcomes.isEmpty)
        // Even an old active session must never be cleaned by a janitor.
        try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: stage.folder.path)
        coordinator.cleanUp()
        #expect(FileManager.default.fileExists(atPath: generated.path))

        service.finish(.sent)
        #expect(outcomes == [.sent])
        #expect(coordinator.pendingCount == 0)
        #expect(originalLease == nil)
        #expect(!FileManager.default.fileExists(atPath: stage.folder.path))
        #expect(try Data(contentsOf: original) == Data("original".utf8))
        service.finish(.failed)
        #expect(outcomes == [.sent], "Late duplicate callbacks are ignored.")
    }

    @Test func rejectedFailedAndCancelledSessionsOnlyCleanTheirOwnStage() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("untouched.txt")
        try Data([7]).write(to: original)
        let stagingRoot = root.appendingPathComponent("staging")
        for result in [AirDropOutcome.cancelled, .failed] {
            let stage = try AirDropStaging.make(in: stagingRoot)
            let generated = stage.folder.appendingPathComponent("copy.txt")
            try Data([1]).write(to: generated)
            try stage.record(generated: [generated])
            let service = FakeAirDropService()
            let coordinator = AirDropCoordinator(folder: stagingRoot) { service }
            var outcomes: [AirDropOutcome] = []
            let leases = [try #require(ShelfAccessLease.acquire(original)),
                          try #require(ShelfAccessLease.acquire(generated))]
            #expect(coordinator.send(leases, staging: stage) { outcomes.append($0) })
            service.finish(result)
            #expect(outcomes == [result])
            #expect(!FileManager.default.fileExists(atPath: stage.folder.path))
            #expect(FileManager.default.fileExists(atPath: original.path))
        }

        let stage = try AirDropStaging.make(in: stagingRoot)
        let service = FakeAirDropService()
        service.accepts = false
        let coordinator = AirDropCoordinator(folder: stagingRoot) { service }
        var outcomes: [AirDropOutcome] = []
        #expect(!coordinator.send([try #require(ShelfAccessLease.acquire(original))], staging: stage) { outcomes.append($0) })
        #expect(outcomes == [.failed])
        #expect(!FileManager.default.fileExists(atPath: stage.folder.path))
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func uniqueStagesAndConservativeJanitorPreserveUnownedAndUnknownFiles() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = try AirDropStaging.make(in: root)
        let active = try AirDropStaging.make(in: root)
        let uncertain = try AirDropStaging.make(in: root)
        #expect(Set([old.folder, active.folder, uncertain.folder]).count == 3)
        for stage in [old, active, uncertain] {
            let payload = stage.folder.appendingPathComponent("copy.txt")
            try Data([3]).write(to: payload)
            try stage.record(generated: [payload])
        }

        let original = root.appendingPathComponent("legacy-or-unowned.txt")
        try Data([5]).write(to: original)
        let unknown = uncertain.folder.appendingPathComponent("unrecorded.txt")
        try Data([9]).write(to: unknown)
        let symlink = root.appendingPathComponent(AirDropStaging.prefix + UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: uncertain.folder)
        for stage in [old, active, uncertain] {
            try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: stage.folder.path)
        }
        try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: original.path)
        AirDropStaging.janitor(root: root, excluding: [active.folder.standardizedFileURL])
        #expect(!FileManager.default.fileExists(atPath: old.folder.path))
        #expect(FileManager.default.fileExists(atPath: active.folder.path))
        #expect(FileManager.default.fileExists(atPath: uncertain.folder.path))
        #expect(FileManager.default.fileExists(atPath: unknown.path))
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(FileManager.default.fileExists(atPath: symlink.path))
        #expect(!uncertain.clean())
        #expect(throws: (any Error).self) { try uncertain.record(generated: [original]) }

        let replaced = try AirDropStaging.make(in: root)
        let first = replaced.folder.appendingPathComponent("copy.txt")
        try Data([1]).write(to: first)
        try replaced.record(generated: [first])
        let replacement = root.appendingPathComponent("replacement.txt")
        try Data([8]).write(to: replacement)
        try FileManager.default.removeItem(at: first)
        try FileManager.default.moveItem(at: replacement, to: first)
        #expect(!replaced.clean())
        #expect(try Data(contentsOf: first) == Data([8]))
    }

    @Test func replacementDuringIsolationIsPreserved() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let stage = try AirDropStaging.make(in: root)
        let payload = stage.folder.appendingPathComponent("copy.txt")
        let original = root.appendingPathComponent("original.txt")
        let saved = root.appendingPathComponent("saved-copy.txt")
        try Data([1]).write(to: payload); try Data([7, 8, 9]).write(to: original)
        try stage.record(generated: [payload])
        #expect(!stage.clean(beforeIsolation: {
            try FileManager.default.moveItem(at: payload, to: saved)
            try FileManager.default.moveItem(at: original, to: payload)
        }))
        #expect(try Data(contentsOf: payload) == Data([7, 8, 9]))
        #expect(try Data(contentsOf: saved) == Data([1]))
    }

    @Test func directDropStagesGeneratedItemsButHandsOriginalURLToService() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("external.txt")
        try Data("original".utf8).write(to: original)
        let stagingRoot = root.appendingPathComponent("staging")
        let service = FakeAirDropService()
        let coordinator = AirDropCoordinator(folder: stagingRoot) { service }
        let provider = try #require(NSItemProvider(contentsOf: original))
        let text = NSItemProvider(object: "synthetic direct text" as NSString)
        var outcomes: [AirDropOutcome] = []
        #expect(coordinator.sendDrop([provider, text]) { outcomes.append($0) })
        for _ in 0..<100 {
            if coordinator.pendingCount == 1 || !outcomes.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(outcomes.isEmpty)
        #expect(coordinator.pendingCount == 1)
        let expectedOriginal = original.resolvingSymlinksInPath()
        #expect(service.urls.contains { $0.resolvingSymlinksInPath() == expectedOriginal })
        let generated = try #require(service.urls.first { $0.resolvingSymlinksInPath() != expectedOriginal })
        #expect(generated.deletingLastPathComponent().deletingLastPathComponent().resolvingSymlinksInPath() == stagingRoot.resolvingSymlinksInPath())
        #expect(try String(contentsOf: generated, encoding: .utf8) == "synthetic direct text")
        service.finish(.sent)
        #expect(outcomes == [.sent])
        #expect(!FileManager.default.fileExists(atPath: generated.path))
        #expect(try String(contentsOf: original, encoding: .utf8) == "original")
    }
}
