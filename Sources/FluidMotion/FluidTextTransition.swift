import SwiftUI

/// Animated text replacement ("Loading" → "Ready"): the old text rises out
/// through the top fade while the new text rises in from below. They're
/// spaced a full line apart, so they never overlap into an unreadable blur.
public struct FluidTextTransition: View {
    private let text: String
    private let direction: FluidDirection
    private let enterOnMount: Bool

    @Environment(\.fluidMotion) private var config
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: String?
    @State private var animating = false
    @State private var generation = 0

    public init(_ text: String, direction: FluidDirection = .up, enterOnMount: Bool = false) {
        self.text = text
        self.direction = direction
        self.enterOnMount = enterOnMount
    }

    private var skipMotion: Bool { reduceMotion && config.playback.respectReducedMotion }
    private var seconds: Double { config.text.replacementDurationMs / 1000 }

    public var body: some View {
        // The hidden copy holds the layout, so surrounding views stay put.
        Text(verbatim: text).hidden()
            .overlay {
                ZStack {
                    if let shown {
                        Text(verbatim: shown)
                            .id(shown)
                            .transition(VerticalRoll(distance: config.text.offsetPercent / 100,
                                                     up: direction == .up))
                    }
                }
            }
            .modifier(SoftEdgeMask(active: animating && config.mask.enabled,
                                   topFade: config.mask.topFade, bottomFade: config.mask.bottomFade,
                                   removeWhenInactive: false))
            .fluidTypography(config.typography)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: text))
            .onAppear {
                if enterOnMount && !skipMotion { roll(to: text, delay: config.entrance.initialDelayMs / 1000) }
                else { shown = text }
            }
            .onChange(of: text) { _, new in
                if skipMotion { shown = new } else { roll(to: new, delay: 0) }
            }
            .task(id: generation) {
                // Turn the mask off once the motion has settled.
                guard animating else { return }
                try? await Task.sleep(for: .seconds(seconds + config.entrance.initialDelayMs / 1000 + 0.05))
                if !Task.isCancelled { animating = false }
            }
    }

    private func roll(to new: String, delay: Double) {
        animating = true
        generation += 1
        withAnimation(config.text.easing.animation(duration: seconds).delay(delay)) { shown = new }
    }
}

/// Insertion comes from below, removal leaves upward (or the reverse for `.down`).
struct VerticalRoll: Transition {
    let distance: Double
    let up: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        // phase.value: -1 = about to appear, 0 = in place, 1 = disappeared
        let shift = phase.value * (up ? -1 : 1) * distance
        return content
            .visualEffect { c, g in c.offset(y: shift * g.size.height) }
            .opacity(phase.isIdentity ? 1 : 0)
    }
}
