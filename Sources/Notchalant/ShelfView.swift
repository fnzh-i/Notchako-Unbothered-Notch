import SwiftUI

// MARK: - Top-strip button

/// Tray icon next to ⏻. Shows how many things are on the shelf.
struct ShelfButton: View {
    let model: NotchModel

    var body: some View {
        let count = model.shelf.items.count
        NotchButton(help: "Shelf", plain: true, action: { model.show(.shelf) }) {
            Image(systemName: count > 0 ? "tray.full" : "tray")
                .contentTransition(.symbolEffect(.replace))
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

    var body: some View {
        let shelf = model.shelf
        let targeted = model.dropTargeted
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                NotchButton(symbol: "chevron.left", help: "Back") { model.show(.home) }
                Text("Shelf").font(.system(size: 14, weight: .semibold, design: .rounded))
                if !shelf.items.isEmpty {
                    Text("\(shelf.items.count)")
                        .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.45))
                        .contentTransition(.numericText())
                }
                Spacer()
                if !shelf.items.isEmpty {
                    NotchButton(symbol: "trash", help: "Clear shelf") {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { shelf.clear() }
                    }
                    .transition(.scale.combined(with: .opacity))
                }
            }

            ZStack {
                if shelf.items.isEmpty {
                    EmptyShelf(targeted: targeted).transition(.opacity)
                } else {
                    Group {
                        if model.isSnapshot {
                            tiles.frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            ScrollView(.horizontal, showsIndicators: false) { tiles }
                        }
                    }
                    .overlay {
                        // Glow while you drag more in.
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(.white.opacity(targeted ? 0.5 : 0), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                            .allowsHitTesting(false)
                    }
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scaleEffect(targeted ? 1.02 : 1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 12)
        .onAppear { model.shelf.prune() }
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: shelf.items.isEmpty)
    }

    private var tiles: some View {
        HStack(spacing: 6) {
            ForEach(model.shelf.items) { item in
                ShelfTile(model: model, item: item)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.3, anchor: .top).combined(with: .opacity),
                        removal: .scale(scale: 0.6).combined(with: .opacity)))
            }
        }
        .padding(.horizontal, 4)
        .animation(.spring(response: 0.4, dampingFraction: 0.68), value: model.shelf.items)
    }
}

private struct EmptyShelf: View {
    let targeted: Bool

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 22, weight: .medium))
                .symbolEffect(.bounce, value: targeted)
            Text(targeted ? "Let go to add" : "Drop files, images or links here")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .contentTransition(.opacity)
        }
        .foregroundStyle(.white.opacity(targeted ? 0.9 : 0.5))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.white.opacity(targeted ? 0.1 : 0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.white.opacity(targeted ? 0.5 : 0.18), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
        )
    }
}

// MARK: - One item

private struct ShelfTile: View {
    let model: NotchModel
    let item: ShelfItem
    @State private var hovering = false
    @State private var pressed = false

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
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { shelf.remove(item) }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Color(white: 0.25)))
                        .overlay(Circle().stroke(.white.opacity(0.15), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .offset(x: 2, y: -2)
                .help("Remove from shelf")
                .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .contentShape(Rectangle())
        .scaleEffect(pressed ? 0.92 : (hovering ? 1.04 : 1))
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.25, dampingFraction: 0.65), value: hovering)
        .animation(.spring(response: 0.2, dampingFraction: 0.6), value: pressed)
        // Click: open it in its app (Preview for images, etc.).
        .onTapGesture {
            pressed = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { pressed = false }
            shelf.open(item)
        }
        // Drag it back out: you get the full original file.
        .onDrag {
            model.dragOutBegan()
            return shelf.dragProvider(for: item)
        } preview: {
            if let thumb = shelf.thumbnails[item.url] {
                Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fit).frame(width: 64, height: 64)
            }
        }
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
