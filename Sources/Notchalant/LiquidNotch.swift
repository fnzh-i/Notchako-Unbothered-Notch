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
        // Apple's continuous corners reach ~1.53× the radius along each edge.
        let r = min(cornerRadius, (h - e) / ContinuousCorner.extent, w / 4)
        let L = r * ContinuousCorner.extent
        let d = min(bridgeDepth, h * 0.15)   // shallower on small shapes
        let bw = min(bridgeWidth, w - 2 * r * ContinuousCorner.extent)

        var p = Path()
        // Top edge, with small inward "ears" that blend into the screen bezel.
        p.move(to: CGPoint(x: left - e, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: left, y: e), control: CGPoint(x: left, y: rect.minY))
        // Left lens.
        p.addLine(to: CGPoint(x: left, y: h - L))
        ContinuousCorner.addBottomLeft(to: &p, corner: CGPoint(x: left, y: h), radius: r)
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
        p.addLine(to: CGPoint(x: right - L, y: h))
        // Right lens.
        ContinuousCorner.addBottomRight(to: &p, corner: CGPoint(x: right, y: h), radius: r)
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

/// Apple's "continuous" (squircle-style) rounded corner, the same curve as
/// `RoundedRectangle(style: .continuous)`. The curvature eases in gradually
/// instead of jumping from straight to round, which is what makes Apple's
/// corners feel soft. Copied once from SwiftUI's own shape, then reused.
enum ContinuousCorner {
    private struct Segment { var c1: CGPoint; var c2: CGPoint; var to: CGPoint }

    /// Bottom-right corner for radius 1, as offsets from the corner point,
    /// running from the bottom edge up to the right edge.
    private static let unit: (start: CGPoint, segments: [Segment]) = {
        let size: CGFloat = 1000, radius: CGFloat = 100
        let path = RoundedRectangle(cornerRadius: radius, style: .continuous)
            .path(in: CGRect(x: 0, y: 0, width: size, height: size))
        func near(_ p: CGPoint) -> Bool { p.x > size - radius * 2 && p.y > size - radius * 2 }
        func unitPoint(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - size) / radius, y: (p.y - size) / radius) }

        var current = CGPoint.zero
        var start: CGPoint?
        var segments: [Segment] = []
        path.forEach { element in
            switch element {
            case .move(let to):
                current = to
            case .line(let to):
                current = to
            case .quadCurve(let to, let c):
                if near(to) && near(current) {
                    if start == nil { start = current }
                    let c1 = CGPoint(x: current.x + 2 / 3 * (c.x - current.x), y: current.y + 2 / 3 * (c.y - current.y))
                    let c2 = CGPoint(x: to.x + 2 / 3 * (c.x - to.x), y: to.y + 2 / 3 * (c.y - to.y))
                    segments.append(Segment(c1: c1, c2: c2, to: to))
                }
                current = to
            case .curve(let to, let c1, let c2):
                if near(to) && near(current) {
                    if start == nil { start = current }
                    segments.append(Segment(c1: c1, c2: c2, to: to))
                }
                current = to
            case .closeSubpath:
                break
            }
        }
        guard var first = start, !segments.isEmpty else {
            // Fallback: a plain quarter circle.
            return (CGPoint(x: -1, y: 0), [Segment(c1: CGPoint(x: -0.45, y: 0), c2: CGPoint(x: 0, y: -0.45),
                                                   to: CGPoint(x: 0, y: -1))])
        }
        // Make sure it runs bottom edge → right edge.
        if abs(first.y - size) > 0.5 {
            var points = [first] + segments.map(\.to)
            points.reverse()
            let reversed = segments.reversed().enumerated().map { i, s in
                Segment(c1: s.c2, c2: s.c1, to: points[i + 1])
            }
            first = points[0]
            segments = reversed
        }
        return (unitPoint(first), segments.map {
            Segment(c1: unitPoint($0.c1), c2: unitPoint($0.c2), to: unitPoint($0.to))
        })
    }()

    /// How far along each edge the corner curve reaches, in radii (~1.53).
    static var extent: CGFloat { max(-unit.start.x, 1) }

    /// From the bottom edge to the right edge. Call after a line to (corner.x - extent·r, corner.y).
    static func addBottomRight(to path: inout Path, corner: CGPoint, radius r: CGFloat) {
        for s in unit.segments {
            path.addCurve(to: point(corner, s.to, r), control1: point(corner, s.c1, r), control2: point(corner, s.c2, r))
        }
    }

    /// From the left edge down to the bottom edge (mirror of the right corner).
    /// Call after a line to (corner.x, corner.y - extent·r).
    static func addBottomLeft(to path: inout Path, corner: CGPoint, radius r: CGFloat) {
        // Mirror horizontally and walk it backwards.
        let pts = [unit.start] + unit.segments.map(\.to)
        for (i, s) in unit.segments.enumerated().reversed() {
            let to = pts[i]
            path.addCurve(to: mirrored(corner, to, r),
                          control1: mirrored(corner, s.c2, r), control2: mirrored(corner, s.c1, r))
        }
    }

    private static func point(_ c: CGPoint, _ u: CGPoint, _ r: CGFloat) -> CGPoint {
        CGPoint(x: c.x + u.x * r, y: c.y + u.y * r)
    }
    private static func mirrored(_ c: CGPoint, _ u: CGPoint, _ r: CGFloat) -> CGPoint {
        CGPoint(x: c.x - u.x * r, y: c.y + u.y * r)
    }
}
