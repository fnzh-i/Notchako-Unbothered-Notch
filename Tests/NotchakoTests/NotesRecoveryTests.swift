import Foundation
import Testing
@testable import Notchako

@MainActor
private final class FaultingLayoutPersistence: LayoutPersistence {
    var data: Data?
    var old: (profiles: Data, activeID: UUID)?
    var failCommit = false
    var failReadAfterCommit = false
    var retires = 0
    var writes = 0
    func readCurrent() throws -> Data? {
        if failReadAfterCommit && writes > 0 { throw LayoutPersistenceError.unavailable }
        return data
    }
    func readLegacy() throws -> (profiles: Data, activeID: UUID)? { old }
    func commit(_ bytes: Data, replacing expected: Data?) throws {
        guard !failCommit else { throw LayoutPersistenceError.unavailable }
        guard expected == data else { throw LayoutPersistenceError.stale }
        data = bytes; writes += 1
    }
    func retireLegacy(matching expected: (profiles: Data, activeID: UUID)) throws {
        guard old?.profiles == expected.profiles, old?.activeID == expected.activeID else { throw LayoutPersistenceError.stale }
        old = nil; retires += 1
    }
}

@MainActor @Suite struct NotesRecoveryTests {
    private func note(_ store: LayoutStore, _ text: String) throws -> UUID {
        store.add(.notes)
        let widget = try #require(store.widgets.last)
        #expect(widget.kind == .notes)
        #expect(store.setNoteText(profileID: store.activeID, widgetID: widget.id, text: text))
        return widget.id
    }
    private func fresh() -> UserDefaults {
        UserDefaults(suiteName: "note-recovery-tests-\(UUID())")!
    }

    @Test func allDestructiveActionsCaptureExactTextAndRestoreNeverOverwrites() throws {
        let persistence = MemoryLayoutPersistence(), store = LayoutStore(persistence: persistence)
        let original = "  title\r\n#tag Cafe\u{301} 👋\n  "
        let first = try note(store, original)
        #expect(store.clearNote(first))
        #expect(store.widgets.first(where: { $0.id == first })?.noteText == "")
        let second = try note(store, original)
        #expect(store.remove(second))
        let sourceProfile = try #require(store.addBlank())
        let third = try note(store, "one"), fourth = try note(store, "two")
        #expect(store.delete(sourceProfile))
        let reloaded = LayoutStore(persistence: persistence)
        #expect(reloaded.recoveredNotes.count == 4)
        #expect(Set(reloaded.recoveredNotes.map(\.widgetID)) == [first, second, third, fourth])
        #expect(reloaded.recoveredNotes[0].text.utf8.elementsEqual(original.utf8))
        #expect(reloaded.recoveredNotes[1].text.utf8.elementsEqual(original.utf8))
        #expect(reloaded.recoveredNotes[0].cause == .cleared)
        #expect(reloaded.recoveredNotes[1].cause == .widgetRemoved)
        #expect(reloaded.recoveredNotes[2].cause == .profileDeleted)
        let recovered = reloaded.recoveredNotes[0]
        let existing = try note(reloaded, "untouched")
        let before = Set(reloaded.widgets.map(\.id))
        #expect(reloaded.restore(recovered.id, to: reloaded.activeID))
        #expect(!reloaded.restore(recovered.id, to: reloaded.activeID))
        #expect(reloaded.widgets.first(where: { $0.id == existing })?.noteText == "untouched")
        let restored = try #require(reloaded.widgets.last)
        #expect(!before.contains(restored.id))
        #expect(restored.textBytesEqual(original))
        #expect(reloaded.recoveredNotes.count == 3)
        let deleting = reloaded.recoveredNotes[0].id
        #expect(reloaded.permanentlyDelete([deleting]))
        #expect(LayoutStore(persistence: persistence).recoveredNotes.count == 2)
    }

    @Test func validLegacyMigratesOnlyAfterVerifiedWriteAndMalformedDataIsPreserved() throws {
        let defaults = fresh(), id = UUID()
        var widget = WidgetConfig(kind: .notes); widget.noteText = "legacy\n#exact"
        let old = try JSONEncoder().encode([LayoutProfile(id: id, name: "Saved", widgets: [widget])])
        defaults.set(old, forKey: "layoutProfiles"); defaults.set(id.uuidString, forKey: "activeLayout")
        let store = LayoutStore(store: defaults)
        #expect(store.widgets.first?.noteText == widget.noteText)
        #expect(defaults.data(forKey: DefaultsLayoutPersistence.key) == nil)
        #expect(defaults.data(forKey: "layoutProfiles") == old)
        #expect(store.clearNote(widget.id))
        #expect(defaults.object(forKey: "layoutProfiles") == nil)
        #expect(defaults.object(forKey: "activeLayout") == nil)
        #expect(LayoutStore(store: defaults).recoveredNotes.first?.text == widget.noteText)
        let broken = Data("invalid".utf8)
        defaults.set(broken, forKey: DefaultsLayoutPersistence.key)
        defaults.set(old, forKey: "layoutProfiles"); defaults.set(id.uuidString, forKey: "activeLayout")
        let malformed = LayoutStore(store: defaults)
        #expect(malformed.isReadOnly)
        malformed.add(.notes)
        #expect(defaults.data(forKey: DefaultsLayoutPersistence.key) == broken)
        #expect(defaults.data(forKey: "layoutProfiles") == old)
        let partial = fresh(); partial.set(old, forKey: "layoutProfiles")
        let partialStore = LayoutStore(store: partial)
        #expect(partialStore.isReadOnly)
        #expect(partial.data(forKey: "layoutProfiles") == old)
    }

    @Test func failedSaveOrStaleReadbackNeverPublishesDestruction() throws {
        let backend = FaultingLayoutPersistence(), store = LayoutStore(persistence: backend)
        let widget = try note(store, "keep me"), originalState = store.state, originalBytes = backend.data
        backend.failCommit = true
        #expect(!store.clearNote(widget))
        #expect(store.state == originalState)
        #expect(backend.data == originalBytes)
        backend.failCommit = false; backend.failReadAfterCommit = true
        #expect(!store.clearNote(widget))
        #expect(store.state == originalState)
        #expect(store.isReadOnly)
        let staleBackend = MemoryLayoutPersistence(), staleStore = LayoutStore(persistence: staleBackend)
        let staleWidget = try note(staleStore, "still here")
        staleBackend.data = Data("other bytes".utf8)
        #expect(!staleStore.remove(staleWidget))
        #expect(staleStore.widgets.contains(where: { $0.id == staleWidget }))
        #expect(staleStore.isReadOnly)
    }

    @Test func archiveCapRejectsWholeProfileAndEditorCannotRewriteAnotherProfile() throws {
        let backend = MemoryLayoutPersistence(), store = LayoutStore(persistence: backend)
        let original = store.activeID
        for index in 0..<LayoutStore.maximumRecoveredCount {
            let id = try note(store, "note \(index)")
            #expect(store.remove(id))
        }
        #expect(store.recoveredNotes.count == LayoutStore.maximumRecoveredCount)
        let other = try #require(store.addBlank()), id = try note(store, "preserve")
        let before = store.state, bytes = backend.data
        #expect(!store.delete(other)); #expect(store.state == before); #expect(backend.data == bytes)
        #expect(!store.clearNote(id)); #expect(!store.remove(id))
        store.select(original)
        #expect(!store.setNoteText(profileID: other, widgetID: id, text: "stale"))
        store.select(other); #expect(store.widgets.last?.noteText == "preserve")
        store.update(id) { $0.noteText = "bypass" }
        #expect(store.widgets.last?.noteText == "preserve")
    }

    @Test func byteLimitFailsClosedAndUnknownSchemaDoesNotLoad() throws {
        let backend = MemoryLayoutPersistence(), store = LayoutStore(persistence: backend)
        let widget = try note(store, String(repeating: "x", count: LayoutStore.maximumRecoveredBytes))
        let state = store.state
        #expect(!store.clearNote(widget)); #expect(store.state == state)
        var invalid = state; invalid.version = 2
        backend.data = try JSONEncoder().encode(invalid)
        #expect(LayoutStore(persistence: backend).isReadOnly)
        invalid.version = 1; invalid.activeID = UUID()
        backend.data = try JSONEncoder().encode(invalid)
        #expect(LayoutStore(persistence: backend).isReadOnly)
    }

    @Test func isolatedFileBackendRoundTripAndStaleCompare() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("note-layout-test-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = fresh()
        let first = LayoutStore(persistence: FileLayoutPersistence(folder: root, legacy: defaults))
        let id = try note(first, "persisted")
        let second = LayoutStore(persistence: FileLayoutPersistence(folder: root, legacy: defaults))
        #expect(second.widgets.last?.noteText == "persisted")
        #expect(first.clearNote(id))
        #expect(!second.remove(id)); #expect(second.isReadOnly)
        let third = LayoutStore(persistence: FileLayoutPersistence(folder: root, legacy: defaults))
        #expect(third.recoveredNotes.first?.text == "persisted")
        #expect(third.widgets.last?.noteText == "")
    }
}

private extension WidgetConfig {
    func textBytesEqual(_ value: String) -> Bool { noteText.utf8.elementsEqual(value.utf8) }
}
