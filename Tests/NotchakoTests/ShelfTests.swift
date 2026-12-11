import Foundation
import Testing
@testable import Notchako

@MainActor @Suite struct ShelfTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shelf-test-\(UUID())")
    var defaults: UserDefaults { UserDefaults(suiteName: "shelf-\(dir.lastPathComponent)")! }

    private func makeFile(_ name: String) throws -> URL {
        let docs = dir.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let url = docs.appendingPathComponent(name)
        try Data("hello".utf8).write(to: url)
        return url
    }

    // Test files live in a temporary folder, so most tests turn off the temp-file copying.
    private func shelf(keepTemp: Bool = false) -> ShelfStore {
        ShelfStore(store: defaults, folder: dir.appendingPathComponent("Shelf"), keepsTemporaryFiles: keepTemp)
    }

    @Test func renamedOrMovedFilesStayOnTheShelf() throws {
        let a = try makeFile("draft.txt")
        let s = shelf()
        s.add([a])
        let moved = dir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
        let newURL = moved.appendingPathComponent("final.txt")
        try FileManager.default.moveItem(at: a, to: newURL)
        s.prune()
        #expect(s.items.map(\.name) == ["final.txt"])
        // And it's still there after quitting and opening the app again.
        #expect(shelf().items.map { $0.url.resolvingSymlinksInPath() } == [newURL.resolvingSymlinksInPath()])
    }

    @Test func filesInTemporaryFoldersAreKeptSafe() throws {
        let temp = try makeFile("Screenshot.png")
        #expect(ShelfStore.isTemporary(temp))
        #expect(!ShelfStore.isTemporary(URL(fileURLWithPath: NSHomeDirectory() + "/Documents/a.txt")))
        let s = shelf(keepTemp: true)
        s.add([temp])
        let kept = try #require(s.items.first)
        #expect(s.isOwned(kept.url))                       // copied into the shelf folder
        try FileManager.default.removeItem(at: temp)       // macOS empties the temp folder…
        #expect(shelf(keepTemp: true).items.map(\.name) == ["Screenshot.png"])   // …still there
        s.add([kept.url])                                  // never copied twice
        #expect(s.items.count == 1)
    }

    @Test func survivesAFullRestart() throws {
        let a = try makeFile("a.txt"), b = try makeFile("b.txt")
        shelf().add([a, b])
        defaults.synchronize()
        // A brand-new store reading the same saved settings = the app after a restart.
        let reopened = ShelfStore(store: UserDefaults(suiteName: "shelf-\(dir.lastPathComponent)")!,
                                  folder: dir.appendingPathComponent("Shelf"), keepsTemporaryFiles: false)
        #expect(reopened.items.map(\.name) == ["a.txt", "b.txt"])
    }

    @Test func addsFilesOnceAndRemembersThemAfterRestart() throws {
        let a = try makeFile("a.txt"), b = try makeFile("b.pdf")
        let s = shelf()
        s.add([a, b, a])
        #expect(s.items.map(\.name) == ["a.txt", "b.pdf"])
        #expect(shelf().items.map(\.name) == ["a.txt", "b.pdf"])
    }

    @Test func removingNeverDeletesYourOwnFiles() throws {
        let a = try makeFile("keep.txt")
        let s = shelf()
        s.add([a])
        s.remove(s.items[0])
        #expect(s.items.isEmpty)
        #expect(FileManager.default.fileExists(atPath: a.path))
    }

    @Test func droppedImagesAreSavedAsRealFilesAndCleanedUp() throws {
        let s = shelf()
        let url = try #require(s.addData(Data([0x89, 0x50]), name: "photo.png"))
        let again = try #require(s.addData(Data([1]), name: "photo.png"))
        #expect(url.lastPathComponent == "photo.png")
        #expect(again.lastPathComponent == "photo 2.png")      // never overwrites
        #expect(s.isOwned(url))
        s.clear()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func filesMovedElsewhereDisappearFromTheShelf() throws {
        let a = try makeFile("moved.txt")
        let s = shelf()
        s.add([a])
        try FileManager.default.removeItem(at: a)
        s.prune()
        #expect(s.items.isEmpty)
    }

    @Test func dragProviderGivesTheFullFile() throws {
        let a = try makeFile("full.txt")
        let s = shelf()
        s.add([a])
        let p = s.dragProvider(for: s.items[0])
        #expect(p.hasItemConformingToTypeIdentifier("public.file-url"))
    }

    @Test func filenamesAreSafe() {
        #expect(ShelfStore.filename("a/b:c", ext: "txt") == "a-b-c.txt")
        #expect(ShelfStore.filename("pic.PNG", ext: "png") == "pic.PNG")
        #expect(ShelfStore.filename("  ", ext: "webloc") == "Item.webloc")
    }

    @Test func draggingAFileOpensTheShelfAndDraggingOutKeepsItOpen() {
        let model = NotchModel(prefs: Preferences(store: defaults), shelf: shelf())
        model.fileDragEntered()
        #expect(model.state == .expanded && model.page == .shelf)
        model.dragOutBegan()
        model.hoverEnded()                 // mouse leaves while dragging out
        #expect(model.state == .expanded)  // still open until you let go
        model.mouseUp()
        #expect(!model.draggingOut)
    }

    @Test func droppedFilesAndTextBecomeRealFilesForAirDrop() async throws {
        let a = try makeFile("send.txt")
        let out = dir.appendingPathComponent("airdrop")
        let providers = [NSItemProvider(contentsOf: a)!, NSItemProvider(object: "Hello there" as NSString)]
        let urls: [URL] = await withCheckedContinuation { c in
            let ok = ShelfStore.resolveFiles(providers, savingInto: out) { c.resume(returning: $0) }
            #expect(ok)
        }
        #expect(urls.count == 2)
        #expect(urls.contains { $0.lastPathComponent == "send.txt" })
        let saved = try #require(urls.first { $0.pathExtension == "txt" && $0.lastPathComponent != "send.txt" })
        #expect(try String(contentsOf: saved, encoding: .utf8) == "Hello there")
    }
}

@Suite struct ShelfScrollTests {
    @Test func barOnlyShowsWhenThereIsMore() {
        #expect(!ShelfScroll(offset: 0, content: 300, visible: 400).overflows)
        #expect(ShelfScroll(offset: 0, content: 800, visible: 400).overflows)
    }

    @Test func thumbFollowsTheScroll() {
        var s = ShelfScroll(offset: 0, content: 800, visible: 400)
        #expect(s.thumbLength == 0.5 && s.thumbStart == 0)
        s.offset = 400                                  // scrolled to the end
        #expect(s.thumbStart == 0.5)
        s.offset = 200
        #expect(s.thumbStart == 0.25)
    }

    @Test func clickingTheBarScrollsThere() {
        let s = ShelfScroll(offset: 0, content: 800, visible: 400)
        #expect(s.offset(at: 0) == 0)
        #expect(s.offset(at: 1) == 400)
        #expect(s.offset(at: 0.5) == 200)
    }
}

@Suite struct ShelfDragTests {
    @Test func sidewaysScrollsAndPullingOutTakesTheFile() {
        #expect(ShelfDragIntent.classify(CGSize(width: 3, height: 1), current: .undecided) == .undecided)
        #expect(ShelfDragIntent.classify(CGSize(width: -20, height: 4), current: .undecided) == .scroll)
        #expect(ShelfDragIntent.classify(CGSize(width: 3, height: 18), current: .undecided) == .takeOut)
        #expect(ShelfDragIntent.classify(CGSize(width: 2, height: -15), current: .undecided) == .takeOut)
    }

    @Test func aScrollOnlyTurnsIntoTakingOutWhenPulledFarOut() {
        #expect(ShelfDragIntent.classify(CGSize(width: -80, height: 30), current: .scroll) == .scroll)
        #expect(ShelfDragIntent.classify(CGSize(width: -80, height: 60), current: .scroll) == .takeOut)
        #expect(ShelfDragIntent.classify(.zero, current: .takeOut) == .takeOut)
    }

    @Test func scrollingStopsAtBothEnds() {
        let s = ShelfScroll(offset: 0, content: 800, visible: 400)
        #expect(s.clamped(-50) == 0)
        #expect(s.clamped(250) == 250)
        #expect(s.clamped(900) == 400)
        #expect(ShelfScroll(offset: 0, content: 300, visible: 400).clamped(100) == 0)
    }
}

/// Notchalant → Notchako rename: the old shelf folder and saved items carry over.
@Suite struct ShelfRenameTests {
    @Test func movesOldFolderAndRewritesSavedPaths() throws {
        let fm = FileManager.default
        let support = fm.temporaryDirectory.appendingPathComponent("rename-\(UUID().uuidString)")
        let oldShelf = support.appendingPathComponent("Notchalant/Shelf")
        try fm.createDirectory(at: oldShelf, withIntermediateDirectories: true)
        try Data("hi".utf8).write(to: oldShelf.appendingPathComponent("note.txt"))
        let store = UserDefaults(suiteName: "notchako.tests.rename.\(UUID().uuidString)")!
        store.set([oldShelf.appendingPathComponent("note.txt").path, "/Users/me/Desktop/mine.png"], forKey: "shelfItems")

        ShelfStore.moveLegacyFolder(store: store, support: support)

        let newFile = support.appendingPathComponent("Notchako/Shelf/note.txt")
        #expect(fm.fileExists(atPath: newFile.path))
        #expect(!fm.fileExists(atPath: support.appendingPathComponent("Notchalant").path))
        #expect(store.stringArray(forKey: "shelfItems") == [newFile.path, "/Users/me/Desktop/mine.png"])

        // Running again changes nothing.
        ShelfStore.moveLegacyFolder(store: store, support: support)
        #expect(fm.fileExists(atPath: newFile.path))
        try? fm.removeItem(at: support)
    }
}
