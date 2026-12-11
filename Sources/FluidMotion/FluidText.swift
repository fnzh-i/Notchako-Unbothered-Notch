import SwiftUI

/// Marks which word a run of text belongs to (word mode).
struct FluidWordIndex: TextAttribute {
    var index: Int
}

/// Text that rises into place through a soft-edged mask: by character, word,
/// line or whole block. Uses a `TextRenderer`, so the text stays ONE real
/// `Text`: kerning, ligatures, emoji, wrapping, selection and accessibility
/// are all untouched. No views are created per character.
public struct FluidText: View {
    private let content: String
    private let mode: FluidTextMode
    private let trigger: FluidTrigger
    private let replayToken: Int
    private let isHeading: Bool
    private let previewTime: Double?

    @Environment(\.fluidMotion) private var config
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var elapsed: Double
    @State private var started = false

    /// - Parameter previewTime: freeze the animation at this many seconds (for previews/snapshots).
    public init(_ content: String, mode: FluidTextMode = .word, trigger: FluidTrigger = .mount,
                replayToken: Int = 0, heading: Bool = false, previewTime: Double? = nil) {
        self.content = content
        self.mode = mode
        self.trigger = trigger
        self.replayToken = replayToken
        self.isHeading = heading
        self.previewTime = previewTime
        // `.change` and `.manual` start fully visible; they only animate when asked.
        let startsVisible = trigger == .change || trigger == .manual
        _elapsed = State(initialValue: previewTime ?? (startsVisible ? .greatestFiniteMagnitude : 0))
    }

    public var body: some View {
        composed
            .textRenderer(renderer)
            .fluidTypography(config.typography)
            .accessibilityAddTraits(isHeading ? .isHeader : [])
            .onAppear { if trigger == .mount { play() } }
            .onScrollVisibilityChange(threshold: config.viewport.threshold) { visible in
                if trigger == .viewport, visible, !started || !config.viewport.once { play() }
            }
            .onChange(of: content) { if trigger == .change { play() } }
            .onChange(of: replayToken) { play() }
    }

    // MARK: Timing

    private var duration: Double {
        (isHeading ? config.text.headingDurationMs : config.text.durationMs) / 1000
    }
    private var staggerMs: Double {
        switch mode {
        case .character: config.text.characterStaggerMs
        case .word: config.text.wordStaggerMs
        case .line: config.text.lineStaggerMs
        case .block: 0
        }
    }
    /// Estimated element count, used only to size the overall timeline.
    private var estimatedCount: Int? {
        switch mode {
        case .character: content.count
        case .word: content.split(whereSeparator: \.isWhitespace).count
        case .line: nil               // unknown until layout → use the cap
        case .block: 1
        }
    }
    private var totalSeconds: Double {
        let cap = config.text.maxTotalStaggerMs
        let stagger = estimatedCount.map { min(staggerMs * Double(max($0 - 1, 0)), cap) } ?? cap
        return duration + stagger / 1000
    }

    private func play() {
        guard previewTime == nil else { return }
        started = true
        if reduceMotion && config.playback.respectReducedMotion {
            elapsed = .greatestFiniteMagnitude
            return
        }
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) { elapsed = 0 }
        let total = totalSeconds
        let delay = config.entrance.initialDelayMs / 1000
        DispatchQueue.main.async {
            withAnimation(.linear(duration: total).delay(delay)) { elapsed = total }
        }
    }

    // MARK: Rendering

    private var renderer: FluidRevealRenderer {
        FluidRevealRenderer(
            elapsed: elapsed, mode: mode, duration: duration,
            stagger: staggerMs / 1000, maxTotalStagger: config.text.maxTotalStaggerMs / 1000,
            offset: config.text.offsetPercent / 100,
            direction: config.entrance.direction, easing: config.text.easing,
            mask: config.mask.enabled, topFade: config.mask.topFade, bottomFade: config.mask.bottomFade)
    }

    /// In word mode each word is tagged so the renderer can stagger it.
    /// Whitespace is kept exactly as written.
    private var composed: Text {
        guard mode == .word else { return Text(verbatim: content) }
        var result = Text(verbatim: "")
        var index = 0
        var token = ""
        var tokenIsSpace: Bool?
        func flush() {
            guard !token.isEmpty else { return }
            if tokenIsSpace == true {
                result = Text("\(result)\(Text(verbatim: token))")
            } else {
                result = Text("\(result)\(Text(verbatim: token).customAttribute(FluidWordIndex(index: index)))")
                index += 1
            }
            token = ""
        }
        for ch in content {
            let space = ch.isWhitespace
            if tokenIsSpace != nil && tokenIsSpace != space { flush() }
            tokenIsSpace = space
            token.append(ch)
        }
        flush()
        return result
    }
}

struct FluidRevealRenderer: TextRenderer {
    var elapsed: Double
    var mode: FluidTextMode
    var duration: Double
    var stagger: Double
    var maxTotalStagger: Double
    var offset: Double
    var direction: FluidDirection
    var easing: FluidEasing
    var mask: Bool
    var topFade: Double
    var bottomFade: Double

    var animatableData: Double {
        get { elapsed }
        set { elapsed = newValue }
    }

    /// Room to draw glyphs that are still travelling outside the text's frame.
    var displayPadding: EdgeInsets {
        elapsed >= duration + maxTotalStagger ? EdgeInsets()
            : EdgeInsets(top: 64, leading: 8, bottom: 64, trailing: 8)
    }

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        let count = elementCount(layout)
        let s = count > 1 ? min(stagger, maxTotalStagger / Double(count - 1)) : 0
        // Finished: draw plainly. No mask, no offsets, original baseline.
        if elapsed >= Double(max(count - 1, 0)) * s + duration {
            for line in layout { ctx.draw(line) }
            return
        }

        var charIndex = 0
        var lastWord = 0
        for (lineIndex, line) in layout.enumerated() {
            let band = line.typographicBounds.rect
            var lineCtx = ctx
            if mask { applyMask(to: &lineCtx, band: band) }

            func place(_ index: Int, _ draw: (inout GraphicsContext) -> Void) {
                let p = (elapsed - Double(index) * s) / duration
                guard p > 0 else { return }               // not started: hidden below the mask
                var c = lineCtx
                let dy = (1 - easing(p)) * offset * band.height * (direction == .up ? 1 : -1)
                if dy != 0 { c.translateBy(x: 0, y: dy) }
                draw(&c)
            }

            switch mode {
            case .block:
                place(0) { $0.draw(line) }
            case .line:
                place(lineIndex) { $0.draw(line) }
            case .word:
                for run in line {
                    let i = run[FluidWordIndex.self]?.index ?? lastWord
                    lastWord = i
                    place(i) { $0.draw(run) }
                }
            case .character:
                for run in line {
                    for slice in run {
                        place(charIndex) { $0.draw(slice) }
                        charIndex += 1
                    }
                }
            }
        }
    }

    private func elementCount(_ layout: Text.Layout) -> Int {
        switch mode {
        case .block: return 1
        case .line: return layout.count
        case .word:
            var maxIndex = -1
            for line in layout { for run in line { maxIndex = max(maxIndex, run[FluidWordIndex.self]?.index ?? -1) } }
            return maxIndex + 1
        case .character:
            var n = 0
            for line in layout { for run in line { n += run.count } }
            return n
        }
    }

    /// Per-line soft alpha window; the fades sit just outside the line's glyph box.
    private func applyMask(to ctx: inout GraphicsContext, band: CGRect) {
        let pad = band.height * 0.35
        let rect = CGRect(x: band.minX - 12, y: band.minY - pad,
                          width: band.width + 24, height: band.height + pad * 2)
        let top = topFade, bottom = bottomFade
        ctx.clipToLayer { layer in
            layer.fill(Path(rect), with: .linearGradient(
                Gradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: top),
                    .init(color: .black, location: 1 - bottom),
                    .init(color: .clear, location: 1),
                ]),
                startPoint: CGPoint(x: rect.midX, y: rect.minY),
                endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
        }
    }
}

/// Convenience: a heading that uses the longer heading duration and keeps the header trait.
public struct FluidHeading: View {
    private let text: FluidText
    public init(_ content: String, mode: FluidTextMode = .word, trigger: FluidTrigger = .mount, replayToken: Int = 0) {
        text = FluidText(content, mode: mode, trigger: trigger, replayToken: replayToken, heading: true)
    }
    public var body: some View { text }
}
