import AppKit
import EventKit
import SwiftUI
import UniformTypeIdentifiers
import FluidMotion

// MARK: - Board (the home page)

/// The home page: your widgets side by side, in the order you chose.
/// In edit mode they wiggle, can be dragged around, resized and removed.
struct WidgetBoard: View {
    let model: NotchModel
    let mirrorSpace: Namespace.ID
    let mirrorAnchor: MirrorAnchor
    @State private var drag: Drag?

    private struct Drag { var id: UUID; var startCenter: CGFloat; var translation: CGFloat }

    var body: some View {
        let widgets = model.homeWidgets
        let scale = model.widgetScale
        let rowHeight = model.widgetRowHeight
        VStack(spacing: NotchModel.editBarGap) {
            HStack(alignment: .top, spacing: NotchModel.widgetSpacing) {
                if model.isSnapshot {
                    // Static ImageRenderer fixtures cannot draw the native
                    // scroll view. Real interactive views always use one.
                    widgetStrip(widgets, scale: scale, rowHeight: rowHeight)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .clipped()
                } else {
                    // Keep one stable card subtree when crossing the fit
                    // threshold, so notes/name focus and drag state survive.
                    ScrollView(.horizontal) {
                        widgetStrip(widgets, scale: scale, rowHeight: rowHeight)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(minWidth: model.widgetViewportWidth, alignment: .leading)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollIndicators(model.widgetRowOverflows ? .visible : .hidden)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Widgets")
                }
                if model.tinyMirrorLive {
                    // Empty slot the mirror tile pours into.
                    Color.clear.frame(width: NotchModel.mirrorTileSize, height: NotchModel.mirrorTileSize)
                        .matchedGeometryEffect(id: mirrorAnchor, in: mirrorSpace)
                        .transition(.identity)
                }
            }
            .frame(height: rowHeight, alignment: .top)

            if model.isEditing {
                EditBar(model: model)
                    .frame(height: NotchModel.editBarHeight)
                    .transition(.notchContent)
            }
        }
        .padding(.horizontal, NotchModel.edgeInset)
        .padding(.top, 4)
        .padding(.bottom, NotchModel.edgeInset)
        .frame(maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white)
    }

    /// The same production card subtree and reorder logic across widths.
    /// A live mirror remains beside the viewport, never scrolls away.
    private func widgetStrip(_ widgets: [WidgetConfig], scale: CGFloat, rowHeight: CGFloat) -> some View {
        HStack(alignment: .top, spacing: NotchModel.widgetSpacing) {
            ForEach(widgets) { w in
                let lifted = drag?.id == w.id
                WidgetCard(model: model, config: w, width: w.width * scale, height: rowHeight, lifted: lifted)
                    .offset(x: lifted ? offset(w, widgets, scale) : 0)
                    .zIndex(lifted ? 1 : 0)
                    .gesture(reorder(w, widgets, scale), including: model.isEditing ? .all : .subviews)
                    .transition(.widget)
            }
            if widgets.isEmpty {
                EmptyBoard(model: model, height: rowHeight).transition(.widget)
            }
        }
    }

    // MARK: Drag to reorder

    private func centers(_ widgets: [WidgetConfig], _ scale: CGFloat) -> [UUID: CGFloat] {
        var x: CGFloat = 0
        var out: [UUID: CGFloat] = [:]
        for w in widgets {
            let width = w.width * scale
            out[w.id] = x + width / 2
            x += width + NotchModel.widgetSpacing
        }
        return out
    }

    /// How far the lifted widget sits from its slot (it follows your pointer).
    private func offset(_ w: WidgetConfig, _ widgets: [WidgetConfig], _ scale: CGFloat) -> CGFloat {
        guard let drag, let slot = centers(widgets, scale)[w.id] else { return 0 }
        return drag.startCenter + drag.translation - slot
    }

    private func reorder(_ w: WidgetConfig, _ widgets: [WidgetConfig], _ scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                let all = centers(widgets, scale)
                if drag == nil {
                    drag = Drag(id: w.id, startCenter: all[w.id] ?? 0, translation: 0)
                    Sounds.play(.press)
                }
                drag?.translation = value.translation.width
                guard let drag else { return }
                // Its new place = how many other widgets its center has passed.
                let center = drag.startCenter + drag.translation
                let target = widgets.filter { $0.id != w.id && (all[$0.id] ?? 0) < center }.count
                if target != widgets.firstIndex(where: { $0.id == w.id }) {
                    Sounds.play(.hover)
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                        model.layouts.move(w.id, to: target)
                    }
                }
            }
            .onEnded { _ in
                withAnimation(.spring(response: 0.35, dampingFraction: 0.72)) { drag = nil }
            }
    }
}

// MARK: - One widget

private struct WidgetCard: View {
    let model: NotchModel
    let config: WidgetConfig
    let width: CGFloat
    let height: CGFloat
    let lifted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let editing = model.isEditing
        let shape = RoundedRectangle(cornerRadius: model.concentricRadius(), style: .continuous)
        content
            .frame(width: width, height: height)
            .allowsHitTesting(!editing)      // in edit mode the whole card is a drag handle
            .accessibilityHidden(editing)
            .background(shape.fill(.white.opacity(fill)))
            .overlay(shape.strokeBorder(.white.opacity(editing ? 0.14 : 0), lineWidth: 1))
            .clipShape(shape)
            .contentShape(shape)
            .overlay(alignment: .topLeading) {
                if editing {
                    RemoveChip { model.editLayout { $0.remove(config.id) } }
                        .padding(6).transition(.scale(scale: 0.3).combined(with: .opacity))
                }
            }
            .overlay(alignment: .topTrailing) {
                if editing {
                    WidgetMenu(model: model, config: config)
                        .padding(6).transition(.scale(scale: 0.3).combined(with: .opacity))
                }
            }
            .modifier(Wiggle(active: editing && !lifted && !model.isSnapshot, seed: config.id))
            .scaleEffect(lifted && !reduceMotion ? 1.05 : 1)
            .shadow(color: .black.opacity(lifted ? 0.5 : 0), radius: 10, y: 4)
            .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.7), value: lifted)
    }

    /// Clock and music float on the notch; the rest sit on soft cards.
    private var fill: Double {
        switch config.kind {
        case .clock, .music: model.isEditing ? 0.06 : 0
        default: 0.07
        }
    }

    @ViewBuilder private var content: some View {
        switch config.kind {
        case .clock: ClockWidget(config: config, isSnapshot: model.isSnapshot)
        case .music: MusicWidget(model: model, width: width, height: height)
        case .calendar: CalendarWidget(model: model, config: config)
        case .notes: NotesWidget(model: model, config: config)
        case .shortcuts: ShortcutsWidget(model: model, config: config, width: width)
        }
    }
}

/// A gentle wiggle while you're arranging, like Home Screen icons.
private struct Wiggle: ViewModifier {
    let active: Bool
    let seed: UUID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if active && !reduceMotion {
            // Slightly different speeds so the cards don't move in lockstep.
            let speed = 0.13 + Double(seed.uuid.0 % 4) * 0.012
            content.phaseAnimator([false, true]) { view, phase in
                view.rotationEffect(.degrees(phase ? 0.6 : -0.6))
            } animation: { _ in .easeInOut(duration: speed) }
        } else {
            content
        }
    }
}

private struct RemoveChip: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button { Sounds.play(.press); action() } label: {
            Image(systemName: "minus")
                .font(.system(size: 9, weight: .heavy))
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color(white: hovering ? 0.42 : 0.3)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
        .help("Remove widget")
        .accessibilityLabel("Remove widget")
    }
}

private struct EmptyBoard: View {
    let model: NotchModel
    let height: CGFloat

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "square.dashed").font(.system(size: 22, weight: .light))
            Text(model.layouts.isReadOnly ? "Saved layouts unavailable" : (model.isEditing ? "Add a widget below" : "No widgets yet"))
                .font(.system(size: 12, weight: .medium, design: .rounded))
        }
        .foregroundStyle(.white.opacity(0.5))
        .frame(width: 200, height: height)
        .background(RoundedRectangle(cornerRadius: model.concentricRadius(), style: .continuous)
            .strokeBorder(.white.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
    }
}

enum WidgetReorderTarget {
    static func index<ID: Equatable>(id: ID, in ids: [ID], offset: Int) -> Int? {
        guard let index = ids.firstIndex(of: id), offset == -1 || offset == 1 else { return nil }
        let target = index + offset
        return ids.indices.contains(target) ? target : nil
    }
}

// MARK: - Options menu for one widget

private struct WidgetMenu: View {
    let model: NotchModel
    let config: WidgetConfig

    var body: some View {
        SnapMenu(model: model) {
            Picker("Size", selection: bind(\.size, animated: true)) {
                ForEach(WidgetSize.allCases) { Text($0.rawValue.capitalized).tag($0) }
            }
            switch config.kind {
            case .clock:
                Picker("Style", selection: bind(\.clockStyle, animated: true)) {
                    ForEach(ClockStyle.allCases) { Text($0.title).tag($0) }
                }
                Picker("Date", selection: bind(\.dateStyle)) {
                    ForEach(DateStyle.allCases) { Text($0.title).tag($0) }
                }
                .disabled(config.clockStyle == .minimal)
                Toggle("24-Hour Time", isOn: bind(\.use24Hour))
                Toggle("Show Seconds", isOn: bind(\.showSeconds, animated: true))
            case .calendar:
                Toggle("Include Tomorrow", isOn: bind(\.includeTomorrow))
            case .notes:
                Button("Clear Note") { model.layouts.clearNote(config.id) }
                    .disabled(config.noteText.isEmpty)
            case .shortcuts:
                Button("Add Apps…") { AppPicker.choose(for: config.id, model: model) }
                if !config.apps.isEmpty {
                    Menu("Remove App") {
                        ForEach(config.apps, id: \.self) { path in
                            Button(AppPicker.name(path)) {
                                model.layouts.update(config.id) { $0.apps.removeAll { $0 == path } }
                            }
                        }
                    }
                }
            case .music:
                EmptyView()
            }
            Divider()
            Button("Move Left") { move(offset: -1) }.disabled(moveTarget(-1) == nil)
            Button("Move Right") { move(offset: 1) }.disabled(moveTarget(1) == nil)
            Divider()
            Button("Remove Widget", role: .destructive) { model.editLayout { $0.remove(config.id) } }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 10, weight: .heavy))
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color(white: 0.3)))
        }
        .help("Widget options")
        .accessibilityLabel("\(config.kind.title) widget options")
    }

    private func moveTarget(_ offset: Int) -> Int? {
        WidgetReorderTarget.index(id: config.id, in: model.layouts.widgets.map(\.id), offset: offset)
    }

    private func move(offset: Int) {
        guard model.isEditing, model.capturePresentationAllowed, let target = moveTarget(offset) else { return }
        model.editLayout { $0.move(config.id, to: target) }
    }

    /// A two-way link between a menu control and this widget's saved options.
    private func bind<T>(_ key: WritableKeyPath<WidgetConfig, T>, animated: Bool = false) -> Binding<T> {
        Binding(
            get: { config[keyPath: key] },
            set: { value in
                if animated {
                    model.editLayout { $0.update(config.id) { $0[keyPath: key] = value } }
                } else {
                    model.layouts.update(config.id) { $0[keyPath: key] = value }
                }
            })
    }
}

/// A pop-up menu. Still images (dev snapshots) can't draw real menus, so
/// those just show the button.
struct SnapMenu<Items: View, Label: View>: View {
    let model: NotchModel
    @ViewBuilder let items: Items
    @ViewBuilder let label: Label
    @State private var hovering = false

    var body: some View {
        Group {
            if model.isSnapshot {
                label
            } else {
                Menu { items } label: { label }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .buttonStyle(.plain)
                    .fixedSize()
            }
        }
        .opacity(hovering ? 0.75 : 1)
        .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
    }
}

// MARK: - Edit bar (profiles, add widget, done)

private struct EditBar: View {
    let model: NotchModel
    @State private var renaming = false
    @State private var draft = ""
    @State private var recoveryOpen = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        let layouts = model.layouts
        HStack(spacing: 8) {
            if renaming {
                TextField("Profile name", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .focused($nameFocused)
                    .onSubmit(finishRename)
                    .onExitCommand { renaming = false }
                    .frame(width: 150)
                    .modifier(BarCapsule())
                    .onAppear { nameFocused = true }
            } else {
                SnapMenu(model: model) {
                    Section("Profiles") {
                        ForEach(layouts.profiles) { p in
                            Toggle(p.name, isOn: Binding(
                                get: { p.id == layouts.activeID },
                                set: { _ in model.editLayout { $0.select(p.id) } }))
                        }
                    }
                    Divider()
                    Button("New Profile") { model.editLayout { $0.addBlank() } }
                    Button("Duplicate “\(layouts.active.name)”") { model.editLayout { $0.duplicateActive() } }
                    Button("Rename…") { draft = layouts.active.name; renaming = true }
                    Button("Recently Deleted Notes (\(layouts.recoveredNotes.count))…") { recoveryOpen = true }
                    Divider()
                    Button("Delete “\(layouts.active.name)”", role: .destructive) {
                        model.editLayout { $0.delete(layouts.activeID) }
                    }
                    .disabled(layouts.profiles.count < 2)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.stack.3d.up.fill")
                        Text(layouts.active.name).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .modifier(BarCapsule())
                }
                .popover(isPresented: $recoveryOpen) { NotesRecoveryPane(model: model) }
            }

            SnapMenu(model: model) {
                ForEach(WidgetKind.allCases) { kind in
                    Button { model.editLayout { $0.add(kind) } } label: {
                        Label(kind.title, systemImage: kind.symbol)
                    }
                    .disabled(!model.canAddWidget(kind))
                }
            } label: {
                Label("Add Widget", systemImage: "plus").modifier(BarCapsule())
            }

            Spacer(minLength: 0)

            if let issue = layouts.issue {
                Button { recoveryOpen = true } label: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .buttonStyle(.plain).help(issue).accessibilityLabel(issue)
            } else {
                Text("Drag or use menu")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.4))
            }

            Button { Sounds.play(.press); model.setEditing(false) } label: {
                Text("Done")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(Capsule().fill(.white))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { if $0 { Sounds.play(.hover) } }
        }
        .foregroundStyle(.white)
        .onChange(of: layouts.issue) { _, issue in if issue != nil { recoveryOpen = true } }
    }

    private func finishRename() {
        model.layouts.rename(model.layouts.activeID, to: draft)
        renaming = false
    }
}

private struct BarCapsule: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(.white.opacity(0.12)))
            .contentShape(Capsule())
    }
}

// MARK: - Clock

/// The same digit-roll treatment for each numeric widget. Keep literal text in
/// snapshots and Reduce Motion (including punctuation, leading zeros and locale
/// formatting), with no transient or fabricated accessible values.
struct WidgetDigits: View {
    let text: String
    let isSnapshot: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if isSnapshot || reduceMotion {
            Text(verbatim: text)
        } else {
            FluidDigits(text, enterOnMount: true, rollOnMount: true)
        }
    }
}

struct ClockWidget: View {
    let config: WidgetConfig
    let isSnapshot: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Only ticks every second if you turned seconds on.
        if config.showSeconds {
            TimelineView(.periodic(from: .now, by: 1)) { face($0.date) }
        } else {
            TimelineView(.everyMinute) { face($0.date) }
        }
    }

    private var scale: CGFloat {
        switch config.size { case .small: 0.78; case .medium: 1; case .large: 1.22 }
    }

    @ViewBuilder private func face(_ date: Date) -> some View {
        let t = ClockText(date: date, use24Hour: config.use24Hour, seconds: config.showSeconds)
        let dateText = config.dateStyle.format(date)
        Group {
            switch config.clockStyle {
            case .classic:
                VStack(alignment: .leading, spacing: 2) {
                    time(t, size: 34)
                    if let dateText { label(dateText, size: 12) }
                }
            case .stacked:
                VStack(alignment: .leading, spacing: -6 * scale) {
                    WidgetDigits(text: t.hours, isSnapshot: isSnapshot)
                        .font(.system(size: 32 * scale, weight: .bold, design: .rounded))
                    WidgetDigits(text: t.rest, isSnapshot: isSnapshot)
                        .font(.system(size: 32 * scale, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.5))
                    if let dateText { label(dateText, size: 11).padding(.top, 8 * scale) }
                }
                .monospacedDigit()
            case .compact:
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    time(t, size: 26)
                    if let dateText { label(dateText, size: 12) }
                }
            case .minimal:
                WidgetDigits(text: t.main, isSnapshot: isSnapshot)
                    .font(.system(size: 42 * scale, weight: .light, design: .rounded))
                    .monospacedDigit()
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func time(_ t: ClockText, size: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            // Each digit rolls on its own, so only the ones that changed move.
            WidgetDigits(text: t.main, isSnapshot: isSnapshot)
                .font(.system(size: size * scale, weight: .semibold, design: .rounded))
                .monospacedDigit()
            if let ampm = t.ampm {
                Text(ampm)
                    .font(.system(size: size * scale * 0.36, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .fixedSize()        // the date gives way first, never the time
    }

    private func label(_ text: String, size: CGFloat) -> some View {
        Group {
            if isSnapshot || reduceMotion { Text(verbatim: text) }
            else { FluidText(text, mode: .word) }
        }
            .font(.system(size: size * max(scale, 0.9), weight: .medium))
            .foregroundStyle(.secondary)
    }
}

/// The clock's text, split into the pieces each style needs.
struct ClockText: Equatable {
    var main: String
    var hours: String
    var rest: String
    var ampm: String?

    init(date: Date, use24Hour: Bool, seconds: Bool) {
        var cal = Calendar.current
        cal.locale = Locale(identifier: "en_US_POSIX")
        let c = cal.dateComponents([.hour, .minute, .second], from: date)
        let h24 = c.hour ?? 0
        let hour = use24Hour ? String(format: "%02d", h24) : String((h24 + 11) % 12 + 1)
        let minute = String(format: "%02d", c.minute ?? 0)
        let second = String(format: "%02d", c.second ?? 0)
        hours = hour
        rest = seconds ? "\(minute):\(second)" : minute
        main = "\(hour):\(rest)"
        ampm = use24Hour ? nil : (h24 < 12 ? "AM" : "PM")
    }
}

// MARK: - Now playing

private struct MusicWidget: View {
    let model: NotchModel
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        if model.nowPlaying.info != nil && model.showsPlayer {
            MusicPlayerView(model: model, artSize: min(height - 14, width * 0.3, 96))
                .padding(.horizontal, model.isEditing ? 8 : 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // Only seen in edit mode: the player hides itself when nothing plays.
            VStack(spacing: 6) {
                Image(systemName: "music.note").font(.system(size: 20, weight: .semibold))
                Text("Now Playing").font(.system(size: 12, weight: .semibold, design: .rounded))
                Text("Shows up when music plays").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .foregroundStyle(.white.opacity(0.7))
        }
    }
}

// MARK: - Calendar

private struct CalendarWidget: View {
    let model: NotchModel
    let config: WidgetConfig
    private var feed: CalendarFeed { .shared }
    @State private var visibilityID = UUID()

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            let now = ctx.date
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(now.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(Color(red: 1, green: 0.35, blue: 0.33))
                    WidgetDigits(text: now.formatted(.dateTime.day()), isSnapshot: model.isSnapshot)
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                    if config.size == .small { smallSummary(now) }
                }
                if config.size != .small {
                    events(now).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear {
            if !model.isSnapshot && model.capturePresentationAllowed { feed.attach(visibilityID) }
        }
        .onDisappear {
            if !model.isSnapshot { feed.detach(visibilityID) }
        }
        .onChange(of: model.capturePresentationAllowed) { _, allowed in
            guard !model.isSnapshot else { return }
            if allowed { feed.attach(visibilityID) } else { feed.detach(visibilityID) }
        }
    }

    private func upcoming(_ now: Date) -> [CalendarFeed.Event] {
        feed.events.filter { $0.end > now && (config.includeTomorrow || Calendar.current.isDateInToday($0.start) || $0.start < now) }
    }

    @ViewBuilder private func smallSummary(_ now: Date) -> some View {
        if feed.access == .granted, let next = upcoming(now).first {
            Text(next.title)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(2)
                .foregroundStyle(.white.opacity(0.85))
                .padding(.top, 2)
        } else if feed.access == .granted {
            Text("No events").font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 2)
        } else {
            accessButton.padding(.top, 2)
        }
    }

    @ViewBuilder private func events(_ now: Date) -> some View {
        switch feed.access {
        case .granted:
            let list = Array(upcoming(now).prefix(config.size == .large ? 4 : 3))
            if list.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Nothing else today").font(.system(size: 12, weight: .semibold))
                    Text("Enjoy the free time").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(list) { e in
                        Button {
                            guard model.capturePresentationAllowed, !model.isSnapshot else { return }
                            feed.open(e)
                        } label: { row(e, now) }
                            .buttonStyle(.plain)
                    }
                }
            }
        default:
            VStack(alignment: .leading, spacing: 6) {
                Text("See your events here").font(.system(size: 12, weight: .semibold))
                accessButton
            }
            .padding(.top, 4)
        }
    }

    private func row(_ e: CalendarFeed.Event, _ now: Date) -> some View {
        HStack(spacing: 7) {
            Capsule().fill(Color(nsColor: e.color)).frame(width: 3, height: 24)
            VStack(alignment: .leading, spacing: 0) {
                Text(e.title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                Text(e.when(now)).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }

    private var accessButton: some View {
        Button {
            guard model.capturePresentationAllowed, !model.isSnapshot else { return }
            Sounds.play(.press)
            feed.access == .denied ? CalendarFeed.openPrivacySettings() : feed.requestAccess()
        } label: {
            Text(feed.access == .denied ? "Allow in Settings" : "Allow Access")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Capsule().fill(.white.opacity(0.15)))
        }
        .buttonStyle(.plain)
    }
}

/// Set-based ownership tolerates duplicate SwiftUI mounts/unmounts and
/// multiple Calendar cards. No observer exists after the last one leaves.
struct CalendarVisibleOwners {
    private(set) var ids: Set<UUID> = []
    var isVisible: Bool { !ids.isEmpty }
    mutating func attach(_ id: UUID) -> Bool {
        let wasVisible = isVisible
        ids.insert(id)
        return !wasVisible
    }
    mutating func detach(_ id: UUID) -> Bool {
        let wasVisible = isVisible
        ids.remove(id)
        return wasVisible && !isVisible
    }
}

/// Today's (and tomorrow's) events from the Calendar app.
@Observable
@MainActor
final class CalendarFeed {
    static let shared = CalendarFeed()

    enum Access { case unknown, granted, denied }

    struct Event: Identifiable, Equatable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let allDay: Bool
        let color: NSColor

        func when(_ now: Date) -> String {
            let tomorrow = Calendar.current.isDateInTomorrow(start)
            let prefix = tomorrow ? "Tomorrow" : nil
            if allDay { return prefix ?? "All day" }
            if start <= now { return "Now · until \(end.formatted(date: .omitted, time: .shortened))" }
            let time = start.formatted(date: .omitted, time: .shortened)
            return prefix.map { "\($0) \(time)" } ?? time
        }
    }

    private(set) var access: Access = .unknown
    private(set) var events: [Event] = []
    @ObservationIgnored private lazy var store = EKEventStore()
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var owners = CalendarVisibleOwners()
    @ObservationIgnored private var visibilityGeneration: UInt64 = 0

    private init() { access = Self.currentAccess() }

    private static func currentAccess() -> Access {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess, .authorized: .granted
        case .notDetermined: .unknown
        default: .denied
        }
    }

    func attach(_ id: UUID) {
        if owners.attach(id) {
            visibilityGeneration &+= 1
            refresh()
        }
    }

    func detach(_ id: UUID) {
        if owners.detach(id) {
            visibilityGeneration &+= 1
            removeObserver()
            events = []
        }
    }

    private func removeObserver() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    func requestAccess() {
        guard owners.isVisible else { return }
        let generation = visibilityGeneration
        Task {
            _ = try? await store.requestFullAccessToEvents()
            guard owners.isVisible, visibilityGeneration == generation else { return }
            refresh()
        }
    }

    func refresh() {
        guard owners.isVisible else { return }
        access = Self.currentAccess()
        guard access == .granted else { removeObserver(); events = []; return }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        let cal = Calendar.current
        let start = cal.startOfDay(for: Date())
        let end = cal.date(byAdding: .day, value: 2, to: start) ?? start
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        events = store.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }
            .map { e in
                Event(id: e.eventIdentifier ?? UUID().uuidString, title: e.title ?? "Untitled",
                      start: e.startDate, end: e.endDate, allDay: e.isAllDay,
                      color: e.calendar.map { NSColor(cgColor: $0.cgColor) ?? .systemBlue } ?? .systemBlue)
            }
    }

    /// Opens the Calendar app on that day.
    func open(_ e: Event) {
        guard owners.isVisible, access == .granted else { return }
        Sounds.play(.press)
        let seconds = Int(e.start.timeIntervalSinceReferenceDate)
        if let url = URL(string: "ical://ekevent/\(e.id)?method=show&options=more"),
           NSWorkspace.shared.urlForApplication(toOpen: url) != nil, !e.id.isEmpty {
            NSWorkspace.shared.open(url)
        } else if let url = URL(string: "calshow:\(seconds)") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Dev tools: fake events for snapshots.
    func preview(_ list: [Event]) {
        access = .granted
        events = list
    }
}

// MARK: - Notes (in Notako's style)

private struct NotesWidget: View {
    let model: NotchModel
    let config: WidgetConfig
    @State private var writing = false
    @State private var editingProfile: UUID?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            header
            if writing && !model.isSnapshot {
                editor
            } else if config.noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                placeholder
            } else {
                Button(action: startWriting) {
                    NoteCard(parts: NoteParts(config.noteText), size: config.size)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit note")
                .accessibilityValue(config.noteText)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 9)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: model.layouts.activeID) { _, _ in
            focused = false; writing = false; editingProfile = nil
        }
        .onChange(of: model.isEditing) { _, editing in
            if editing { focused = false; writing = false; editingProfile = nil }
        }
        .onChange(of: focused) { _, on in
            model.setTyping(on)
            if !on { withAnimation(.smooth(duration: 0.25)) { writing = false } }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            TakoMark().frame(height: 17)
            Text("Notes")
                .font(.system(size: 13, weight: .heavy, design: .rounded))
                .foregroundStyle(Notako.gold)
            Spacer(minLength: 4)
            if let issue = model.layouts.issue {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .help(issue).accessibilityLabel(issue)
            }
            if config.size != .small { GetNotakoLink() }
        }
    }

    private var editor: some View {
        TextEditor(text: Binding(get: {
            guard editingProfile == model.layouts.activeID else { return "" }
            return model.layouts.widgets.first(where: { $0.id == config.id })?.noteText ?? ""
        }, set: { value in
            guard let profileID = editingProfile, writing, focused, !model.isEditing else { return }
            model.layouts.setNoteText(profileID: profileID, widgetID: config.id, text: value)
        }))
            .font(.system(size: 12, weight: .medium))
            .scrollContentBackground(.hidden)
            .scrollIndicators(.never)
            .focused($focused)
            .accessibilityLabel("Note text")
            .onExitCommand { focused = false }
            .padding(.leading, -5)       // line up with the title
            .transition(.opacity)
    }

    private var placeholder: some View {
        Button(action: startWriting) {
            Text("Write a note…\nFirst line is the title, add #tags")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Write a note")
    }

    private func startWriting() {
        guard model.capturePresentationAllowed, !model.isSnapshot, !model.isEditing else { return }
        Sounds.play(.press)
        guard !model.layouts.isReadOnly else { return }
        editingProfile = model.layouts.activeID
        withAnimation(.smooth(duration: 0.25)) { writing = true }
        DispatchQueue.main.async { focused = true }
    }
}

/// Recently deleted notes are local and not a full editing history.
private struct NotesRecoveryPane: View {
    let model: NotchModel
    @State private var expanded: UUID?
    @State private var pendingPurge: UUID?
    var body: some View {
        let layouts = model.layouts
        VStack(alignment: .leading, spacing: 10) {
            Text("Recently Deleted Notes").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Restore a new note to “\(layouts.active.name)”. Existing notes are never overwritten.")
                .font(.caption).foregroundStyle(.secondary)
            if let issue = layouts.issue { Text(issue).font(.caption).foregroundStyle(.orange) }
            if layouts.recoveredNotes.isEmpty {
                Text("No recently deleted notes.").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(layouts.recoveredNotes.reversed()) { note in
                            VStack(alignment: .leading, spacing: 4) {
                                Button { expanded = expanded == note.id ? nil : note.id } label: {
                                    Text(note.text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "Untitled note")
                                        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(.plain)
                                Text("\(note.profileName) · \(note.deletedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption).foregroundStyle(.secondary)
                                if expanded == note.id {
                                    Text(note.text).font(.caption).textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                if pendingPurge == note.id {
                                    Text("Permanently delete this recovered note?").font(.caption)
                                    HStack {
                                        Button("Cancel") { pendingPurge = nil }.keyboardShortcut(.cancelAction)
                                        Button("Delete", role: .destructive) {
                                            if layouts.permanentlyDelete([note.id]) { pendingPurge = nil; expanded = nil }
                                        }
                                    }
                                } else {
                                    if !model.canRestoreNote(size: note.size) && !layouts.isReadOnly {
                                        Text("No room in this profile for this note.").font(.caption).foregroundStyle(.secondary)
                                    }
                                    HStack {
                                        Button("Restore as New Note") {
                                            model.editLayout { _ = $0.restore(note.id, to: layouts.activeID) }
                                        }.disabled(layouts.isReadOnly || !model.canRestoreNote(size: note.size))
                                        Button("Delete…", role: .destructive) { pendingPurge = note.id }
                                            .disabled(layouts.isReadOnly)
                                    }.font(.caption)
                                }
                            }
                            Divider()
                        }
                    }
                }.frame(maxHeight: 230)
                if !model.canAddWidget(.notes) { Text("No room in this profile. Choose or create another profile to restore.").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .padding(14).frame(width: 340)
    }
}

/// The note as Notako shows it: bold title, a few lines, then #tag pills.
private struct NoteCard: View {
    let parts: NoteParts
    let size: WidgetSize

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if !parts.title.isEmpty {
                Text(parts.title)
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .lineLimit(1)
            }
            if !parts.body.isEmpty {
                Text(parts.body)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(parts.tags.isEmpty ? 3 : 2)
            }
            Spacer(minLength: 0)
            if !parts.tags.isEmpty {
                let shown = size == .small ? 1 : (size == .medium ? 2 : 3)
                HStack(spacing: 4) {
                    ForEach(parts.tags.prefix(shown), id: \.self) { tag in
                        Text("#" + tag)
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .foregroundStyle(Notako.yellow)
                            .lineLimit(1)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Notako.yellow.opacity(0.16)))
                    }
                    if parts.tags.count > shown {
                        Text("+\(parts.tags.count - shown)")
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Small link to Notako on the App Store.
private struct GetNotakoLink: View {
    @State private var hovering = false

    var body: some View {
        Button(action: Notako.openAppStore) {
            HStack(spacing: 2) {
                Text("Notako")
                Image(systemName: "arrow.up.right").font(.system(size: 7, weight: .heavy))
            }
            .font(.system(size: 9.5, weight: .bold, design: .rounded))
            .foregroundStyle(hovering ? Notako.yellow : .white.opacity(0.35))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(.white.opacity(hovering ? 0.1 : 0)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help("Get Notako on the App Store")
    }
}

// MARK: - App shortcuts

struct ShortcutGridPlan: Equatable {
    let columns: Int
    let visible: [String]
    let overflow: [String]
    let showAdd: Bool

    init(width: CGFloat, apps: [String], editing: Bool) {
        columns = width.isFinite ? max(1, Int(min(20, max(0, width - 16) / 44))) : 1
        let capacity = columns * 2
        // Reserve one cell for all remaining paths and adding more. No
        // silent prefix truncation, including existing overfilled widgets.
        if apps.count >= capacity {
            visible = Array(apps.prefix(max(0, capacity - 1)))
            overflow = Array(apps.dropFirst(visible.count))
            showAdd = false
        } else {
            visible = apps
            overflow = []
            showAdd = !editing
        }
    }
}

private struct ShortcutsWidget: View {
    let model: NotchModel
    let config: WidgetConfig
    let width: CGFloat

    var body: some View {
        let plan = ShortcutGridPlan(width: width, apps: config.apps, editing: model.isEditing)
        let columns = plan.columns
        let iconSize = min(34, max(20, (width - 16) / CGFloat(columns)))
        let cells: [String?] = plan.visible.map { Optional($0) } + (plan.showAdd || !plan.overflow.isEmpty ? [nil] : [])
        VStack(spacing: 6) {
            ForEach(0..<2, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<columns, id: \.self) { col in
                        let i = row * columns + col
                        Group {
                            if i < cells.count {
                                if let path = cells[i] {
                                    AppIcon(model: model, path: path, size: iconSize) { model.layouts.update(config.id) { $0.apps.removeAll { $0 == path } } }
                                } else if !plan.overflow.isEmpty {
                                    MoreAppsMenu(model: model, config: config, paths: plan.overflow, size: iconSize)
                                } else {
                                    AddAppTile(size: iconSize) { AppPicker.choose(for: config.id, model: model) }
                                }
                            } else {
                                Color.clear
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 38)
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MoreAppsMenu: View {
    let model: NotchModel
    let config: WidgetConfig
    let paths: [String]
    let size: CGFloat
    @State private var launchFailed = false

    var body: some View {
        SnapMenu(model: model) {
            ForEach(paths, id: \.self) { path in
                Button(AppPicker.name(path)) {
                    guard model.capturePresentationAllowed else { return }
                    AppPicker.open(path) { launchFailed = !$0 }
                }
                .disabled(!FileManager.default.fileExists(atPath: path))
            }
            Divider()
            Button("Add Apps…") { AppPicker.choose(for: config.id, model: model) }
            Menu("Remove App") {
                ForEach(paths, id: \.self) { path in
                    Button(AppPicker.name(path)) {
                        model.layouts.update(config.id) { $0.apps.removeAll { $0 == path } }
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: min(18, size * 0.65), weight: .semibold))
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: 9).fill(.white.opacity(0.08)))
        }
        .accessibilityLabel("\(paths.count) more apps")
        .help("Open remaining apps or manage shortcuts")
        .alert("Couldn’t open app", isPresented: $launchFailed) {
            Button("OK", role: .cancel) {}
        }
    }
}

private struct AppIcon: View {
    let model: NotchModel
    let path: String
    let size: CGFloat
    let remove: () -> Void
    @State private var hovering = false
    @State private var launchFailed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            guard model.capturePresentationAllowed else { return }
            Sounds.play(.press)
            AppPicker.open(path) { launchFailed = !$0 }
        } label: {
            AppPicker.icon(path)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .scaleEffect(hovering && !reduceMotion ? 1.14 : 1)
                .offset(y: hovering && !reduceMotion ? -1 : 0)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
        .animation(.spring(response: 0.25, dampingFraction: 0.55), value: hovering)
        .help(AppPicker.name(path))
        .accessibilityLabel(AppPicker.name(path))
        .alert("Couldn’t open app", isPresented: $launchFailed) {
            Button("OK", role: .cancel) {}
        }
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
            Button("Remove from Shortcuts", role: .destructive, action: remove)
        }
    }
}

private struct AddAppTile: View {
    let size: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button { Sounds.play(.press); action() } label: {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .bold))
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(.white.opacity(hovering ? 0.18 : 0.08)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.7))
        .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
        .help("Add apps")
        .accessibilityLabel("Add apps")
    }
}

@MainActor
enum AppPicker {
    /// The app's icon as a plain bitmap (sharp at 2x, no alias arrow).
    static func icon(_ path: String) -> Image {
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let ns = NSWorkspace.shared.icon(forFile: real)
        var rect = CGRect(x: 0, y: 0, width: 96, height: 96)
        if let cg = ns.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
            return Image(decorative: cg, scale: 2)
        }
        return Image(nsImage: ns)
    }

    static func name(_ path: String) -> String {
        FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
    }

    static func open(_ path: String, completion: @escaping @MainActor (Bool) -> Void) {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { completion(false); return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { app, error in
            let succeeded = app != nil && error == nil
            Task { @MainActor in completion(succeeded) }
        }
    }

    /// Lets you pick apps from /Applications to add to a shortcuts widget.
    static func choose(for id: UUID, model: NotchModel) {
        guard model.capturePresentationAllowed else { return }
        let panel = NSOpenPanel()
        panel.title = "Add App Shortcuts"
        panel.prompt = "Add"
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        NSApp.activate()
        panel.begin { result in
            guard result == .OK else { return }
            let paths = panel.urls.map(\.path)
            MainActor.assumeIsolated {
                guard model.capturePresentationAllowed else { return }
                model.layouts.update(id) { w in
                    for p in paths where !w.apps.contains(p) { w.apps.append(p) }
                }
            }
        }
    }
}

// MARK: - Transitions

extension AnyTransition {
    /// Widgets bloom out of the liquid when added and sink back when removed.
    static var widget: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: BloomModifier(active: true), identity: BloomModifier(active: false))
                .animation(.spring(response: 0.4, dampingFraction: 0.7).delay(0.05)),
            removal: .modifier(active: BloomModifier(active: true), identity: BloomModifier(active: false))
                .animation(.easeIn(duration: 0.14))
        )
    }
}

private struct BloomModifier: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        content
            .scaleEffect(active ? 0.6 : 1)
            .blur(radius: active ? 6 : 0)
            .opacity(active ? 0 : 1)
    }
}
