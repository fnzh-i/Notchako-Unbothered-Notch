import AppKit
import SwiftUI

/// Developer-only: renders the Mac App Store screenshots (2880×1800) from the
/// real notch views, with demo content so nothing personal shows up.
///   Notchako --store-screenshots <folder>
@MainActor
enum StoreShots {
    static func render(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let song = NowPlayingInfo(
            title: "Midnight Drive", artist: "The Notchakos", album: "Demo", bundleID: "com.apple.Music",
            appBundleID: "com.apple.Music", playing: true, rate: 1, duration: 214, elapsed: 83, timestamp: .now,
            shuffleMode: 3, repeatMode: 2, supportedCommands: [6, 7])
        let now = Date()
        CalendarFeed.shared.preview([
            .init(id: "1", title: "Design review", start: now.addingTimeInterval(1800), end: now.addingTimeInterval(5400),
                  allDay: false, color: .systemOrange),
            .init(id: "2", title: "Lunch with Sam", start: now.addingTimeInterval(9000), end: now.addingTimeInterval(12600),
                  allDay: false, color: .systemGreen),
            .init(id: "3", title: "Ship Notchako", start: now.addingTimeInterval(90000), end: now.addingTimeInterval(93600),
                  allDay: false, color: .systemPurple),
        ])

        func model(_ suite: String, shelf: ShelfStore? = nil) -> NotchModel {
            let store = UserDefaults(suiteName: suite)!
            store.removePersistentDomain(forName: suite)
            let m = shelf.map { NotchModel(prefs: Preferences(store: store), shelf: $0, layouts: DevTools.freshLayouts()) }
                ?? NotchModel(prefs: Preferences(store: store), layouts: DevTools.freshLayouts())
            m.isSnapshot = true
            m.notchSize = CGSize(width: 200, height: 34)
            m.state = .expanded
            return m
        }

        // 1. Widgets
        let board = model("notchako.storeshots.widgets")
        board.startMusicPreview(song, artwork: DevTools.demoArtwork())
        hero(board, to: dir)
        save(board, word: "WIDGETS", title: [("Your notch,\neffortlessly ", false), ("cool", true)],
             line1: "Music, Clock, Calendar and Notes", line2: "Right where you look",
             wallpaper: [.indigo, .purple, Color(red: 0.95, green: 0.45, blue: 0.4)], "01-widgets", to: dir)

        // 2. Focus profile with a note
        board.layouts.select(board.layouts.profiles[1].id)
        board.layouts.update(board.layouts.widgets[2].id) {
            $0.noteText = "Ship the update\nPolish the settings screen\nRecord the demo video #launch #design"
        }
        save(board, word: "PROFILES", title: [("A layout for\nevery ", false), ("mood", true)],
             line1: "Default, Focus or your own", line2: "Switch in a click",
             wallpaper: [.teal, .blue, .indigo], "02-profiles", to: dir)

        // 3. Arrange widgets
        board.layouts.select(board.layouts.profiles[0].id)
        board.layouts.add(.shortcuts)
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { board.setEditing(true) }
        save(board, word: "ARRANGE", title: [("Arrange it\n", false), ("your way", true)],
             line1: "Drag, resize and add widgets", line2: "The notch flows to fit",
             wallpaper: [.orange, .pink, .purple], "03-arrange", to: dir)
        withTransaction(still) { board.setEditing(false) }

        // 4. Shelf
        let shelfDir = FileManager.default.temporaryDirectory.appendingPathComponent("notchako-storeshots-shelf")
        try? FileManager.default.createDirectory(at: shelfDir, withIntermediateDirectories: true)
        let shelfStore = UserDefaults(suiteName: "notchako.storeshots.shelf")!
        shelfStore.removePersistentDomain(forName: "notchako.storeshots.shelf")
        let shelf = model("notchako.storeshots.shelfprefs", shelf: ShelfStore(store: shelfStore, folder: shelfDir))
        shelf.shelf.clear()
        shelf.page = .shelf
        if let tiff = DevTools.demoArtwork().tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            shelf.shelf.addData(png, name: "Sunset.png")
        }
        let sky = NSImage(size: NSSize(width: 200, height: 200), flipped: false) { r in
            NSGradient(colors: [.systemTeal, .systemBlue, .systemIndigo])?.draw(in: r, angle: 90)
            return true
        }
        if let tiff = sky.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            shelf.shelf.addData(png, name: "Wallpaper.png")
        }
        shelf.shelf.add([URL(fileURLWithPath: "/System/Applications/Calculator.app")])
        RunLoop.main.run(until: Date().addingTimeInterval(1))   // let thumbnails arrive
        save(shelf, word: "SHELF", title: [("Drop it on\nthe ", false), ("notch", true)],
             line1: "Files, images, links and text", line2: "AirDrop in one drop",
             wallpaper: [.blue, .cyan, .teal], "04-shelf", to: dir)
        shelf.shelf.clear()
        try? FileManager.default.removeItem(at: shelfDir)

        // 5. Settings
        let settings = model("notchako.storeshots.settings")
        settings.page = .settings
        save(settings, word: "SETTINGS", title: [("Make it\n", false), ("yours", true)],
             line1: "Shape, motion, sounds and more", line2: "Private. No account.",
             wallpaper: [.green, .teal, .blue], "05-settings", to: dir)

        for suite in ["widgets", "shelf", "shelfprefs", "settings"] {
            UserDefaults.standard.removePersistentDomain(forName: "notchako.storeshots.\(suite)")
        }
    }

    private static let lime = Color(red: 0.62, green: 0.93, blue: 0.29)

    /// A feature screenshot: big faded word, headline on the left, a Mac on the right.
    private static func save(_ model: NotchModel, word: String, title: [(String, Bool)], line1: String, line2: String,
                             wallpaper: [Color], _ name: String, to dir: URL) {
        guard let (notch, size) = notchImage(model, scale: 2) else { return }
        write(Poster(word: word, icon: nil, title: title, titleSize: 76, line1: line1, line2: line2,
                     notch: notch, notchSize: size, wallpaper: wallpaper, screenW: 900, notchShare: 0.74,
                     mac: CGPoint(x: 560, y: 190), textY: 250),
              name, to: dir)
    }

    /// The first, "main" screenshot: icon, headline, and a Mac showing the notch.
    private static func hero(_ model: NotchModel, to dir: URL) {
        guard let (notch, size) = notchImage(model, scale: 2) else { return }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let icon = AppInfo.logo ?? NSImage(contentsOf: root.appendingPathComponent("Support/AppIcon.icns")) ?? NSApp.applicationIconImage!
        write(Poster(word: "NOTCHAKO", icon: icon, title: [("Tired of a\n", false), ("wasted", true), (" notch?", false)],
                     titleSize: 84, line1: "Widgets, Music, Shelf, AirDrop and Mirror", line2: "All in your notch",
                     notch: notch, notchSize: size, wallpaper: [.indigo, .purple, Color(red: 0.95, green: 0.45, blue: 0.4)],
                     screenW: 820, notchShare: 0.62, mac: CGPoint(x: 640, y: 250), textY: 170),
              "00-main", to: dir)
    }

    /// Renders just the open notch, with see-through corners and its shadow.
    /// Some notch pages render wrong on a see-through background, so the
    /// notch is rendered on black and on white, and the transparency is
    /// worked out from the difference (this also keeps the soft shadow).
    private static func notchImage(_ model: NotchModel, scale: CGFloat) -> (NSImage, CGSize)? {
        model.battery = nil   // the battery counter would freeze mid-roll at 0%
        let nativeSettings = model.page == .settings
        if nativeSettings {
            // Measure the real scroll content before creating the cutout mask.
            _ = DevTools.hostedImage(size: CGSize(width: 760, height: 460)) { size in
                NotchView(model: model).frame(width: size.width, height: size.height)
                    .background(.black)
            }
        }
        let h = model.size.height + 30
        let w = max(760, model.size.width + 60)
        // Only the notch and its shadow are kept; anything else is haze.
        let outline = LiquidNotch(width: model.size.width, height: model.size.height,
                                  cornerRadius: model.bottomRadius, ear: model.topRadius,
                                  bridgeWidth: model.bridgeWidth, bridgeDepth: model.bridgeDepth, wobble: LiquidWobble())
        let keep = ZStack(alignment: .top) {
            Color.white.mask(outline).blur(radius: 16).offset(y: 6)
            Color.white.mask(outline)
        }
        .frame(width: w, height: h, alignment: .top)
        guard let img = cutOut(NotchView(model: model).frame(width: w, height: h), keep: keep,
                               size: CGSize(width: w, height: h), scale: scale, nativeSettings: nativeSettings) else { return nil }
        return (img, CGSize(width: w, height: h))
    }

    private static func write(_ view: some View, _ name: String, to dir: URL) {
        let r = ImageRenderer(content: view)
        r.scale = 2
        r.isOpaque = true
        guard let cg = r.cgImage,
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return }
        try? png.write(to: dir.appendingPathComponent("\(name).png"))
        print("wrote \(name).png (\(cg.width)×\(cg.height))")
    }

    private static func cutOut(_ view: some View, keep: some View, size: CGSize, scale: CGFloat, nativeSettings: Bool = false) -> NSImage? {
        func render(_ v: some View, _ bg: Color, native: Bool = false) -> CGImage? {
            if native {
                return DevTools.hostedImage(size: size, scale: scale) { _ in
                    v.background(bg)
                }
            }
            let r = ImageRenderer(content: v.background(bg))
            r.scale = scale
            r.isOpaque = true
            return r.cgImage
        }
        guard let black = render(view, .black, native: nativeSettings),
              let white = render(view, .white, native: nativeSettings),
              let mask = render(keep, .black),
              black.width == white.width, black.height == white.height,
              black.width == mask.width, black.height == mask.height else { return nil }
        let w = black.width, h = black.height
        func pixels(_ img: CGImage) -> [UInt8] {
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return buf
        }
        let b = pixels(black), wh = pixels(white), m = pixels(mask)
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for i in stride(from: 0, to: out.count, by: 4) {
            // On black a pixel shows color×alpha; on white it adds (1 − alpha).
            let diff = (Int(wh[i]) - Int(b[i]) + Int(wh[i + 1]) - Int(b[i + 1]) + Int(wh[i + 2]) - Int(b[i + 2])) / 3
            let alpha = UInt8(clamping: (255 - diff) * Int(m[i]) / 255)
            out[i] = min(b[i], alpha); out[i + 1] = min(b[i + 1], alpha); out[i + 2] = min(b[i + 2], alpha)
            out[i + 3] = alpha
        }
        let ctx = CGContext(data: &out, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        guard let cg = ctx.makeImage() else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: size.width, height: size.height))
    }

    /// One 1440×900 screenshot in the shared style.
    private struct Poster: View {
        let word: String
        let icon: NSImage?
        let title: [(String, Bool)]   // (text, highlighted)
        let titleSize: CGFloat
        let line1: String
        let line2: String
        let notch: NSImage
        let notchSize: CGSize
        let wallpaper: [Color]
        let screenW: CGFloat
        let notchShare: CGFloat
        let mac: CGPoint
        let textY: CGFloat

        var body: some View {
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(red: 0.11, green: 0.12, blue: 0.10), Color(red: 0.03, green: 0.03, blue: 0.04)],
                               startPoint: .top, endPoint: .bottom)
                Circle().fill(lime.opacity(0.22)).frame(width: 900).blur(radius: 200).offset(x: 760, y: 380)
                // Big faded word in the background.
                VStack(alignment: .leading, spacing: -70) {
                    ForEach(0..<3, id: \.self) { row in
                        Text(word)
                            .font(.system(size: 230, weight: .black, design: .rounded))
                            .kerning(18)
                            .foregroundStyle(.white.opacity(0.06 - Double(row) * 0.015))
                    }
                }
                .fixedSize()
                .offset(x: -20, y: -40)

                // Left: icon and words.
                VStack(alignment: .leading, spacing: 26) {
                    if let icon {
                        Image(nsImage: icon).resizable().frame(width: 150, height: 150)
                            .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                    }
                    title.reduce(Text("")) { $0 + Text($1.0).foregroundStyle($1.1 ? lime : .white) }
                        .font(.system(size: titleSize, weight: .heavy, design: .rounded))
                        .lineSpacing(-6)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 12) {
                        Text(line1)
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .kerning(3)
                            .foregroundStyle(.white.opacity(0.85))
                        Text(line2)
                            .font(.system(size: 30, weight: .heavy, design: .rounded))
                            .kerning(6)
                            .foregroundStyle(lime)
                    }
                }
                .frame(width: icon == nil ? 540 : 640, alignment: .leading)
                .offset(x: 96, y: textY)

                macBook.offset(x: mac.x, y: mac.y)
            }
            .frame(width: 1440, height: 900, alignment: .topLeading)
            .clipped()
            .environment(\.colorScheme, .dark)
        }

        /// A landscape MacBook: screen in a thin bezel, plus the base.
        private var macBook: some View {
            let screenH = screenW * 10 / 16
            let shown = screenW * notchShare
            let scale = shown / notchSize.width
            return VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    RoundedRectangle(cornerRadius: 30, style: .continuous)
                        .fill(Color(white: 0.06))
                        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).stroke(Color(white: 0.3), lineWidth: 2.5))
                    ZStack(alignment: .top) {
                        LinearGradient(colors: wallpaper, startPoint: .topLeading, endPoint: .bottomTrailing)
                        Image(nsImage: notch).resizable()
                            .frame(width: shown, height: notchSize.height * scale)
                    }
                    .frame(width: screenW, height: screenH)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 4,
                                                      bottomTrailingRadius: 4, topTrailingRadius: 18, style: .continuous))
                    .padding(16)
                }
                .frame(width: screenW + 32, height: screenH + 32)
                // The base, a little wider than the screen.
                ZStack(alignment: .top) {
                    UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 22,
                                           bottomTrailingRadius: 22, topTrailingRadius: 3, style: .continuous)
                        .fill(LinearGradient(colors: [Color(white: 0.55), Color(white: 0.25)], startPoint: .top, endPoint: .bottom))
                        .frame(width: screenW + 150, height: 22)
                    UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 10,
                                           bottomTrailingRadius: 10, topTrailingRadius: 0, style: .continuous)
                        .fill(Color(white: 0.18))
                        .frame(width: 150, height: 9)
                }
            }
            .shadow(color: .black.opacity(0.6), radius: 40, y: 20)
        }
    }
}
