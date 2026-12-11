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
                        ClearButton { withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { shelf.clear() } }
                            .padding(2)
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
                AirDropZone(model: model)
            }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, NotchModel.edgeInset)
        .padding(.top, 4)
        .padding(.bottom, NotchModel.edgeInset)
        .onAppear { model.shelf.prune() }
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: shelf.items.isEmpty)
    }

    private var tiles: some View {
        HStack(spacing: 6) {
            ForEach(model.shelf.items) { item in
                ShelfTile(model: model, item: item, pan: pan, panEnded: panEnded)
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
    }
}

/// Starts a real macOS file drag from the shelf, so you can drop the full
/// original file into Finder, Mail, a browser and so on.
@MainActor
final class ShelfDragOut: NSObject, NSDraggingSource {
    private static var current: ShelfDragOut?
    private let model: NotchModel

    private init(model: NotchModel) { self.model = model }

    static func begin(_ item: ShelfItem, thumbnail: NSImage?, model: NotchModel) {
        guard let event = NSApp.currentEvent, let view = event.window?.contentView else { return }
        let source = ShelfDragOut(model: model)
        current = source
        let dragItem = NSDraggingItem(pasteboardWriter: item.url as NSURL)
        let image = thumbnail ?? NSWorkspace.shared.icon(forFile: item.url.path)
        let point = view.convert(event.locationInWindow, from: nil)
        dragItem.setDraggingFrame(NSRect(x: point.x - 32, y: point.y - 32, width: 64, height: 64), contents: image)
        model.dragOutBegan()
        view.beginDraggingSession(with: [dragItem], event: event, source: source)
    }

    nonisolated func draggingSession(_ session: NSDraggingSession,
                                     sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .generic] : []
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                                     operation: NSDragOperation) {
        MainActor.assumeIsolated {
            model.mouseUp()          // the notch can close again
            Self.current = nil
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
    @State private var hovering = false
    @State private var pressed = false
    @State private var intent = ShelfDragIntent.undecided

    var body: some View {
        let shelf = model.shelf
        VStack(spacing: 4) {
            Group {
                if let thumb = shelf.thumbnails[item.url] {
                    Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "doc").font(.system(size: 24))
                }
            }
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(color: .black.opacity(0.4), radius: 3, y: 2)

            Text(item.name)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .frame(height: 26, alignment: .top)
        }
        .frame(width: 74)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(hovering ? 0.1 : 0)))
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button {
                    Sounds.play(.press)
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { shelf.remove(item) }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Color(white: 0.25)))
                        .overlay(Circle().stroke(.white.opacity(0.15), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .padding(4)          // inside the tile, so the shelf edge never cuts it off
                .help("Remove from shelf")
                .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .contentShape(Rectangle())
        .scaleEffect(pressed ? 0.92 : (hovering ? 1.04 : 1))
        .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
        .animation(.spring(response: 0.25, dampingFraction: 0.65), value: hovering)
        .animation(.spring(response: 0.2, dampingFraction: 0.6), value: pressed)
        // Click: open it in its app (Preview for images, etc.).
        .onTapGesture {
            Sounds.play(.press)
            pressed = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { pressed = false }
            shelf.open(item)
        }
        // Drag sideways to scroll; pull it out of the row to take the full file with you.
        .gesture(DragGesture(minimumDistance: 3)
            .onChanged { v in
                let next = ShelfDragIntent.classify(v.translation, current: intent)
                if next == .takeOut && intent != .takeOut {
                    if intent == .scroll { panEnded(0) }
                    ShelfDragOut.begin(item, thumbnail: shelf.thumbnails[item.url], model: model)
                }
                intent = next
                if intent == .scroll { pan(v.translation.width) }
            }
            .onEnded { v in
                if intent == .scroll { panEnded(v.predictedEndTranslation.width) }
                intent = .undecided
            })
        .contextMenu {
            Button("Open") { shelf.open(item) }
            Button("Show in Finder") { shelf.reveal(item) }
            Button("Copy") { shelf.copy(item) }
            Divider()
            Button("Remove from Shelf") { withAnimation { shelf.remove(item) } }
        }
        .help(item.name)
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
    @State private var targeted = false
    @State private var hovering = false
    @State private var sent = 0

    var body: some View {
        // Same curve as the notch corner it sits in, with an even gap all round.
        let shape = RoundedRectangle(cornerRadius: model.concentricRadius(), style: .continuous)
        VStack(spacing: 6) {
            ZStack {
                // Ripples spread out while you hold a file over it.
                if targeted {
                    Ripples().transition(.opacity)
                }
                AirDropGlyph()
                    .frame(width: 28, height: 28)
                    .symbolEffect(.bounce, value: sent)
                    .scaleEffect(targeted ? 1.15 : 1)
            }
            .frame(width: 52, height: 52)
            Text(targeted ? "Let go" : "AirDrop")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .contentTransition(.opacity)
        }
        .foregroundStyle(targeted ? Color.accentAirDrop : .white.opacity(hovering ? 0.9 : 0.65))
        .frame(width: 92)
        .frame(maxHeight: .infinity)
        .background(shape.fill(targeted ? Color.accentAirDrop.opacity(0.16) : .white.opacity(hovering ? 0.08 : 0.04)))
        .overlay(shape.stroke(targeted ? Color.accentAirDrop.opacity(0.7) : .white.opacity(0.12),
                              style: StrokeStyle(lineWidth: 1.5, dash: targeted ? [] : [5, 4])))
        .contentShape(shape)
        .scaleEffect(targeted ? 1.05 : (hovering ? 1.02 : 1))
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: targeted)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
        .onTapGesture {
            let urls = model.shelf.items.map(\.url)
            guard !urls.isEmpty else { NSSound.beep(); return }
            Sounds.play(.press)
            sent += 1
            AirDrop.send(urls)
        }
        .modifier(AirDropTarget(model: model, targeted: $targeted) { sent += 1 })
        .help(model.shelf.items.isEmpty ? "Drop files here to AirDrop them"
                                        : "Drop files here to AirDrop them, or click to AirDrop everything on the shelf")
    }
}

private struct AirDropTarget: ViewModifier {
    let model: NotchModel
    @Binding var targeted: Bool
    let onSend: () -> Void

    func body(content: Content) -> some View {
        if model.isSnapshot {
            content
        } else {
            content.onDrop(of: ShelfStore.dropTypes, isTargeted: $targeted) { providers in
                ShelfStore.resolveFiles(providers, savingInto: AirDrop.folder) { urls in
                    onSend()
                    AirDrop.send(urls)
                }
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

    var body: some View {
        ZStack {
            ForEach(0..<3) { i in
                Circle()
                    .stroke(Color.accentAirDrop.opacity(0.6), lineWidth: 1.5)
                    .scaleEffect(go ? 1.6 : 0.4)
                    .opacity(go ? 0 : 1)
                    .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false).delay(Double(i) * 0.45), value: go)
            }
        }
        .onAppear { go = true }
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
        .help("Clear shelf")
    }
}
