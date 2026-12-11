import AppKit
import SwiftUI
import FluidMotion

// Developer-only tools. Never shown to normal users; only reachable with
//   Notchalant --motion-lab        (interactive demo window with replay buttons)
//   Notchalant --snapshot <folder> (renders frozen animation frames as PNGs)

@MainActor
enum DevTools {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        if args.contains("--motion-lab") { openLab(); return true }
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            snapshot(to: URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        return false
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

    private static func snapshot(to dir: URL) {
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
