#if DEBUG
import Foundation
import Testing
@testable import Notchako

/// Test only the debug fixture factory, not interactive windows or hardware.
/// No live preferences, extension singleton, permission or device is accessed.
@MainActor @Suite(.serialized) struct DevToolsIsolationTests {
    @Test func recognizesOnlyExactDeveloperFlagsAndPreservesOutputPaths() {
        let unicodePath = "/tmp/Notchako QA · テスト"
        #expect(DevTools.request(in: ["--charging-lab"]) == .chargingLab)
        #expect(DevTools.request(in: ["--motion-lab"]) == .motionLab)
        #expect(DevTools.request(in: ["--snapshot", unicodePath]) == .snapshot(unicodePath))
        #expect(DevTools.request(in: ["--store-screenshots", "relative folder"]) == .storeScreenshots("relative folder"))
        #expect(DevTools.request(in: ["-psn_0_123", "--charging-lab"]) == .chargingLab)
        for args in [[], ["--unknown"], ["--snapshot=folder"], ["--motion-labs"],
                     ["--Snapshot", "folder"], ["ordinary-file"], ["--", "foo"]] {
            #expect(DevTools.request(in: args) == nil)
        }
    }

    @Test func malformedOrMultipleDeveloperRequestsFailClosed() {
        for flag in ["--snapshot", "--store-screenshots"] {
            for args in [[flag], [flag, ""], [flag, "--unknown"], [flag, "--snapshot"]] {
                #expect(DevTools.request(in: args) == .invalid)
            }
        }
        let commands = [["--charging-lab"], ["--motion-lab"],
                        ["--snapshot", "first-folder"], ["--store-screenshots", "second-folder"]]
        for first in commands {
            for second in commands {
                #expect(DevTools.request(in: first + second) == .invalid)
            }
        }
    }

    @Test func fixturesWithSameLabelHaveIndependentStateAndOwnedShelf() throws {
        defer { DevTools.clearFixtures() }
        let first = DevTools.fixtureModel("isolation")
        let second = DevTools.fixtureModel("isolation")

        #expect(first.prefs !== second.prefs)
        #expect(first.layouts !== second.layouts)
        #expect(first.shelf !== second.shelf)
        #expect(first.shelf.folder != second.shelf.folder)
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        for model in [first, second] {
            #expect(model.shelf.folder.deletingLastPathComponent().resolvingSymlinksInPath() == temp)
            #expect(model.shelf.folder.lastPathComponent.hasPrefix("notchako-fixture-shelf-"))
            #expect(model.shelf.folder != ShelfStore.defaultFolder)
            #expect(!model.shelf.keepsTemporaryFiles)
            #expect(model.shelf.items.isEmpty)
            #expect(model.isSnapshot)
            #expect(model.camera.status == .idle)
            // No start/capture calls: the source gate covers the hardware
            // boundary, and this read-only check verifies snapshot rendering.
            model.prefs.visualizerMode = .live
            let date = Date(timeIntervalSince1970: 123_456)
            #expect(model.visualizerLevels(at: date) == SyntheticLevels.levels(at: date))
            #expect(model.nowPlaying.info == nil)
        }

        let secondWidth = second.prefs.expandedWidth
        first.prefs.expandedWidth = 601
        first.prefs.showCameraButton = false
        #expect(first.prefs.expandedWidth == 601)
        #expect(second.prefs.expandedWidth == secondWidth)
        #expect(second.prefs.showCameraButton == Preferences.Defaults.showCameraButton)

        let original = second.layouts.profiles
        _ = first.layouts.duplicateActive()
        first.layouts.add(.notes)
        #expect(first.layouts.profiles.count == original.count + 1)
        #expect(first.layouts.widgets.contains { $0.kind == .notes })
        #expect(second.layouts.profiles == original)

        let payload = Data("Synthetic fixture only".utf8)
        let firstFile = try #require(first.shelf.addData(payload, name: "fixture.txt"))
        let secondFile = try #require(second.shelf.addData(payload, name: "fixture.txt"))
        #expect(firstFile != secondFile)
        #expect(first.shelf.isOwned(firstFile))
        #expect(second.shelf.isOwned(secondFile))
        #expect(first.shelf.items.map(\.url) == [firstFile])
        #expect(second.shelf.items.map(\.url) == [secondFile])
        first.shelf.clear()
        #expect(!FileManager.default.fileExists(atPath: firstFile.path))
        #expect(FileManager.default.fileExists(atPath: secondFile.path))
        let firstRecovery = DevTools.fixtureRecoveryFolder(for: first.shelf.folder)
        let secondRecovery = DevTools.fixtureRecoveryFolder(for: second.shelf.folder)
        let recovered = try FileManager.default.contentsOfDirectory(at: firstRecovery, includingPropertiesForKeys: nil)
        #expect(recovered.count == 1)
        #expect(try Data(contentsOf: #require(recovered.first)) == payload)
        #expect(!FileManager.default.fileExists(atPath: secondRecovery.path))

        #if EXTENSION_HOST
        // Do not start or invoke permission/open methods on a fixture host:
        // if its backend were accidentally changed, that would touch live apps.
        #expect(first.extensions !== second.extensions)
        #expect(!first.extensions.isStarted && !second.extensions.isStarted)
        #expect(first.extensions.statuses.allSatisfy { $0.state == .notInstalled && !$0.isRunning && $0.location == nil })
        #expect(second.extensions.statuses.allSatisfy { $0.state == .notInstalled && !$0.isRunning && $0.location == nil })
        if let extensionID = first.extensions.statuses.first?.id {
            let secondPreference = second.extensions.status(of: extensionID)?.lifecycle.preference
            first.extensions.setEnabled(true, for: extensionID)
            #expect(first.extensions.status(of: extensionID)?.isEnabled == true)
            #expect(second.extensions.status(of: extensionID)?.lifecycle.preference == secondPreference)
        }
        #endif

        DevTools.clearFixtures()
        #expect(!FileManager.default.fileExists(atPath: first.shelf.folder.path))
        #expect(!FileManager.default.fileExists(atPath: second.shelf.folder.path))
        #expect(!FileManager.default.fileExists(atPath: firstRecovery.path))
        #expect(!FileManager.default.fileExists(atPath: secondRecovery.path))
    }

    @Test func trackedFixtureDefaultsAndFoldersAreClearedWithoutRemovingOtherData() throws {
        let sentinelFolder = FileManager.default.temporaryDirectory.appendingPathComponent("notchako-fixture-test-sentinel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: sentinelFolder, withIntermediateDirectories: true)
        defer {
            DevTools.clearFixtures()
            try? FileManager.default.removeItem(at: sentinelFolder)
        }
        let first = DevTools.fixtureDefaults("cleanup")
        let second = DevTools.fixtureDefaults("cleanup")
        let key = "synthetic-fixture-\(UUID().uuidString)"
        first.set("a", forKey: key)
        second.set("b", forKey: key)
        #expect(first.string(forKey: key) == "a")
        #expect(second.string(forKey: key) == "b")
        let shelf = DevTools.fixtureShelf(store: first)
        let file = try #require(shelf.addData(Data([1, 2, 3]), name: "fixture.bin"))
        let sentinel = sentinelFolder.appendingPathComponent("not-owned.txt")
        try Data("Keep unrelated fixture".utf8).write(to: sentinel)
        shelf.add([sentinel])
        #expect(!shelf.isOwned(sentinel))
        #expect(FileManager.default.fileExists(atPath: file.path))

        DevTools.clearFixtures()
        #expect(first.object(forKey: key) == nil)
        #expect(second.object(forKey: key) == nil)
        #expect(!FileManager.default.fileExists(atPath: shelf.folder.path))
        #expect(FileManager.default.fileExists(atPath: sentinel.path))
        // Termination and snapshot defer may both clean up; cleanup is idempotent.
        DevTools.clearFixtures()
        #expect(FileManager.default.fileExists(atPath: sentinel.path))
    }
}
#endif
