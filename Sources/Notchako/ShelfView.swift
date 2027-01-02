import SwiftUI

// MARK: - Top-strip button

/// Tray icon next to Home. Filled while the shelf is open; shows how many
/// things are on it.
struct ShelfButton: View {
    let model: NotchModel

    var body: some View {
        let count = model.shelf.items.count
        let active = model.page == .shelf
        NotchButton(symbol: count > 0 ? "tray.full" : "tray", active: active, help: "Shelf") {
            model.show(active ? .home : .shelf)
        }
        .overlay(alignment: .topTrailing) {
            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 9, weight: .bold, design: .rounded).monospacedDigit())
                    .padding(.horizontal, 4)
                    .frame(minWidth: 14, minHeight: 14)
                    .background(Capsule().fill(.white))
                    .foregroundStyle(.black)
                    .offset(x: 3, y: -1)
                    .transition(.scale.combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: count)
    }
}

// MARK: - Shelf page

/// Drop anything on the notch to keep it here. Click to open, drag back out
/// to use it anywhere, right-click for more.
struct ShelfView: View {
    let model: NotchModel
    @State private var scroll = ShelfScroll()
    @State private var position = ScrollPosition()
    /// Where the shelf was scrolled to when your drag began.
    @State private var panStart: CGFloat?
    @State private var pendingClear = false
    @State private var notice: String?

    private func showNotice(_ message: String?) {
        if let message { notice = message }
    }

    var body: some View {
        let shelf = model.shelf
        let targeted = model.dropTargeted
        VStack(spacing: 8) {
            HStack(spacing: 8) {
            ZStack {
                if shelf.items.isEmpty {
                    EmptyShelf(targeted: targeted, radius: model.concentricRadius()).transition(.opacity)
                } else {
                    VStack(spacing: 3) {
                        if model.isSnapshot {
                            tiles.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).clipped()
                        } else {
                            ScrollView(.horizontal, showsIndicators: false) { tiles }
                                .scrollPosition($position)
                                .onScrollGeometryChange(for: ShelfScroll.self) { g in
                                    ShelfScroll(offset: g.contentOffset.x, content: g.contentSize.width,
                                                visible: g.containerSize.width)
                                } action: { _, new in scroll = new }
                        }
                        // Shows where you are and that there's more to see.
                        ShelfScrollBar(scroll: model.isSnapshot ? .preview(items: shelf.items.count) : scroll) { x in
                            position.scrollTo(x: x)
                        }
                        .padding(.horizontal, 12)
                    }
                    .overlay(alignment: .topTrailing) {
                        ClearButton { pendingClear = true }
                            .padding(2)
                            .confirmationDialog("Clear the shelf?", isPresented: $pendingClear, titleVisibility: .visible) {
                                Button("Clear Shelf", role: .destructive) {
                                    withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { shelf.clear() }
                                    showNotice(shelf.lastError)
                                }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("File references are removed from the shelf without touching the originals. Saved copies are moved to Trash. Anything that cannot be removed stays on the shelf.")
                            }
                    }
                    .overlay {
                        // Glow while you drag more in.
                        RoundedRectangle(cornerRadius: model.concentricRadius(), style: .continuous)
                            .stroke(.white.opacity(targeted ? 0.5 : 0), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                            .allowsHitTesting(false)
                    }
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scaleEffect(targeted ? 1.02 : 1)

            if AirDrop.isAvailable || model.isSnapshot {
                AirDropZone(model: model, showNotice: showNotice)
            }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, NotchModel.edgeInset)
        .padding(.top, 4)
        .padding(.bottom, NotchModel.edgeInset)
        .onAppear { model.shelf.prune(); showNotice(model.shelf.lastError) }
        .onChange(of: shelf.lastError) { _, message in showNotice(message) }
        .overlay(alignment: .bottom) {
            if let notice {
                HStack(spacing: 6) {
                    Text(notice)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(2)
                    Button { self.notice = nil } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss shelf status")
                }
                .padding(6)
                .background(.black, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.3), lineWidth: 1))
                .padding(.horizontal, 12)
                .accessibilityElement(children: .contain)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: shelf.items.isEmpty)
    }

    private var tiles: some View {
        HStack(spacing: 6) {
            ForEach(model.shelf.items) { item in
                ShelfTile(model: model, item: item, pan: pan, panEnded: panEnded, showNotice: showNotice)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.3, anchor: .top).combined(with: .opacity),
                        removal: .scale(scale: 0.6).combined(with: .opacity)))
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)       // room for the hover grow
        // Dragging in the gaps between items scrolls too.
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 3)
            .onChanged { pan($0.translation.width) }
            .onEnded { panEnded($0.predictedEndTranslation.width) })
        .animation(.spring(response: 0.4, dampingFraction: 0.68), value: model.shelf.items)
    }

    // MARK: Drag to scroll

    /// Follows your pointer, like pulling a strip of photos sideways.
    private func pan(_ dx: CGFloat) {
        guard scroll.overflows else { return }
        if panStart == nil { panStart = scroll.offset }
        position.scrollTo(x: scroll.clamped((panStart ?? 0) - dx))
    }

    /// Let go: it glides on a little in the direction you flicked, then settles.
    private func panEnded(_ predictedDX: CGFloat) {
        guard let start = panStart else { return }
        panStart = nil
        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) {
            position.scrollTo(x: scroll.clamped(start - predictedDX))
        }
    }
}

/// How far the shelf is scrolled, and how much there is to scroll.
struct ShelfScroll: Equatable {
    var offset: CGFloat = 0
    var content: CGFloat = 0
    var visible: CGFloat = 0

    /// More items than fit: worth showing the bar.
    var overflows: Bool { content > visible + 1 && visible > 0 }
    /// Thumb size and position, as fractions of the track (0...1).
    var thumbLength: CGFloat { overflows ? max(visible / content, 0.12) : 1 }
    var thumbStart: CGFloat {
        guard overflows else { return 0 }
        let progress = min(max(offset / (content - visible), 0), 1)
        return progress * (1 - thumbLength)
    }

    /// Keeps a scroll offset between the start and the end of the shelf.
    func clamped(_ x: CGFloat) -> CGFloat { min(max(x, 0), max(content - visible, 0)) }

    /// Scroll offset that puts the thumb's middle under `fraction` of the track.
    func offset(at fraction: CGFloat) -> CGFloat {
        guard overflows else { return 0 }
        let start = min(max(fraction - thumbLength / 2, 0), 1 - thumbLength)
        return start / (1 - thumbLength) * (content - visible)
    }

    /// Dev snapshots: what the bar looks like with this many items.
    static func preview(items: Int) -> ShelfScroll {
        ShelfScroll(offset: 0, content: CGFloat(items) * 80, visible: 400)
    }
}

/// A slim capsule bar under the shelf. Drag or click it to scroll.
private struct ShelfScrollBar: View {
    let scroll: ShelfScroll
    let scrollTo: (CGFloat) -> Void
    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        let active = hovering || dragging
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(active ? 0.14 : 0.08))
                Capsule()
                    .fill(.white.opacity(active ? 0.75 : 0.45))
                    .frame(width: w * scroll.thumbLength)
                    .offset(x: w * scroll.thumbStart)
            }
            .frame(height: active ? 6 : 4)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if !dragging { dragging = true; Sounds.play(.press) }
                    scrollTo(scroll.offset(at: v.location.x / max(w, 1)))
                }
                .onEnded { _ in dragging = false })
        }
        .frame(height: 6)
        .opacity(scroll.overflows ? 1 : 0)
        .allowsHitTesting(scroll.overflows)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: active)
        .animation(.easeOut(duration: 0.2), value: scroll.overflows)
        .help("Scroll the shelf")
        .focusable(scroll.overflows)
        .onMoveCommand { direction in
            switch direction {
            case .left: scrollTo(scroll.clamped(scroll.offset - scroll.visible))
            case .right: scrollTo(scroll.clamped(scroll.offset + scroll.visible))
            default: break
            }
        }
        .accessibilityLabel("Shelf scroll position")
        .accessibilityValue(scroll.overflows ? "\(Int((scroll.clamped(scroll.offset) / max(scroll.content - scroll.visible, 1) * 100).rounded())) percent" : "All items visible")
        .accessibilityAdjustableAction { direction in
            guard scroll.overflows else { return }
            switch direction {
            case .increment: scrollTo(scroll.clamped(scroll.offset + scroll.visible))
            case .decrement: scrollTo(scroll.clamped(scroll.offset - scroll.visible))
            @unknown default: break
            }
        }
        .accessibilityHidden(!scroll.overflows)
    }
}

/// Starts a real macOS file drag from the shelf, so you can drop the full
/// original file into Finder, Mail, a browser and so on.
@MainActor
final class ShelfDragOut: NSObject, NSDraggingSource {
    private static var current: ShelfDragOut?
    private let model: NotchModel
    // The exact resolved URL's scope must outlive the entire native drag.
    private let lease: ShelfAccessLease

    private init(model: NotchModel, lease: ShelfAccessLease) {
        self.model = model
        self.lease = lease
    }

    @discardableResult
    static func begin(_ item: ShelfItem, thumbnail: NSImage?, model: NotchModel) -> Bool {
        guard current == nil, !model.isSnapshot,
              let event = NSApp.currentEvent, let view = event.window?.contentView,
              let lease = model.shelf.access(item) else { return false }
        let source = ShelfDragOut(model: model, lease: lease)
        current = source
        let dragItem = NSDraggingItem(pasteboardWriter: lease.url as NSURL)
        let image = thumbnail ?? NSWorkspace.shared.icon(forFile: lease.url.path)
        let point = view.convert(event.locationInWindow, from: nil)
        dragItem.setDraggingFrame(NSRect(x: point.x - 32, y: point.y - 32, width: 64, height: 64), contents: image)
        model.dragOutBegan()
        view.beginDraggingSession(with: [dragItem], event: event, source: source)
        return true
    }

    nonisolated func draggingSession(_ session: NSDraggingSession,
                                     sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .generic] : []
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                                     operation: NSDragOperation) {
        MainActor.assumeIsolated {
            model.mouseUp()          // the notch can close again
            if Self.current === self { Self.current = nil }
        }
    }
}

private struct EmptyShelf: View {
    let targeted: Bool
    let radius: CGFloat

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 22, weight: .medium))
                .symbolEffect(.bounce, value: targeted)
            Text(targeted ? "Let go to add" : "Drop files, images or links here")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .contentTransition(.opacity)
            Label("Stays on this Mac, even after a restart", systemImage: "lock.fill")
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.35))
        }
        .foregroundStyle(.white.opacity(targeted ? 0.9 : 0.5))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(.white.opacity(targeted ? 0.1 : 0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(.white.opacity(targeted ? 0.5 : 0.18), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
        )
    }
}

// MARK: - One item

/// What a drag on a shelf item means: sideways scrolls the shelf, pulling
/// it up or down out of the row takes the file out.
enum ShelfDragIntent: Equatable {
    case undecided, scroll, takeOut

    static func classify(_ t: CGSize, current: ShelfDragIntent) -> ShelfDragIntent {
        switch current {
        case .takeOut: return .takeOut
        case .scroll:
            // Started sideways, then pulled well out of the row: take it out after all.
            return abs(t.height) > 44 ? .takeOut : .scroll
        case .undecided:
            guard max(abs(t.width), abs(t.height)) >= 6 else { return .undecided }
            return abs(t.height) > abs(t.width) * 0.8 ? .takeOut : .scroll
        }
    }
}

private struct ShelfTile: View {
    let model: NotchModel
    let item: ShelfItem
    let pan: (CGFloat) -> Void
    let panEnded: (CGFloat) -> Void
    let showNotice: (String?) -> Void
    @State private var confirmSavedCopyRemoval = false
    @State private var hovering = false
    @State private var pressed = false
    @State private var intent = ShelfDragIntent.undecided
    @FocusState private var openFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        interactiveTile
            .contextMenu { itemActions }
            .confirmationDialog("Move saved copy to Trash?", isPresented: $confirmSavedCopyRemoval, titleVisibility: .visible) {
                Button("Move to Trash", role: .destructive) { remove() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This copy was saved by Notchako. You can recover it from Trash. If moving to Trash fails, it stays on the shelf.")
            }
            .help(tileHelp)
            .accessibilityElement(children: .contain)
    }

    private var statusLabel: String {
        if !item.isAvailable { return "Unavailable" }
        return item.isGenerated ? "Saved copy" : "File reference"
    }

    private var removalLabel: String {
        item.isGenerated ? "Move saved copy to Trash" : "Remove reference from shelf"
    }

    private var tileHelp: String {
        item.name + " · " + (item.isAvailable ? statusLabel : "Unavailable; reconnect or retry")
    }

    private var primaryButton: some View {
        Button(action: openItem) { tileLabel }
            .buttonStyle(.plain)
            .disabled(!canUseFile)
            .focused($openFocused)
            .accessibilityLabel(item.name)
            .accessibilityValue(statusLabel)
            .accessibilityHint(item.isAvailable ? "Open file" : "File unavailable; use options to retry")
    }

    private var tileLabel: some View {
        VStack(spacing: 4) {
            thumbnail
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 3, y: 2)
            VStack(spacing: 1) {
                Text(item.name)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(statusLabel)
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.white.opacity(item.isAvailable ? 0.65 : 0.85))
                    .lineLimit(1)
            }
            .multilineTextAlignment(.center)
            .frame(height: 26, alignment: .top)
        }
        .frame(width: 74)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var thumbnail: some View {
        if !item.isAvailable {
            Image(systemName: "doc.badge.exclamationmark")
                .font(.system(size: 24))
                .foregroundStyle(.white.opacity(0.6))
        } else if let thumb = model.shelf.thumbnails[item.url] {
            Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fit)
        } else {
            Image(systemName: "doc").font(.system(size: 24))
        }
    }

    private var tileWithBadges: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return primaryButton
            .background(shape.fill(.white.opacity(hovering || openFocused ? 0.1 : 0)))
            .overlay(shape.strokeBorder(.white.opacity(openFocused ? 0.8 : 0), lineWidth: 1).allowsHitTesting(false))
            .overlay(alignment: .topLeading) { optionsBadge }
            .overlay(alignment: .topTrailing) { removeBadge }
    }

    @ViewBuilder private var optionsBadge: some View {
        // Always-present native keyboard/VoiceOver route, including when
        // an unavailable file's primary Open button is disabled.
        if !model.isSnapshot {
            Menu { itemActions } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(Color(white: 0.25)))
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            .padding(4)
            .accessibilityLabel("Options for \(item.name)")
            .help("File options")
            .disabled(!model.capturePresentationAllowed)
        }
    }

    @ViewBuilder private var removeBadge: some View {
        if hovering {
            Button {
                Sounds.play(.press)
                requestRemoval()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(Color(white: 0.25)))
                    .overlay(Circle().stroke(.white.opacity(0.15), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .padding(4)
            .help(removalLabel)
            .accessibilityLabel(removalLabel)
            .transition(.scale(scale: 0.4).combined(with: .opacity))
        }
    }

    private var interactiveTile: some View {
        tileWithBadges
            .contentShape(Rectangle())
            .scaleEffect(reduceMotion ? 1 : (pressed ? 0.92 : (hovering ? 1.04 : 1)))
            .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
            .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.65), value: hovering)
            .animation(reduceMotion ? nil : .spring(response: 0.2, dampingFraction: 0.6), value: pressed)
            .gesture(tileDrag)
    }

    private var tileDrag: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { v in
                let next = ShelfDragIntent.classify(v.translation, current: intent)
                if next == .takeOut && intent != .takeOut {
                    if intent == .scroll { panEnded(0) }
                    if item.isAvailable {
                        if !ShelfDragOut.begin(item, thumbnail: model.shelf.thumbnails[item.url], model: model) {
                            showNotice(model.shelf.lastError ?? "File is unavailable to drag.")
                        }
                    } else {
                        showNotice("This file is unavailable. Reconnect its location or retry.")
                    }
                }
                intent = next
                if intent == .scroll { pan(v.translation.width) }
            }
            .onEnded { v in
                if intent == .scroll { panEnded(v.predictedEndTranslation.width) }
                intent = .undecided
            }
    }

    @ViewBuilder private var itemActions: some View {
        Button("Open") { openItem() }.disabled(!item.isAvailable)
        Button("Show in Finder") {
            guard canUseFile else { return }
            model.shelf.reveal(item); showNotice(model.shelf.lastError)
        }.disabled(!item.isAvailable)
        Button("Copy") {
            guard canUseFile else { return }
            model.shelf.copy(item); showNotice(model.shelf.lastError)
        }.disabled(!item.isAvailable)
        if !item.isAvailable {
            Button("Retry Access") {
                guard model.capturePresentationAllowed, !model.isSnapshot else { return }
                model.shelf.prune(); showNotice(model.shelf.lastError)
            }
        }
        Divider()
        Button(item.isGenerated ? "Move Saved Copy to Trash" : "Remove Reference from Shelf") { requestRemoval() }
    }

    private var canUseFile: Bool { item.isAvailable && model.capturePresentationAllowed && !model.isSnapshot }

    private func openItem() {
        guard canUseFile else { return }
        Sounds.play(.press)
        if !reduceMotion {
            pressed = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { pressed = false }
        }
        model.shelf.open(item)
        showNotice(model.shelf.lastError)
    }

    private func requestRemoval() {
        guard model.capturePresentationAllowed, !model.isSnapshot else { return }
        if item.isGenerated { confirmSavedCopyRemoval = true } else { remove() }
    }

    private func remove() {
        guard model.capturePresentationAllowed, !model.isSnapshot else { return }
        withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.75)) { model.shelf.remove(item) }
        showNotice(model.shelf.lastError)
    }
}

/// Makes the whole open notch accept drops. (Skipped in snapshot renders,
/// which can't draw system drop targets.)
struct ShelfDropZone: ViewModifier {
    let model: NotchModel

    func body(content: Content) -> some View {
        if model.isSnapshot {
            content
        } else {
            content.onDrop(of: ShelfStore.dropTypes, isTargeted: Binding(
                get: { model.dropTargeted },
                set: { on in withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { model.dropTargeted = on } }
            )) { model.dropped($0) }
        }
    }
}

// MARK: - AirDrop

/// Drop files here to send them with AirDrop. Click it to AirDrop
/// everything on the shelf.
private struct AirDropZone: View {
    let model: NotchModel
    let showNotice: (String?) -> Void
    @State private var targeted = false
    @State private var hovering = false
    @State private var sent = 0
    @FocusState private var sendFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Same curve as the notch corner it sits in, with an even gap all round.
        let shape = RoundedRectangle(cornerRadius: model.concentricRadius(), style: .continuous)
        let available = !model.shelf.items.isEmpty && model.shelf.items.allSatisfy(\.isAvailable)
        ZStack {
        Button { sendShelf() } label: {
        VStack(spacing: 6) {
            ZStack {
                // No repeating animation in Reduce Motion.
                if targeted && !reduceMotion {
                    Ripples().transition(.opacity)
                }
                AirDropGlyph()
                    .frame(width: 28, height: 28)
                    .symbolEffect(.bounce, value: sent)
                    .scaleEffect(targeted && !reduceMotion ? 1.15 : 1)
            }
            .frame(width: 52, height: 52)
            Text(targeted ? "Let go" : "AirDrop")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .contentTransition(.opacity)
            if !available && !model.shelf.items.isEmpty && !targeted {
                Text("Drop only")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(targeted ? Color.accentAirDrop : .white.opacity(hovering ? 0.9 : 0.65))
        .frame(width: 92)
        .frame(maxHeight: .infinity)
        .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(!available || model.isSnapshot || !model.capturePresentationAllowed)
        .focused($sendFocused)
        .accessibilityLabel("AirDrop shelf")
        .accessibilityValue(available ? "Send shelf or drop files" : "Direct drop only")
        }
        .frame(width: 92)
        .frame(maxHeight: .infinity)
        .background(shape.fill(targeted ? Color.accentAirDrop.opacity(0.16) : .white.opacity(hovering || sendFocused ? 0.08 : 0.04)))
        .overlay(shape.stroke(targeted ? Color.accentAirDrop.opacity(0.7) : .white.opacity(0.12),
                              style: StrokeStyle(lineWidth: 1.5, dash: targeted ? [] : [5, 4])))
        .contentShape(shape)
        .scaleEffect(reduceMotion ? 1 : (targeted ? 1.05 : (hovering ? 1.02 : 1)))
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.6), value: targeted)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovering)
        .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
        .modifier(AirDropTarget(model: model, targeted: $targeted) { outcome in
            if outcome == .sent && !reduceMotion { sent += 1 }
            showNotice(outcome.message)
        })
        .help(available ? "Drop files here to AirDrop them, or click to AirDrop everything on the shelf"
                        : model.shelf.items.isEmpty ? "Drop files here to AirDrop them"
                        : "Some shelf files are unavailable; reconnect before sending the shelf. Direct drops are still accepted.")
        .accessibilityElement(children: .contain)
    }

    private func sendShelf() {
        guard !model.isSnapshot, model.capturePresentationAllowed else { return }
        let items = model.shelf.items
        guard !items.isEmpty else { return }
        guard items.allSatisfy(\.isAvailable) else {
            showNotice("Reconnect unavailable files before sending the shelf.")
            return
        }
        let leases = items.compactMap { model.shelf.access($0) }
        guard leases.count == items.count else {
            showNotice(model.shelf.lastError ?? "Some shelf files are unavailable.")
            return
        }
        Sounds.play(.press)
        AirDrop.send(leases) { outcome in
            if outcome == .sent && !reduceMotion { sent += 1 }
            showNotice(outcome.message)
        }
    }
}

private struct AirDropTarget: ViewModifier {
    let model: NotchModel
    @Binding var targeted: Bool
    let onSend: (AirDropOutcome) -> Void

    func body(content: Content) -> some View {
        if model.isSnapshot {
            content
        } else {
            content.onDrop(of: ShelfStore.dropTypes, isTargeted: $targeted) { providers in
                guard model.capturePresentationAllowed else { return false }
                return AirDrop.sendDrop(providers, completion: onSend)
            }
        }
    }
}

/// AirDrop-style rings, drawn so it matches the other notch icons.
private struct AirDropGlyph: View {
    var body: some View {
        Canvas { ctx, s in
            let c = CGPoint(x: s.width / 2, y: s.height / 2)
            let lw = s.width * 0.08
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - lw * 1.1, y: c.y - lw * 1.1, width: lw * 2.2, height: lw * 2.2)),
                     with: .foreground)
            for (i, r) in [0.2, 0.33, 0.46].enumerated() {
                var arc = Path()
                // Open at the bottom, like the AirDrop rings.
                arc.addArc(center: c, radius: s.width * r, startAngle: .degrees(125 - Double(i) * 6),
                           endAngle: .degrees(55 + Double(i) * 6), clockwise: false)
                ctx.stroke(arc, with: .foreground, style: StrokeStyle(lineWidth: lw, lineCap: .round))
            }
        }
    }
}

private struct Ripples: View {
    @State private var go = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            ForEach(0..<3) { i in
                Circle()
                    .stroke(Color.accentAirDrop.opacity(0.6), lineWidth: 1.5)
                    .scaleEffect(go ? 1.6 : 0.4)
                    .opacity(go ? 0 : 1)
                    .animation(reduceMotion ? nil : .easeOut(duration: 1.4).repeatForever(autoreverses: false).delay(Double(i) * 0.45), value: go)
            }
        }
        .onAppear { go = !reduceMotion }
        .onChange(of: reduceMotion) { _, reduce in go = !reduce }
    }
}

extension Color {
    /// AirDrop blue.
    static let accentAirDrop = Color(red: 0.25, green: 0.62, blue: 1.0)
}

/// Small "clear all" button in the corner of the shelf.
private struct ClearButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: { Sounds.play(.press); action() }) {
            Image(systemName: hovering ? "trash.fill" : "trash")
                .font(.system(size: 11, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 24, height: 24)
                .background(Circle().fill(.white.opacity(hovering ? 0.16 : 0.06)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.8))
        .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help("Clear shelf: forget references, move saved copies to Trash")
        .accessibilityLabel("Clear shelf")
    }
}
