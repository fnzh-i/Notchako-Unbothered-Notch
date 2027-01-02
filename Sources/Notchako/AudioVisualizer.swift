import SwiftUI

/// The music bars show 4 levels: bass, low-mids, mids, highs.
enum AudioBands {
    static let count = 4
}

/// Where the bars get real audio levels from. The GitHub and App Store builds
/// listen themselves (AudioLevelTap). Builds that talk to companion extensions
/// get the levels from the Browser Live Audio extension instead.
protocol AudioLevelSource: AnyObject, Sendable {
    /// Latest levels (0…1) and whether real audio arrived recently.
    func snapshot() -> (levels: [Float], live: Bool)
    /// Listening only happens while bars are on screen and music plays.
    func setActive(_ active: Bool)
}

/// Gentle, musical-looking motion for when live audio isn't available.
enum SyntheticLevels {
    static func levels(at date: Date) -> [Float] {
        let t = date.timeIntervalSinceReferenceDate
        let speeds = [5.1, 7.3, 6.2, 8.9]
        let phases = [0.0, 1.7, 3.1, 4.4]
        return (0..<AudioBands.count).map { i in
            let wave = abs(sin(t * speeds[i] + phases[i])) * (0.65 + 0.35 * sin(t * 1.3 + Double(i)))
            return Float(0.25 + 0.7 * wave)
        }
    }
}

enum AudioBarsPresentationPolicy {
    static func usesLiveView(snapshot: Bool, reduceMotion: Bool) -> Bool {
        !snapshot && !reduceMotion
    }
}

/// The bouncing bars. Drawn with 4 Core Animation layers on a display link,
/// so each frame only moves 4 layers instead of re-laying out the notch.
struct AudioBars: View {
    let model: NotchModel
    let color: Color
    var barWidth: CGFloat = 3.5
    var height: CGFloat = 20
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let playing = (model.nowPlaying.info?.playing ?? false) && model.capturePresentationAllowed
        #if EXTENSION_HOST
        let presentationPlaying = playing && model.extensions.capturePresentationAllowed
        #else
        let presentationPlaying = playing
        #endif
        if !AudioBarsPresentationPolicy.usesLiveView(snapshot: model.isSnapshot, reduceMotion: reduceMotion) {
            // Still images and Reduce Motion should not mount a display link
            // or register an audio-capture consumer. Static bars are decorative.
            HStack(alignment: .center, spacing: barWidth * 0.75) {
                let levels: [CGFloat] = model.isSnapshot ? [0.55, 0.9, 0.4, 0.75] : [0.25, 0.25, 0.25, 0.25]
                ForEach(levels.indices, id: \.self) { index in
                    let level = levels[index]
                    Capsule().fill(color).frame(width: barWidth, height: max(barWidth, height * level))
                }
            }
            .frame(width: barWidth * 4 + barWidth * 0.75 * 3, height: height)
            .accessibilityHidden(true)
        } else {
            bars(presentationPlaying)
        }
    }

    private func bars(_ playing: Bool) -> some View {
        BarsLayerView(playing: playing, color: NSColor(color), barWidth: barWidth) { [weak model] in
            model?.visualizerLevels(at: Date()) ?? [0, 0, 0, 0]
        }
        .frame(width: barWidth * 4 + barWidth * 0.75 * 3, height: height)
        .onAppear { model.visualizerAppeared() }
        .onDisappear { model.visualizerDisappeared() }
        .accessibilityHidden(true)
    }
}

private struct BarsLayerView: NSViewRepresentable {
    let playing: Bool
    let color: NSColor
    let barWidth: CGFloat
    let levels: @MainActor () -> [Float]

    func makeNSView(context: Context) -> BarsNSView { BarsNSView() }

    func updateNSView(_ view: BarsNSView, context: Context) {
        view.barWidth = barWidth
        view.levels = levels
        view.setColor(color)
        view.playing = playing
    }

    static func dismantleNSView(_ view: BarsNSView, coordinator: ()) {
        view.playing = false
        view.levels = nil
    }
}

final class BarsNSView: NSView {
    var barWidth: CGFloat = 3.5
    var levels: (@MainActor () -> [Float])?
    var playing = false { didSet { if playing != oldValue { updateLink() } } }

    private let bars = (0..<4).map { _ in CALayer() }
    private var link: CADisplayLink?
    private var shown: [CGFloat] = [0, 0, 0, 0]

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for bar in bars { layer?.addSublayer(bar) }
    }
    required init?(coder: NSCoder) { fatalError() }

    func setColor(_ color: NSColor) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for bar in bars { bar.backgroundColor = color.cgColor }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateLink()
    }

    override func layout() {
        super.layout()
        draw(levels: shown)
    }

    /// The display link only runs while music plays and the bars are on screen.
    private func updateLink() {
        let run = playing && window != nil
        if run, link == nil {
            let l = displayLink(target: self, selector: #selector(tick))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            l.add(to: .main, forMode: .common)
            link = l
        } else if !run, let l = link {
            l.invalidate()
            link = nil
            shown = [0, 0, 0, 0]
            draw(levels: shown)
        }
    }

    @objc private func tick() {
        let l = levels?() ?? []
        // Middle bars first so the shape peaks in the centre.
        let order = [1, 0, 2, 3]
        shown = order.map { $0 < l.count ? CGFloat(l[$0]) : 0 }
        draw(levels: shown)
    }

    private func draw(levels: [CGFloat]) {
        let h = bounds.height
        let gap = barWidth * 0.75
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            let barH = max(barWidth, h * (0.18 + 0.82 * levels[i]))
            bar.frame = CGRect(x: CGFloat(i) * (barWidth + gap), y: (h - barH) / 2, width: barWidth, height: barH)
            bar.cornerRadius = barWidth / 2
        }
        CATransaction.commit()
    }
}
