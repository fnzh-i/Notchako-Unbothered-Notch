import SwiftUI

/// Odometer-style number. Integers, decimals (`precision`), percentages
/// (`suffix: "%"`), currency (`prefix: "$"`), units (`suffix: " GB"`), negatives.
/// Pass `nil` for missing / loading / failed data: a placeholder is shown and
/// no number is ever invented.
public struct RollingCounter: View {
    private let value: Double?
    private let precision: Int
    private let prefix: String
    private let suffix: String
    private let grouping: Bool
    private let trigger: FluidTrigger
    private let replayToken: Int
    private let placeholder: String

    @Environment(\.fluidMotion) private var config
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @State private var units: Double?
    @State private var hasEntered = false
    @State private var entranceGeneration = 0

    public init(value: Double?, precision: Int = 0, prefix: String = "", suffix: String = "",
                grouping: Bool = true, trigger: FluidTrigger = .mount, replayToken: Int = 0,
                placeholder: String = "—") {
        self.value = value
        self.precision = max(0, precision)
        self.prefix = prefix
        self.suffix = suffix
        self.grouping = grouping
        self.trigger = trigger
        self.replayToken = replayToken
        self.placeholder = placeholder
    }

    // Work in scaled integer units (35.96 → 3596) to avoid float artifacts.
    private var scale: Double { pow(10, Double(precision)) }
    private var targetUnits: Double? { value.map { ($0 * scale).rounded() } }
    private var startUnits: Double { (config.numbers.startValue * scale).rounded() }
    private var skipMotion: Bool { reduceMotion && config.playback.respectReducedMotion }
    private var waitsForEntrance: Bool {
        !hasEntered && !skipMotion && (trigger == .mount || trigger == .viewport)
    }

    public var body: some View {
        HStack(spacing: 0) {
            if !prefix.isEmpty { Text(verbatim: prefix) }
            if let target = targetUnits {
                RollingCounterFrame(
                    units: units ?? (waitsForEntrance ? startUnits : target),
                    target: target, precision: precision, grouping: grouping,
                    mask: config.mask, locale: locale)
            } else {
                Text(verbatim: placeholder)
            }
            if !suffix.isEmpty { Text(verbatim: suffix) }
        }
        .monospacedDigit()
        .fluidTypography(config.typography)
        // Screen readers get the real value once, never the rolling frames.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibleText))
        .onAppear {
            if trigger == .mount { enter() }
            else if trigger != .viewport, units == nil { units = targetUnits }
        }
        .onScrollVisibilityChange(threshold: config.viewport.threshold) { visible in
            if trigger == .viewport, visible, !hasEntered || !config.viewport.once { enter() }
        }
        .onChange(of: targetUnits) { _, new in update(to: new) }
        .onChange(of: replayToken) { enter() }
        .onChange(of: skipMotion) { _, nowSkipping in
            if nowSkipping { settle(to: targetUnits) }
        }
        .onDisappear { entranceGeneration &+= 1 }
    }

    private var accessibleText: String {
        guard let t = targetUnits else { return placeholder }
        return prefix + ReelMath.formatted(units: t, precision: precision, grouping: grouping,
                                           decimalSeparator: locale.decimalSeparator ?? ".",
                                           groupingSeparator: locale.groupingSeparator ?? ",") + suffix
    }

    private func entranceSeconds(_ target: Double) -> Double {
        let n = config.numbers
        if precision > 0 { return n.decimalDurationMs / 1000 }
        return (abs(target - startUnits) <= 100 ? n.smallValueDurationMs : n.standardDurationMs) / 1000
    }

    private func enter() {
        guard let target = targetUnits else { return }   // wait for real data
        hasEntered = true
        entranceGeneration &+= 1
        let generation = entranceGeneration
        var reset = Transaction()
        reset.disablesAnimations = true
        if skipMotion || target == startUnits {
            withTransaction(reset) { units = target }
            return
        }
        withTransaction(reset) { units = startUnits }
        let animation = config.numbers.easing.animation(duration: entranceSeconds(target))
            .delay(config.entrance.initialDelayMs / 1000)
        // Next run-loop turn, so the reset to the start value is drawn first.
        DispatchQueue.main.async {
            guard entranceGeneration == generation else { return }
            withAnimation(animation) { units = target }
        }
    }

    private func settle(to value: Double?) {
        entranceGeneration &+= 1
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) { units = value }
    }

    private func update(to new: Double?) {
        guard let new else { settle(to: nil); return } // unavailable → real placeholder
        entranceGeneration &+= 1
        if waitsForEntrance {
            if trigger == .mount { enter() }          // data arrived after mount
            return
        }
        if skipMotion || units == nil {
            settle(to: new)
        } else {
            // Starts from the current on-screen value, even mid-animation.
            withAnimation(config.numbers.easing.animation(duration: config.numbers.updateDurationMs / 1000)) {
                units = new
            }
        }
    }
}

/// One frame of a rolling counter. SwiftUI interpolates `units` over time and
/// every digit is derived from that single value. Public so previews and
/// snapshot tests can freeze any moment of the animation.
public struct RollingCounterFrame: View, Animatable {
    public var units: Double
    private let target: Double
    private let precision: Int
    private let grouping: Bool
    private let mask: FluidMotionConfig.Mask
    private let decimalSeparator: String
    private let groupingSeparator: String

    public var animatableData: Double {
        get { units }
        set { units = newValue }
    }

    public init(units: Double, target: Double, precision: Int, grouping: Bool = true,
                mask: FluidMotionConfig.Mask = .init(), locale: Locale = .current) {
        self.units = units
        self.target = target
        self.precision = precision
        self.grouping = grouping
        self.mask = mask
        self.decimalSeparator = locale.decimalSeparator ?? "."
        self.groupingSeparator = locale.groupingSeparator ?? ","
    }

    public var body: some View {
        let settled = units == target
        let slots = ReelMath.slots(units: units, target: target, precision: precision, grouping: grouping,
                                   decimalSeparator: decimalSeparator, groupingSeparator: groupingSeparator)
        HStack(spacing: 0) {
            ForEach(Array(slots.enumerated()), id: \.offset) { _, slot in
                switch slot {
                case .sign(let v):
                    Text(verbatim: "−").opacity(v)
                case .separator(let s, let v):
                    Text(verbatim: s).opacity(v)
                case .digit(_, let current, let next, let fraction):
                    DigitReel(current: current, next: next, fraction: settled ? 0 : fraction)
                }
            }
        }
        .modifier(SoftEdgeMask(active: !settled && mask.enabled,
                               topFade: mask.topFade, bottomFade: mask.bottomFade,
                               removeWhenInactive: mask.removeAfterSettle,
                               // Tight window: digits (no descenders) sit inside the
                               // opaque core, while in-flight glyphs fade strongly.
                               overscan: 0.08))
    }
}

/// A bounded reel: only two glyphs ever exist per column, however far the value travels.
private struct DigitReel: View {
    let current: String
    let next: String
    let fraction: Double

    var body: some View {
        // A hidden tabular "0" reserves a fixed slot, so widths never jitter.
        Text(verbatim: "0").hidden().overlay {
            if fraction == 0 {
                Text(verbatim: current)
            } else {
                let f = fraction
                ZStack {
                    Text(verbatim: current).visualEffect { c, g in c.offset(y: -f * g.size.height) }
                    Text(verbatim: next).visualEffect { c, g in c.offset(y: (1 - f) * g.size.height) }
                }
            }
        }
    }
}

/// Convenience wrappers matching the spec's names.
public struct FluidNumber: View {
    private let counter: RollingCounter
    public init(_ value: Double?, precision: Int = 0, prefix: String = "", suffix: String = "",
                trigger: FluidTrigger = .mount) {
        counter = RollingCounter(value: value, precision: precision, prefix: prefix, suffix: suffix, trigger: trigger)
    }
    public var body: some View { counter }
}

public struct FluidPercentage: View {
    private let counter: RollingCounter
    public init(_ value: Double?, precision: Int = 0, trigger: FluidTrigger = .mount) {
        counter = RollingCounter(value: value, precision: precision, suffix: "%", trigger: trigger)
    }
    public var body: some View { counter }
}
