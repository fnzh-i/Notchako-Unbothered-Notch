#if DEBUG
import AppKit
import SwiftUI
import FluidMotion

// Developer-only tools. Never shown to normal users; only reachable with
//   Notchako --motion-lab        (interactive demo window with replay buttons)
//   Notchako --snapshot <folder> (renders frozen animation frames as PNGs)
//   Notchako --store-screenshots <folder> (2880×1800 App Store screenshots)

@MainActor
enum DevTools {
    /// Parse before constructing the live model. Recognized malformed
    /// developer commands must fail closed, never start the regular app.
    enum Request: Equatable {
        case chargingLab, motionLab, snapshot(String), storeScreenshots(String), invalid
    }

    static func request(in args: [String]) -> Request? {
        let flags = ["--charging-lab", "--motion-lab", "--snapshot", "--store-screenshots"]
        guard let index = args.firstIndex(where: { flags.contains($0) }) else { return nil }
        guard args.filter({ flags.contains($0) }).count == 1 else { return .invalid }
        switch args[index] {
        case "--charging-lab": return .chargingLab
        case "--motion-lab": return .motionLab
        case "--snapshot", "--store-screenshots":
            guard index + 1 < args.count, !args[index + 1].isEmpty,
                  !args[index + 1].hasPrefix("--") else { return .invalid }
            return args[index] == "--snapshot" ? .snapshot(args[index + 1]) : .storeScreenshots(args[index + 1])
        default: return .invalid
        }
    }

    static func runIfRequested() -> Bool {
        guard let command = request(in: Array(CommandLine.arguments.dropFirst())) else { return false }
        switch command {
        case .chargingLab: ChargingLab.open()
        case .motionLab: openLab()
        case .snapshot(let path): snapshot(to: URL(fileURLWithPath: path)); exit(0)
        case .storeScreenshots(let path): StoreShots.render(to: URL(fileURLWithPath: path)); exit(0)
        case .invalid:
            FileHandle.standardError.write(Data("Invalid developer command or missing output folder.\n".utf8))
            exit(2)
        }
        return true
    }

    private static var labWindow: NSWindow?

    private static func openLab() {
        NSApp.setActivationPolicy(.regular)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 720),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "Motion Lab"
        w.contentView = NSHostingView(rootView: MotionLabView())
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
        labWindow = w
    }

    // MARK: Snapshots

    static func demoArtwork() -> NSImage {
        NSImage(size: NSSize(width: 200, height: 200), flipped: false) { r in
            NSGradient(colors: [.systemOrange, .systemPink, .systemPurple])?.draw(in: r, angle: 45)
            return true
        }
    }

    private static func save(_ view: some View, _ name: String, to dir: URL) {
        let r = ImageRenderer(content: view)
        r.scale = 2
        r.isOpaque = true
        if let img = r.nsImage, let tiff = img.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("\(name).png"))
            print("wrote \(name).png")
        }
    }

    /// ImageRenderer cannot capture native ScrollViews. Render in an
    /// offscreen hosting window instead, allow geometry callbacks to settle,
    /// and optionally refit the canvas to the measured content. The window
    /// is never ordered onto the screen or activated.
    static func hostedImage<V: View>(
        size initialSize: CGSize, scale: CGFloat = 2,
        fittedSize: (() -> CGSize)? = nil,
        @ViewBuilder view: (CGSize) -> V
    ) -> CGImage? {
        var size = initialSize
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -2000, y: -2000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view(size))
        host.sizingOptions = []
        window.contentView = host
        defer { window.close() }

        // The first proposal uses the safe estimate; the actual pane reports
        // its natural height during host layout. Refit on the same view if it
        // changed. The bounded loop also handles a delayed first callback.
        for _ in 0..<3 {
            host.frame = CGRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            guard let fittedSize else { break }
            let next = fittedSize()
            if next == size { break }
            size = next
            window.setContentSize(size)
            host.rootView = view(size)
        }

        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                                             pixelsWide: Int(ceil(size.width * scale)),
                                             pixelsHigh: Int(ceil(size.height * scale)),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            return nil
        }
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap.cgImage
    }

    private static func saveHosted<V: View>(_ name: String, to dir: URL, size: CGSize,
                                            fittedSize: (() -> CGSize)? = nil,
                                            @ViewBuilder view: (CGSize) -> V) {
        guard let cg = hostedImage(size: size, fittedSize: fittedSize, view: view),
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            return
        }
        try? png.write(to: dir.appendingPathComponent("\(name).png"))
        print("wrote \(name).png")
    }

    // Every fixture owns a unique preference domain and shelf directory.
    // Nothing references live app files or the live extension host.
    private static var fixtureDomains: [(UserDefaults, String)] = []
    private static var fixtureFolders: [URL] = []

    static func fixtureDefaults(_ label: String) -> UserDefaults {
        let suite = "notchako.fixture.\(label).\(UUID().uuidString)"
        let store = UserDefaults(suiteName: suite)!
        fixtureDomains.append((store, suite))
        return store
    }

    static func fixtureShelf(store: UserDefaults) -> ShelfStore {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("notchako-fixture-shelf-\(UUID().uuidString)", isDirectory: true)
        let recovery = fixtureRecoveryFolder(for: folder)
        fixtureFolders.append(contentsOf: [folder, recovery])
        var io = ShelfIO.live
        // Debug screenshots/tests never put synthetic content in the owner's
        // system Trash. Preserve removed bytes in a fixture-owned sibling.
        io.trash = { source in
            let stage = source.deletingLastPathComponent()
            guard stage.lastPathComponent.hasPrefix(".notchako-recovery-"),
                  stage.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path else {
                throw CocoaError(.fileWriteNoPermission)
            }
            try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true)
            let destination = recovery.appendingPathComponent(UUID().uuidString + "-" + source.lastPathComponent)
            try FileManager.default.moveItem(at: source, to: destination)
        }
        return ShelfStore(store: store, folder: folder, keepsTemporaryFiles: false, io: io)
    }

    static func fixtureRecoveryFolder(for folder: URL) -> URL {
        folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + ".recovery", isDirectory: true)
    }

    static func freshLayouts() -> LayoutStore {
        LayoutStore(store: fixtureDefaults("layouts"))
    }

    static func fixtureModel(_ label: String, shelf: ShelfStore? = nil) -> NotchModel {
        let store = fixtureDefaults(label)
        let isolatedShelf = shelf ?? fixtureShelf(store: store)
        #if EXTENSION_HOST
        let host = ExtensionHost(backend: InertExtensionBackend(),
                                 preferences: ExtensionPreferenceStore(defaults: store),
                                 reveal: { _ in }, openURL: { _ in })
        let model = NotchModel(prefs: Preferences(store: store), shelf: isolatedShelf,
                               layouts: freshLayouts(), extensions: host)
        #else
        let model = NotchModel(prefs: Preferences(store: store), shelf: isolatedShelf,
                               layouts: freshLayouts())
        #endif
        model.isSnapshot = true
        return model
    }

    static func clearFixtures() {
        for (store, suite) in fixtureDomains { store.removePersistentDomain(forName: suite) }
        for folder in fixtureFolders { try? FileManager.default.removeItem(at: folder) }
        fixtureDomains.removeAll()
        fixtureFolders.removeAll()
    }

    private static func snapshot(to dir: URL) {
        defer { clearFixtures() }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let font = Font.system(size: 56, weight: .semibold, design: .rounded)
        let frames: [(String, AnyView)] = [
            ("mask_profile", AnyView(Rectangle().fill(.white).frame(width: 100, height: 300)
                .frame(width: 100, height: 100).modifier(SoftEdgeMask(active: true))
                .border(.red))),
            ("counter_carry_99.5_of_100", AnyView(RollingCounterFrame(units: 99.5, target: 100, precision: 0).font(font))),
            ("counter_mid_600.4_of_1195", AnyView(RollingCounterFrame(units: 600.4, target: 1195, precision: 0).font(font))),
            ("counter_decimal_mid", AnyView(HStack(spacing: 0) {
                RollingCounterFrame(units: 2187.35, target: 3596, precision: 2); Text("%") }.font(font))),
            ("counter_settled_35.96pct", AnyView(HStack(spacing: 0) {
                RollingCounterFrame(units: 3596, target: 3596, precision: 2); Text("%") }.font(font))),
            ("text_word_0.35s", AnyView(FluidText("Rises into place", mode: .word, previewTime: 0.35).font(font))),
            ("text_char_0.30s", AnyView(FluidText("Ready", mode: .character, previewTime: 0.30).font(font))),
            ("text_settled", AnyView(FluidText("Rises into place", mode: .word, previewTime: 5).font(font))),
            ("rounded_heavy_preset", AnyView(RollingCounterFrame(units: 1195, target: 1195, precision: 0)
                .font(.system(size: 56)).fluidTypography(.roundedHeavy))),
        ]
        // Liquid notch at key moments of the animation.
        let liquid: [(String, LiquidWobble, CGFloat, CGFloat, CGFloat)] = [
            ("shades_rest_open", LiquidWobble(), 460, 160, 17),
            ("shades_mid_motion", LiquidWobble(stretch: 1.1, bridge: 1), 460, 160, 17),
            ("shades_settling", LiquidWobble(stretch: -0.2, bridge: 0.4), 460, 160, 17),
            ("shades_collapsed", LiquidWobble(), 200, 32, 0),
        ]
        for (name, wobble, width, height, depth) in liquid {
            let v = LiquidNotch(width: width, height: height, cornerRadius: depth > 0 ? 44 : 12, ear: depth > 0 ? 14 : 6,
                                bridgeWidth: min(max(width * 0.2, 80), 120), bridgeDepth: depth, wobble: wobble)
                .frame(width: 640, height: 360)
                .background(LinearGradient(colors: [.purple, .orange, .teal], startPoint: .topLeading, endPoint: .bottomTrailing))
            save(v, name, to: dir)
        }

        // Home page with the top-strip controls, on a black notch.
        let home = fixtureModel("home")
        home.isSnapshot = true
        home.notchSize = CGSize(width: 200, height: 34)
        home.state = .expanded
        home.battery = BatteryInfo(percent: 71, isCharging: true, isPluggedIn: true)
        save(NotchView(model: home).frame(width: 760, height: 200).background(Color(white: 0.3)), "home_top_strip", to: dir)
        for shape in MirrorShape.allCases {
            home.prefs.mirrorShape = shape
            save(NotchView(model: home).frame(width: 760, height: 200).background(Color(white: 0.3)), "home_mirror_\(shape.rawValue)", to: dir)
        }

        // Mirror icons, big, to check the drawing.
        save(HStack(spacing: 30) {
            MirrorGlyph(size: 16); MirrorGlyph(size: 64); MirrorGlyph(size: 64, off: true)
        }.foregroundStyle(.white).padding(30).background(.black), "mirror_icons", to: dir)

        // Shelf: empty, and with a few things on it.
        let shelfModel = fixtureModel("shelf")
        shelfModel.isSnapshot = true
        shelfModel.shelf.clear()
        shelfModel.state = .expanded
        shelfModel.page = .shelf
        save(NotchView(model: shelfModel).frame(width: 760, height: 220).background(Color(white: 0.3)), "shelf_empty", to: dir)
        if let tiff = demoArtwork().tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            shelfModel.shelf.addData(png, name: "Sunset.png")
        }
        shelfModel.shelf.addData(Data("Notes".utf8), name: "Meeting notes.txt")
        shelfModel.shelf.add([URL(fileURLWithPath: "/System/Applications/Calculator.app")])
        Thread.sleep(forTimeInterval: 0.5)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))   // let thumbnails arrive
        save(NotchView(model: shelfModel).frame(width: 760, height: 220).background(Color(white: 0.3)), "shelf_items", to: dir)
        for i in 1...6 { shelfModel.shelf.addData(Data("Draft \(i)".utf8), name: "Draft \(i).txt") }
        save(NotchView(model: shelfModel).frame(width: 760, height: 220).background(Color(white: 0.3)), "shelf_full", to: dir)
        shelfModel.shelf.clear()

        // Music: player on the home page, and the "wings" while closed.
        let music = fixtureModel("music")
        music.isSnapshot = true
        music.startMusicPreview(NowPlayingInfo(
            title: "Midnight Drive", artist: "The Notchakos", album: "Demo", bundleID: "com.apple.Music",
            appBundleID: "com.apple.Music", playing: true, rate: 1, duration: 214, elapsed: 83, timestamp: .now,
            shuffleMode: 3, repeatMode: 2, supportedCommands: [6, 7]),
            artwork: Self.demoArtwork())
        music.state = .expanded
        save(NotchView(model: music).frame(width: 760, height: 200).background(Color(white: 0.3)), "music_player", to: dir)
        music.prefs.showCameraButton = false
        save(NotchView(model: music).frame(width: 760, height: 200).background(Color(white: 0.3)), "music_player_no_mirror", to: dir)
        music.state = .collapsed
        save(NotchView(model: music).frame(width: 760, height: 60).background(Color(white: 0.3)), "music_activity", to: dir)
        music.prefs.resetToDefaults()

        // Widgets: each profile, every clock style, and edit mode.
        let board = fixtureModel("widgets")
        board.isSnapshot = true
        board.notchSize = CGSize(width: 200, height: 34)
        board.state = .expanded
        board.battery = BatteryInfo(percent: 71, isCharging: false, isPluggedIn: false)
        board.startMusicPreview(NowPlayingInfo(
            title: "Midnight Drive", artist: "The Notchakos", album: "Demo", bundleID: "com.apple.Music",
            appBundleID: "com.apple.Music", playing: true, rate: 1, duration: 214, elapsed: 83, timestamp: .now,
            shuffleMode: 3, repeatMode: 2, supportedCommands: [6, 7]),
            artwork: Self.demoArtwork())
        let now = Date()
        CalendarFeed.shared.preview([
            .init(id: "1", title: "Design review", start: now.addingTimeInterval(1800), end: now.addingTimeInterval(5400),
                  allDay: false, color: .systemOrange),
            .init(id: "2", title: "Lunch with Sam", start: now.addingTimeInterval(9000), end: now.addingTimeInterval(12600),
                  allDay: false, color: .systemGreen),
            .init(id: "3", title: "Ship Notchako", start: now.addingTimeInterval(90000), end: now.addingTimeInterval(93600),
                  allDay: false, color: .systemPurple),
        ])
        func shot(_ name: String, height: CGFloat = 240) {
            save(NotchView(model: board).frame(width: 760, height: height).background(Color(white: 0.3)), name, to: dir)
        }
        shot("widgets_default")
        board.layouts.select(board.layouts.profiles[1].id)
        board.layouts.setNoteText(profileID: board.layouts.activeID, widgetID: board.layouts.widgets[2].id, text: "Notako 2.0 launch\nPolish the streaks screen\nRecord the demo video #roadmap #launch #design" }
        shot("widgets_focus")
        save(TakoMark().frame(width: 240).padding(20).background(.white), "tako_mark", to: dir)
        board.layouts.add(.shortcuts)
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { board.setEditing(true) }
        shot("widgets_editing")
        withTransaction(still) { board.setEditing(false) }
        board.layouts.addBlank()
        let clockID = board.layouts.widgets[0].id
        for style in ClockStyle.allCases {
            board.layouts.update(clockID) { $0.clockStyle = style; $0.showSeconds = style == .compact }
            shot("clock_\(style.rawValue)", height: 200)
        }

        // Settings snapshots use a private demo store and an inert extension
        // backend, never the running app's settings, shelf or companions.
        let settingsModel = fixtureModel("settings")
        settingsModel.isSnapshot = true
        settingsModel.state = .expanded
        settingsModel.page = .settings
        saveHosted("settings_in_notch", to: dir, size: CGSize(width: 760, height: 460)) { size in
            NotchView(model: settingsModel).frame(width: size.width, height: size.height)
                .background(Color(white: 0.3))
        }

        // Every settings tab, exactly as it renders inside the notch. Capture
        // the measured actual pane height (including the cap for scrolling).
        for tab in SettingsTab.allCases {
            settingsModel.settingsTab = tab
            let fittedSize = { CGSize(width: 540, height: settingsModel.settingsBodyHeight) }
            saveHosted("settings_\(tab.rawValue.lowercased())", to: dir,
                       size: fittedSize(), fittedSize: fittedSize) { size in
                NotchSettingsView(model: settingsModel)
                    .frame(width: size.width, height: size.height)
                    .background(.black)
                    .environment(\.colorScheme, .dark)
            }
        }

        for (name, view) in frames {
            // Busy gradient background proves the mask is real transparency.
            let framed = view
                .foregroundStyle(.white)
                .padding(.horizontal, 30).padding(.vertical, 40)
                .background(LinearGradient(colors: [.purple, .orange, .teal], startPoint: .topLeading, endPoint: .bottomTrailing))
            let r = ImageRenderer(content: framed)
            r.scale = 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("\(name).png"))
                print("wrote \(name).png")
            }
        }
    }
}

private struct MotionLabView: View {
    @State private var replay = 0
    @State private var live: Double? = 1195
    @State private var status = "Loading"
    @State private var rounded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack {
                    Button("Replay all") { replay += 1 }
                    Button("Random update") { live = Double(Int.random(in: -500...1_200_000)) }
                    Button("Missing data") { live = nil }
                    Button("Toggle status") { status = status == "Loading" ? "Ready" : "Loading" }
                    Toggle("Rounded heavy", isOn: $rounded)
                }
                Group {
                    FluidHeading("Fluid typography", mode: .word, replayToken: replay).font(.largeTitle.bold())
                    FluidText("Short", mode: .character, replayToken: replay).font(.system(size: 40, weight: .bold))
                    FluidText("Lines rise one after another, wrapping exactly where the layout decides, with no hard-coded breaks at all.",
                              mode: .line, replayToken: replay).font(.title3).frame(maxWidth: 420, alignment: .leading)
                    FluidText("A whole paragraph can also move as a single block, which is cheaper and calmer for long text.",
                              mode: .block, replayToken: replay).foregroundStyle(.secondary)
                }
                Divider()
                Group {
                    RollingCounter(value: 1195, replayToken: replay)
                    RollingCounter(value: 35.96, precision: 2, suffix: "%", replayToken: replay)
                    RollingCounter(value: 1250, precision: 2, prefix: "$", replayToken: replay)
                    RollingCounter(value: 128, suffix: " GB", replayToken: replay)
                    RollingCounter(value: -42, replayToken: replay)
                    RollingCounter(value: live, trigger: .change)
                }
                .font(.system(size: 40, weight: .semibold))
                FluidTextTransition(status).font(.title.bold())
                Divider()
                Text("Scroll down: this one starts when 15% visible").foregroundStyle(.secondary)
                Color.clear.frame(height: 500)
                RollingCounter(value: 1_000_000, trigger: .viewport).font(.system(size: 48, weight: .heavy))
            }
            .padding(30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fluidMotion({ var c = FluidMotionConfig.standard; c.typography = rounded ? .roundedHeavy : .inherit; return c }())
    }
}
#endif
