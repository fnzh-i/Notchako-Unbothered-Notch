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

enum NoteRemovalCause: String, Codable { case cleared, widgetRemoved, profileDeleted }

struct RecoveredNote: Codable, Identifiable, Equatable {
    let id: UUID
    let profileID: UUID
    let profileName: String
    let widgetID: UUID
    let size: WidgetSize
    let text: String
    let cause: NoteRemovalCause
    let deletedAt: Date
}

struct LayoutState: Codable, Equatable {
    var version = 1
    var profiles: [LayoutProfile]
    var activeID: UUID
    var recoveredNotes: [RecoveredNote] = []
}

/// All live layouts and recovered notes share one staged, validated record.
/// Malformed storage is never replaced with a default or stale legacy record.
@Observable
@MainActor
final class LayoutStore {
    static let maximumStateBytes = 8 * 1024 * 1024
    static let maximumRecoveredBytes = 1024 * 1024
    static let maximumRecoveredCount = 100
    private(set) var state: LayoutState
    private(set) var issue: String?
    private(set) var isReadOnly = false
    @ObservationIgnored private let persistence: LayoutPersistence
    @ObservationIgnored private var savedBytes: Data?
    @ObservationIgnored private var legacySnapshot: (profiles: Data, activeID: UUID)?

    static func production() -> LayoutStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = support.appendingPathComponent(EditionStorage.folderName, isDirectory: true)
            .appendingPathComponent("Layouts", isDirectory: true)
        return LayoutStore(persistence: FileLayoutPersistence(folder: folder, legacy: EditionStorage.preferences))
    }
    convenience init(store: UserDefaults) { self.init(persistence: DefaultsLayoutPersistence(store)) }
    convenience init() { self.init(persistence: MemoryLayoutPersistence()) }
    init(persistence: LayoutPersistence) {
        self.persistence = persistence
        let fallback = LayoutProfile(name: "Recovery required", widgets: [])
        state = LayoutState(profiles: [fallback], activeID: fallback.id)
        do {
            if let bytes = try persistence.readCurrent() {
                savedBytes = bytes
                state = try Self.decode(bytes)
            } else if let old = try persistence.readLegacy() {
                guard old.profiles.count <= Self.maximumStateBytes else { throw LayoutPersistenceError.tooLarge }
                try Self.validateProfileShape(JSONSerialization.jsonObject(with: old.profiles))
                let list = try JSONDecoder().decode([LayoutProfile].self, from: old.profiles)
                let candidate = LayoutState(profiles: list, activeID: old.activeID)
                try Self.validate(candidate)
                state = candidate
                legacySnapshot = old  // retire only after a verified new record
            } else {
                let defaults = LayoutProfile.defaults
                state = LayoutState(profiles: defaults, activeID: defaults[0].id)
            }
        } catch {
            isReadOnly = true
            issue = "Saved layouts could not be read. The original data was kept; editing and recovery are unavailable."
        }
    }

    var profiles: [LayoutProfile] { state.profiles }
    var activeID: UUID { state.activeID }
    var active: LayoutProfile { profiles.first { $0.id == activeID } ?? profiles[0] }
    var widgets: [WidgetConfig] { active.widgets }
    var recoveredNotes: [RecoveredNote] { state.recoveredNotes }

    private static func decode(_ data: Data) throws -> LayoutState {
        guard data.count <= maximumStateBytes else { throw LayoutPersistenceError.tooLarge }
        guard let dictionary = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(dictionary.keys) == Set(["version", "profiles", "activeID", "recoveredNotes"]) else { throw LayoutPersistenceError.malformed }
        try validateProfileShape(dictionary["profiles"] as Any)
        guard let recovered = dictionary["recoveredNotes"] as? [[String: Any]],
              recovered.allSatisfy({ Set($0.keys) == Set(["id", "profileID", "profileName", "widgetID", "size", "text", "cause", "deletedAt"]) }) else { throw LayoutPersistenceError.malformed }
        let value = try JSONDecoder().decode(LayoutState.self, from: data)
        try validate(value)
        return value
    }
    private static func validateProfileShape(_ object: Any) throws {
        guard let profiles = object as? [[String: Any]] else { throw LayoutPersistenceError.malformed }
        for profile in profiles {
            guard Set(profile.keys) == Set(["id", "name", "widgets"]), let widgets = profile["widgets"] as? [[String: Any]],
                  widgets.allSatisfy({ Set($0.keys) == Set(["id", "kind", "size", "clockStyle", "use24Hour", "showSeconds", "dateStyle", "includeTomorrow", "noteText", "apps"]) }) else { throw LayoutPersistenceError.malformed }
        }
    }
    private static func validate(_ value: LayoutState) throws {
        guard value.version == 1, !value.profiles.isEmpty, value.profiles.count <= 256,
              Set(value.profiles.map(\.id)).count == value.profiles.count,
              value.profiles.contains(where: { $0.id == value.activeID }),
              value.profiles.allSatisfy({ !$0.name.isEmpty && $0.widgets.count <= 256 }),
              Set(value.profiles.flatMap(\.widgets).map(\.id)).count == value.profiles.flatMap(\.widgets).count,
              Set(value.recoveredNotes.map(\.id)).count == value.recoveredNotes.count,
              value.recoveredNotes.allSatisfy({ !$0.text.isEmpty && !$0.profileName.isEmpty && $0.deletedAt.timeIntervalSinceReferenceDate.isFinite }) else { throw LayoutPersistenceError.malformed }
        guard value.recoveredNotes.count <= maximumRecoveredCount,
              try JSONEncoder().encode(value.recoveredNotes).count <= maximumRecoveredBytes else { throw LayoutPersistenceError.tooLarge }
    }
    private func reject(_ message: String) { issue = message }
    func clearIssue() { if !isReadOnly { issue = nil } }

    @discardableResult private func transact(_ candidate: LayoutState) -> Bool {
        guard !isReadOnly else { return false }
        do {
            try Self.validate(candidate)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let bytes = try encoder.encode(candidate)
            guard bytes.count <= Self.maximumStateBytes else { throw LayoutPersistenceError.tooLarge }
            do { try persistence.commit(bytes, replacing: savedBytes) }
            catch {
                // The backing may have advanced independently. Do not guess,
                // publish or retry an uncertain destructive transaction.
                do { if try persistence.readCurrent() != savedBytes { isReadOnly = true } }
                catch { isReadOnly = true }
                throw error
            }
            do {
                guard try persistence.readCurrent() == bytes else { throw LayoutPersistenceError.unavailable }
            } catch { isReadOnly = true; throw error }
            savedBytes = bytes
            state = candidate
            issue = nil
            if let old = legacySnapshot {
                do { try persistence.retireLegacy(matching: old); legacySnapshot = nil }
                catch { reject("Layout saved, but old local preferences changed or could not be retired. They were kept.") }
            }
            return true
        } catch LayoutPersistenceError.tooLarge {
            reject("Notes recovery or layout storage is full. Restore or permanently delete a recovered note before removing more.")
        } catch {
            reject(isReadOnly ? "Saved layouts changed or could not be verified. Editing is paused to protect your notes." : "Could not save changes. Your notes and layout were kept.")
        }
        return false
    }

    func select(_ id: UUID) {
        guard id != activeID, profiles.contains(where: { $0.id == id }) else { return }
        var next = state; next.activeID = id; transact(next)
    }
    @discardableResult func duplicateActive() -> UUID? {
        var copy = active; copy.id = UUID(); copy.name = uniqueName(base: active.name)
        copy.widgets = copy.widgets.map { var w = $0; w.id = UUID(); return w }
        var next = state; next.profiles.append(copy); next.activeID = copy.id
        return transact(next) ? copy.id : nil
    }
    @discardableResult func addBlank() -> UUID? {
        let p = LayoutProfile(name: uniqueName(base: "Profile"), widgets: [WidgetConfig(kind: .clock)])
        var next = state; next.profiles.append(p); next.activeID = p.id
        return transact(next) ? p.id : nil
    }
    func rename(_ id: UUID, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        var next = state; next.profiles[i].name = String(clean.prefix(24)); transact(next)
    }
    private func recovered(_ widget: WidgetConfig, profile: LayoutProfile, cause: NoteRemovalCause) -> RecoveredNote? {
        guard widget.kind == .notes, !widget.noteText.isEmpty else { return nil }
        return RecoveredNote(id: UUID(), profileID: profile.id, profileName: profile.name, widgetID: widget.id,
                             size: widget.size, text: widget.noteText, cause: cause, deletedAt: Date())
    }
    @discardableResult func delete(_ id: UUID) -> Bool {
        guard profiles.count > 1, let i = profiles.firstIndex(where: { $0.id == id }) else { return false }
        let profile = profiles[i]
        var next = state
        next.recoveredNotes.append(contentsOf: profile.widgets.compactMap { recovered($0, profile: profile, cause: .profileDeleted) })
        next.profiles.remove(at: i)
        if activeID == id { next.activeID = next.profiles[max(0, i - 1)].id }
        return transact(next)
    }
    private func uniqueName(base: String) -> String {
        let root = base.replacingOccurrences(of: #" \d+$"#, with: "", options: .regularExpression)
        var n = 2
        while profiles.contains(where: { $0.name == "\(root) \(n)" }) { n += 1 }
        return "\(root) \(n)"
    }
    func canAdd(_ kind: WidgetKind) -> Bool { !isReadOnly && (kind.allowsMany || !widgets.contains { $0.kind == kind }) }
    func add(_ kind: WidgetKind) {
        guard canAdd(kind) else { return }
        var w = WidgetConfig(kind: kind)
        if kind == .shortcuts { w.apps = Self.starterApps }
        edit { $0.append(w) }
    }
    static var starterApps: [String] {
        ["/System/Library/CoreServices/Finder.app", "/Applications/Safari.app",
         "/System/Applications/Notes.app", "/System/Applications/Calendar.app",
         "/System/Applications/System Settings.app"]
            .filter { FileManager.default.fileExists(atPath: $0) }
    }
    @discardableResult func remove(_ id: UUID) -> Bool {
        guard let i = profiles.firstIndex(where: { $0.id == activeID }), let widget = widgets.first(where: { $0.id == id }) else { return false }
        var next = state
        if let note = recovered(widget, profile: active, cause: .widgetRemoved) { next.recoveredNotes.append(note) }
        next.profiles[i].widgets.removeAll { $0.id == id }
        return transact(next)
    }
    @discardableResult func clearNote(_ id: UUID) -> Bool {
        guard let i = profiles.firstIndex(where: { $0.id == activeID }),
              let j = widgets.firstIndex(where: { $0.id == id }),
              let note = recovered(widgets[j], profile: active, cause: .cleared) else { return false }
        var next = state; next.recoveredNotes.append(note); next.profiles[i].widgets[j].noteText = ""
        return transact(next)
    }
    @discardableResult func setNoteText(profileID: UUID, widgetID: UUID, text: String) -> Bool {
        guard activeID == profileID, let i = profiles.firstIndex(where: { $0.id == profileID }),
              let j = profiles[i].widgets.firstIndex(where: { $0.id == widgetID && $0.kind == .notes }) else { return false }
        guard text.utf8.count <= Self.maximumStateBytes else { reject("Note is too large to save. Shorten it before editing further."); return false }
        if profiles[i].widgets[j].noteText.utf8.elementsEqual(text.utf8) { return true }
        var next = state; next.profiles[i].widgets[j].noteText = text
        return transact(next)
    }
    @discardableResult func restore(_ id: UUID, to profileID: UUID) -> Bool {
        guard let i = profiles.firstIndex(where: { $0.id == profileID }), let j = recoveredNotes.firstIndex(where: { $0.id == id }) else { return false }
        let note = recoveredNotes[j]
        var widget = WidgetConfig(kind: .notes); widget.size = note.size; widget.noteText = note.text
        var next = state; next.profiles[i].widgets.append(widget); next.recoveredNotes.remove(at: j)
        return transact(next)
    }
    @discardableResult func permanentlyDelete(_ ids: Set<UUID>) -> Bool {
        guard !ids.isEmpty, ids.isSubset(of: Set(recoveredNotes.map(\.id))) else { return false }
        var next = state; next.recoveredNotes.removeAll { ids.contains($0.id) }
        return transact(next)
    }
    func move(_ id: UUID, to index: Int) {
        edit { list in
            guard let from = list.firstIndex(where: { $0.id == id }) else { return }
            let item = list.remove(at: from)
            list.insert(item, at: min(max(index, 0), list.count))
        }
    }
    /// Option changes cannot silently remove note content or alter identity.
    func update(_ id: UUID, _ change: (inout WidgetConfig) -> Void) {
        guard let original = widgets.first(where: { $0.id == id }) else { return }
        var altered = original; change(&altered)
        guard altered.id == original.id, altered.kind == original.kind,
              altered.noteText.utf8.elementsEqual(original.noteText.utf8) else { reject("Use the note editor or Clear Note to change note text."); return }
        edit { list in if let i = list.firstIndex(where: { $0.id == id }) { list[i] = altered } }
    }
    private func edit(_ change: (inout [WidgetConfig]) -> Void) {
        guard let i = profiles.firstIndex(where: { $0.id == activeID }) else { return }
        var next = state; change(&next.profiles[i].widgets)
        if next != state { transact(next) }
    }
}
