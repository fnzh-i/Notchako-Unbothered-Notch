import Testing
@testable import Notchalant

@MainActor
@Suite struct NotakoTests {
    @Test func notesSplitIntoTitleBodyAndTags() {
        let p = NoteParts("\n# Notako 2.0\nPolish streaks #design\nRecord demo #launch #Design")
        #expect(p.title == "Notako 2.0")
        #expect(p.body == "Polish streaks\nRecord demo")
        #expect(p.tags == ["design", "launch"])          // no repeats, any case
    }

    @Test func emptyNoteHasNoParts() {
        let p = NoteParts("   \n ")
        #expect(p.title.isEmpty && p.body.isEmpty && p.tags.isEmpty)
    }

    @Test func takoIsBuiltIntoTheApp() {
        #expect(TakoMark.image != nil)
        #expect(abs(TakoMark.aspect - 489.0 / 383.0) < 0.01)
    }
}
