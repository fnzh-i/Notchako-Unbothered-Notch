import SwiftUI

/// Extra "jelly" motion that runs on its own timing, on top of the main spring.
struct LiquidWobble: Equatable {
    /// + = pulled down and narrow (stretch), − = squashed and wide.
    var stretch: Double = 0
    /// How much of the shades' nose-bridge arch shows (0 = straight edge).
    /// It only appears mid-motion and flattens out as the notch settles.
    var bridge: Double = 0
}

/// The notch shaped like the shades in the Notchalant logo: a flat top that
/// flows out of the screen edge, big rounded "lens" corners, and a smooth
/// nose-bridge arch in the middle of the bottom edge.
/// Every measurement is animatable, so the shape morphs smoothly between states.
struct ShadesShape: Shape {
    var bodyWidth: CGFloat
    var bodyHeight: CGFloat
    var cornerRadius: CGFloat
    var ear: CGFloat
    var bridgeWidth: CGFloat
    var bridgeDepth: CGFloat

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>,
                                       AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>>> {
        get {
            AnimatablePair(AnimatablePair(bodyWidth, bodyHeight),
                           AnimatablePair(AnimatablePair(cornerRadius, ear), AnimatablePair(bridgeWidth, bridgeDepth)))
        }
        set {
            bodyWidth = newValue.first.first
            bodyHeight = newValue.first.second
            cornerRadius = newValue.second.first.first
            ear = newValue.second.first.second
            bridgeWidth = newValue.second.second.first
            bridgeDepth = newValue.second.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let w = bodyWidth, h = bodyHeight
        let left = cx - w / 2, right = cx + w / 2
        let e = min(ear, h / 2)
        let r = min(cornerRadius, h - e, w / 4)
        let d = min(bridgeDepth, h * 0.15)   // shallower on small shapes
        let bw = min(bridgeWidth, w - 2 * r)

        var p = Path()
        // Top edge, with small inward "ears" that blend into the screen bezel.
        p.move(to: CGPoint(x: left - e, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: left, y: e), control: CGPoint(x: left, y: rect.minY))
        // Left lens.
        p.addLine(to: CGPoint(x: left, y: h - r))
        p.addCurve(to: CGPoint(x: left + r, y: h),
                   control1: CGPoint(x: left, y: h - r * 0.45),
                   control2: CGPoint(x: left + r * 0.45, y: h))
        // Bottom edge with the nose bridge: S-curves up into a soft arch.
        if d > 0.5 && bw > 1 {
            let a = cx - bw / 2, b = cx + bw / 2
            p.addLine(to: CGPoint(x: a, y: h))
            p.addCurve(to: CGPoint(x: cx, y: h - d),
                       control1: CGPoint(x: a + bw * 0.24, y: h),
                       control2: CGPoint(x: cx - bw * 0.26, y: h - d))
            p.addCurve(to: CGPoint(x: b, y: h),
                       control1: CGPoint(x: cx + bw * 0.26, y: h - d),
                       control2: CGPoint(x: b - bw * 0.24, y: h))
        }
        p.addLine(to: CGPoint(x: right - r, y: h))
        // Right lens.
        p.addCurve(to: CGPoint(x: right, y: h - r),
                   control1: CGPoint(x: right - r * 0.45, y: h),
                   control2: CGPoint(x: right, y: h - r * 0.45))
        p.addLine(to: CGPoint(x: right, y: e))
        p.addQuadCurve(to: CGPoint(x: right + e, y: rect.minY), control: CGPoint(x: right, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

/// The shades shape plus a gentle squash-and-stretch wobble.
struct LiquidNotch: View {
    var width: CGFloat
    var height: CGFloat
    var cornerRadius: CGFloat
    var ear: CGFloat
    var bridgeWidth: CGFloat
    var bridgeDepth: CGFloat
    var wobble = LiquidWobble()

    var body: some View {
        let s = wobble.stretch
        ShadesShape(bodyWidth: max(width * (1 - 0.04 * s), 12),
                    bodyHeight: max(height * (1 + 0.03 * s), 10),
                    cornerRadius: cornerRadius,
                    ear: ear,
                    bridgeWidth: bridgeWidth,
                    bridgeDepth: max(bridgeDepth * wobble.bridge, 0))
            .fill(.black)
            .allowsHitTesting(false)
    }
}
