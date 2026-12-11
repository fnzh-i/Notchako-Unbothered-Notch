import SwiftUI

// MARK: - Public option types

public enum FluidTextMode: Sendable { case character, word, line, block }
public enum FluidTrigger: Sendable, Equatable { case mount, viewport, change, manual }
public enum FluidTypographyPreset: Sendable { case inherit, roundedHeavy }
public enum FluidDirection: Sendable { case up, down }

// MARK: - Easing

public enum FluidEasing: Sendable, Hashable {
    case easeOutCubic, easeOutQuart, easeOutQuint

    /// Clamped ease-out curve. Never exceeds 1, so nothing overshoots.
    public func callAsFunction(_ t: Double) -> Double {
        let c = min(max(t, 0), 1)
        switch self {
        case .easeOutCubic: return 1 - pow(1 - c, 3)
        case .easeOutQuart: return 1 - pow(1 - c, 4)
        case .easeOutQuint: return 1 - pow(1 - c, 5)
        }
    }

    /// A SwiftUI animation that follows this exact curve (not a bezier guess).
    public func animation(duration: Double) -> Animation {
        Animation(FluidCurve(duration: duration, easing: self))
    }
}

/// Time-based (not frame-based) curve: 1.8 s stays 1.8 s at 60, 120 or any Hz.
/// When interrupted, SwiftUI blends it with the new animation, so values
/// continue from where they visually are instead of snapping.
struct FluidCurve: CustomAnimation {
    let duration: Double
    let easing: FluidEasing

    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        guard time < duration else { return nil }
        return value.scaled(by: easing(time / duration))
    }
}

// MARK: - Central configuration

public struct FluidMotionConfig: Sendable {
    public struct TextTiming: Sendable {
        public var durationMs: Double = 800
        public var headingDurationMs: Double = 1000
        public var replacementDurationMs: Double = 500
        public var characterStaggerMs: Double = 25
        public var wordStaggerMs: Double = 75
        public var lineStaggerMs: Double = 100
        public var offsetPercent: Double = 110
        public var easing: FluidEasing = .easeOutQuart
        public var maxTotalStaggerMs: Double = 600
        public init() {}
    }

    public struct Numbers: Sendable {
        public var startValue: Double = 0
        public var smallValueDurationMs: Double = 1400
        public var standardDurationMs: Double = 1800
        public var decimalDurationMs: Double = 1600
        public var updateDurationMs: Double = 650
        public var rowStaggerMs: Double = 70
        public var easing: FluidEasing = .easeOutQuart
        public init() {}
    }

    public struct Mask: Sendable {
        public var enabled = true
        public var topFade: Double = 0.18
        public var bottomFade: Double = 0.18
        public var removeAfterSettle = true
        public init() {}
    }

    public struct Entrance: Sendable {
        public var initialDelayMs: Double = 150
        public var direction: FluidDirection = .up
        public init() {}
    }

    public struct Viewport: Sendable {
        public var threshold: Double = 0.15
        public var once = true
        public init() {}
    }

    public struct Playback: Sendable {
        public var respectReducedMotion = true
        public init() {}
    }

    public var typography: FluidTypographyPreset = .inherit
    public var text = TextTiming()
    public var numbers = Numbers()
    public var mask = Mask()
    public var entrance = Entrance()
    public var viewport = Viewport()
    public var playback = Playback()

    public init() {}
    public static let standard = FluidMotionConfig()
}

extension EnvironmentValues {
    @Entry public var fluidMotion: FluidMotionConfig = .standard
}

public extension View {
    /// Applies a motion configuration to every Fluid component below this view.
    func fluidMotion(_ config: FluidMotionConfig) -> some View {
        environment(\.fluidMotion, config)
    }

    /// `.inherit` leaves typography untouched. `.roundedHeavy` uses the
    /// system's own SF Pro Rounded at Heavy weight (licensed on Apple platforms;
    /// no font files are bundled).
    @ViewBuilder
    func fluidTypography(_ preset: FluidTypographyPreset) -> some View {
        switch preset {
        case .inherit: self
        case .roundedHeavy: self.fontDesign(.rounded).fontWeight(.heavy)
        }
    }
}
