import Foundation
import Observation
import SwiftUI

// MARK: - Widgets

enum WidgetKind: String, Codable, CaseIterable, Identifiable {
    case clock, music, calendar, notes, shortcuts
    var id: Self { self }

    var title: String {
        switch self {
        case .clock: "Clock"
        case .music: "Now Playing"
        case .calendar: "Calendar"
        case .notes: "Notes"
        case .shortcuts: "App Shortcuts"
        }
    }

    var symbol: String {
        switch self {
        case .clock: "clock"
        case .music: "music.note"
        case .calendar: "calendar"
        case .notes: "note.text"
        case .shortcuts: "square.grid.2x2"
        }
    }

    /// Only one clock and one music player make sense; the rest can repeat.
    var allowsMany: Bool { self == .notes || self == .shortcuts || self == .calendar }
}

enum WidgetSize: String, Codable, CaseIterable, Identifiable {
    case small, medium, large
    var id: Self { self }
    var letter: String { ["S", "M", "L"][WidgetSize.allCases.firstIndex(of: self)!] }
    var next: WidgetSize { self == .small ? .medium : self == .medium ? .large : .small }
}

enum ClockStyle: String, Codable, CaseIterable, Identifiable {
    case classic, stacked, compact, minimal
    var id: Self { self }
    var title: String { rawValue.capitalized }
}

enum DateStyle: String, Codable, CaseIterable, Identifiable {
    case full, short, numeric, hidden
    var id: Self { self }
    /// The menu shows each style using today's date.
    var title: String { format(Date()) ?? "No Date" }

    func format(_ date: Date) -> String? {
        switch self {
        case .full: date.formatted(.dateTime.weekday(.wide).month().day())
        case .short: date.formatted(.dateTime.weekday(.abbreviated).day())
        case .numeric: date.formatted(date: .numeric, time: .omitted)
        case .hidden: nil
        }
    }
}

/// One widget on the home page, with its own options.
struct WidgetConfig: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: WidgetKind
    var size: WidgetSize = .medium
    // Clock
    var clockStyle: ClockStyle = .classic
    var use24Hour = false
    var showSeconds = false
    var dateStyle: DateStyle = .full
    // Calendar
    var includeTomorrow = true
    // Notes
    var noteText = ""
    // App shortcuts (paths to .app bundles)
    var apps: [String] = []

    /// How wide this widget is in the notch.
    var width: CGFloat {
        let s = WidgetSize.allCases.firstIndex(of: size)!
        switch kind {
        case .clock:
            let base: [CGFloat] = clockStyle == .compact ? [170, 210, 260] : [118, 158, 200]
            return base[s] + (showSeconds ? 30 : 0)
        case .music: return [250, 320, 380][s]
        case .calendar: return [128, 190, 250][s]
        case .notes: return [140, 200, 260][s]
        case .shortcuts: return [98, 146, 194][s]
        }
    }
}

/// A saved arrangement of widgets.
struct LayoutProfile: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var widgets: [WidgetConfig]
}

extension LayoutProfile {
    static let defaults: [LayoutProfile] = [
        LayoutProfile(name: "Default", widgets: [
            WidgetConfig(kind: .clock), WidgetConfig(kind: .music),
        ]),
        LayoutProfile(name: "Focus", widgets: [
            WidgetConfig(kind: .clock, size: .small, clockStyle: .stacked, dateStyle: .short),
            WidgetConfig(kind: .calendar),
            WidgetConfig(kind: .notes),
        ]),
    ]
}

// MARK: - Store

/// All layout profiles, which one is active, and every change to them.
/// Saved to UserDefaults as JSON after each change.
@Observable
@MainActor
final class LayoutStore {
    private(set) var profiles: [LayoutProfile]
    private(set) var activeID: UUID

    @ObservationIgnored private let store: UserDefaults

    init(store: UserDefaults = EditionStorage.preferences) {
        self.store = store
        let list: [LayoutProfile]
        if let data = store.data(forKey: "layoutProfiles"),
           let saved = try? JSONDecoder().decode([LayoutProfile].self, from: data), !saved.isEmpty {
            list = saved
        } else {
            list = LayoutProfile.defaults
        }
        let savedActive = store.string(forKey: "activeLayout").flatMap(UUID.init(uuidString:))
        profiles = list
        activeID = list.first { $0.id == savedActive }?.id ?? list[0].id
    }

    var active: LayoutProfile { profiles.first { $0.id == activeID } ?? profiles[0] }
    var widgets: [WidgetConfig] { active.widgets }

    // MARK: Profiles

    func select(_ id: UUID) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        activeID = id
        save()
    }

    /// Copies the current layout into a new profile and switches to it.
    @discardableResult
    func duplicateActive() -> UUID {
        var copy = active
        copy.id = UUID()
        copy.name = uniqueName(base: active.name)
        copy.widgets = copy.widgets.map { var w = $0; w.id = UUID(); return w }
        profiles.append(copy)
        activeID = copy.id
        save()
        return copy.id
    }

    @discardableResult
    func addBlank() -> UUID {
        let p = LayoutProfile(name: uniqueName(base: "Profile"), widgets: [WidgetConfig(kind: .clock)])
        profiles.append(p)
        activeID = p.id
        save()
        return p.id
    }

    func rename(_ id: UUID, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[i].name = String(clean.prefix(24))
        save()
    }

    /// Deletes a profile. The last one can't be deleted.
    func delete(_ id: UUID) {
        guard profiles.count > 1, let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles.remove(at: i)
        if activeID == id { activeID = profiles[max(0, i - 1)].id }
        save()
    }

    private func uniqueName(base: String) -> String {
        let root = base.replacingOccurrences(of: #" \d+$"#, with: "", options: .regularExpression)
        var n = 2
        while profiles.contains(where: { $0.name == "\(root) \(n)" }) { n += 1 }
        return "\(root) \(n)"
    }

    // MARK: Widgets (always on the active profile)

    func canAdd(_ kind: WidgetKind) -> Bool {
        kind.allowsMany || !widgets.contains { $0.kind == kind }
    }

    func add(_ kind: WidgetKind) {
        guard canAdd(kind) else { return }
        var w = WidgetConfig(kind: kind)
        if kind == .shortcuts { w.apps = Self.starterApps }
        edit { $0.append(w) }
    }

    /// A few built-in apps so a new shortcuts widget isn't empty.
    static var starterApps: [String] {
        ["/System/Library/CoreServices/Finder.app", "/Applications/Safari.app",
         "/System/Applications/Notes.app", "/System/Applications/Calendar.app",
         "/System/Applications/System Settings.app"]
            .filter { FileManager.default.fileExists(atPath: $0) }
    }

    func remove(_ id: UUID) { edit { $0.removeAll { $0.id == id } } }

    /// Moves a widget to a new position (used while dragging).
    func move(_ id: UUID, to index: Int) {
        edit { list in
            guard let from = list.firstIndex(where: { $0.id == id }) else { return }
            let item = list.remove(at: from)
            list.insert(item, at: min(max(index, 0), list.count))
        }
    }

    /// Changes one widget's options.
    func update(_ id: UUID, _ change: (inout WidgetConfig) -> Void) {
        edit { list in
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            change(&list[i])
        }
    }

    private func edit(_ change: (inout [WidgetConfig]) -> Void) {
        guard let i = profiles.firstIndex(where: { $0.id == activeID }) else { return }
        change(&profiles[i].widgets)
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(profiles) { store.set(data, forKey: "layoutProfiles") }
        store.set(activeID.uuidString, forKey: "activeLayout")
    }
}
