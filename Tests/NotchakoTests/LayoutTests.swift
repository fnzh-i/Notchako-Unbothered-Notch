import Foundation
import Testing
@testable import Notchako

@MainActor
@Suite struct LayoutTests {
    private func fresh() -> UserDefaults {
        let name = "layout-\(UUID())"
        return UserDefaults(suiteName: name)!
    }

    @Test func startsWithDefaultAndFocusProfiles() {
        let store = LayoutStore(store: fresh())
        #expect(store.profiles.map(\.name) == ["Default", "Focus"])
        #expect(store.active.name == "Default")
        #expect(store.widgets.map(\.kind) == [.clock, .music])
    }

    @Test func everyChangeIsSavedAndReloaded() {
        let d = fresh()
        let store = LayoutStore(store: d)
        store.add(.notes)
        let note = store.widgets.last!.id
        store.setNoteText(profileID: store.activeID, widgetID: note, text: "hello")
        store.update(note) { $0.size = .large }
        store.duplicateActive()
        store.rename(store.activeID, to: "  Work  ")

        let again = LayoutStore(store: d)
        #expect(again.profiles.count == 3)
        #expect(again.active.name == "Work")
        #expect(again.widgets.map(\.kind) == [.clock, .music, .notes])
        #expect(again.widgets.last?.noteText == "hello")
        #expect(again.widgets.last?.size == .large)
        // The copy has its own widgets, so editing one profile never changes the other.
        #expect(Set(again.widgets.map(\.id)).isDisjoint(with: again.profiles[0].widgets.map(\.id)))
    }

    @Test func switchingProfilesChangesTheWidgets() {
        let store = LayoutStore(store: fresh())
        store.select(store.profiles[1].id)
        #expect(store.widgets.map(\.kind) == [.clock, .calendar, .notes])
        store.select(UUID())                       // unknown id: ignored
        #expect(store.active.name == "Focus")
    }

    @Test func theLastProfileCanNotBeDeleted() {
        let store = LayoutStore(store: fresh())
        store.delete(store.profiles[1].id)
        #expect(store.profiles.count == 1)
        store.delete(store.profiles[0].id)
        #expect(store.profiles.count == 1)
    }

    @Test func deletingTheActiveProfileFallsBack() {
        let store = LayoutStore(store: fresh())
        let focus = store.profiles[1].id
        store.select(focus)
        store.delete(focus)
        #expect(store.active.name == "Default")
    }

    @Test func newNamesNeverClash() {
        let store = LayoutStore(store: fresh())
        store.duplicateActive()
        store.select(store.profiles[0].id)
        store.duplicateActive()
        #expect(store.profiles.map(\.name) == ["Default", "Focus", "Default 2", "Default 3"])
        store.rename(store.activeID, to: "   ")        // blank names are ignored
        #expect(store.active.name == "Default 3")
    }

    @Test func widgetsMoveToTheSpotYouDragTo() {
        let store = LayoutStore(store: fresh())
        store.add(.notes)
        store.add(.calendar)
        let notes = store.widgets[2].id
        store.move(notes, to: 0)
        #expect(store.widgets.map(\.kind) == [.notes, .clock, .music, .calendar])
        store.move(notes, to: 99)
        #expect(store.widgets.map(\.kind) == [.clock, .music, .calendar, .notes])
    }

    @Test func onlyOneClockAndOnePlayer() {
        let store = LayoutStore(store: fresh())
        #expect(!store.canAdd(.clock))
        #expect(!store.canAdd(.music))
        #expect(store.canAdd(.notes))
        store.add(.clock)
        #expect(store.widgets.filter { $0.kind == .clock }.count == 1)
    }

    @Test func newShortcutsComeWithApps() {
        let store = LayoutStore(store: fresh())
        store.add(.shortcuts)
        let apps = store.widgets.last!.apps
        #expect(!apps.isEmpty)
        #expect(apps.allSatisfy { FileManager.default.fileExists(atPath: $0) })
    }

    @Test func clockTextFollowsTheOptions() {
        var c = DateComponents()
        c.year = 2026; c.month = 12; c.day = 12; c.hour = 21; c.minute = 5; c.second = 9
        let date = Calendar.current.date(from: c)!
        let twelve = ClockText(date: date, use24Hour: false, seconds: false)
        #expect(twelve.main == "9:05" && twelve.ampm == "PM")
        let full = ClockText(date: date, use24Hour: true, seconds: true)
        #expect(full.main == "21:05:09" && full.ampm == nil)
        #expect(full.hours == "21" && full.rest == "05:09")
        #expect(DateStyle.hidden.format(date) == nil)
        #expect(DateStyle.full.format(date) != nil)
    }

    // MARK: The notch follows the layout

    private func model() -> NotchModel {
        let d = fresh()
        let m = NotchModel(prefs: Preferences(store: d), layouts: LayoutStore(store: d))
        m.notchSize = CGSize(width: 185, height: 32)
        m.state = .expanded
        return m
    }

    @Test func notchGrowsWithWidgetsAndStaysOnScreen() {
        let m = model()
        let start = m.size
        m.layouts.add(.notes)
        m.layouts.add(.calendar)
        #expect(m.size.width > start.width)
        for _ in 0..<6 { m.layouts.add(.notes) }
        #expect(m.size.width <= NotchModel.maxWidth)
        #expect(m.widgetScale < 1)                // they shrink to fit instead of spilling out
        #expect(!m.canAddWidget(.notes))
    }

    @Test func largeWidgetsMakeItTaller() {
        let m = model()
        let start = m.size.height
        m.layouts.update(m.layouts.widgets[0].id) { $0.size = .large }
        #expect(m.size.height > start)
    }

    @Test func editModeAddsTheToolbarAndShowsTheHiddenPlayer() {
        let m = model()
        #expect(!m.homeWidgets.contains { $0.kind == .music })   // nothing playing
        let h = m.size.height
        m.setEditing(true)
        #expect(m.homeWidgets.contains { $0.kind == .music })
        #expect(m.size.height == h + NotchModel.editBarHeight + NotchModel.editBarGap)
        #expect(m.widgetRowHeight > 90)
        m.setEditing(false)
        #expect(m.size.height == h)
    }

    @Test func editingAndTypingKeepTheNotchOpen() {
        let m = model()
        m.setEditing(true)
        #expect(m.isSticky)
        m.hoverEnded()
        #expect(m.state == .expanded)
        m.clickedOutside()
        #expect(m.state == .collapsed)
        #expect(!m.isEditing)

        m.state = .expanded
        m.setTyping(true)
        #expect(m.isSticky)
        m.clickedOutside()
        #expect(m.state == .collapsed && !m.isTyping)
    }

    @Test func leavingHomeEndsEditing() {
        let m = model()
        m.setEditing(true)
        m.show(.shelf)
        #expect(!m.isEditing)
    }
}
