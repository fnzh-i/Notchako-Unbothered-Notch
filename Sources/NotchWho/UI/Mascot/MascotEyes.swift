import CoreGraphics
import SwiftUI

/// One open stroke as two chained quadratic segments: p0 –(c1)– p1 –(c2)– p2.
/// Lines, two-segment chevrons and single quadratic curves all convert to this
/// shared shape, so any feature can morph into any other without invalid path
/// interpolation. Backed by SIMD so it is cheap `VectorArithmetic`.
struct StrokePoints: VectorArithmetic, Sendable {
    /// Lanes 0…9 hold p0, c1, p1, c2, p2 as x/y pairs; the rest stay zero.
    var storage: SIMD16<Double>

    init(storage: SIMD16<Double>) { self.storage = storage }

    init(_ p0: CGPoint, _ c1: CGPoint, _ p1: CGPoint, _ c2: CGPoint, _ p2: CGPoint) {
        storage = .zero
        for (index, point) in [p0, c1, p1, c2, p2].enumerated() {
            storage[index * 2] = point.x
            storage[index * 2 + 1] = point.y
        }
    }

    /// Accepts `M` followed by one line, two lines, or one quadratic curve.
    init(svg: String) {
        let commands = MascotGeometry.parse(svg)
        guard case .move(let p0)? = commands.first else { self.init(storage: .zero); return }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        let rest = Array(commands.dropFirst())
        if rest.count == 1, case .line(let end) = rest[0] {
            let center = mid(p0, end)
            self.init(p0, mid(p0, center), center, mid(center, end), end)
        } else if rest.count == 2, case .line(let corner) = rest[0], case .line(let end) = rest[1] {
            self.init(p0, mid(p0, corner), corner, mid(corner, end), end)
        } else if rest.count == 1, case .quad(let end, let control) = rest[0] {
            // de Casteljau split at t = 0.5 reproduces the curve exactly.
            let c1 = mid(p0, control), c2 = mid(control, end)
            self.init(p0, c1, mid(c1, c2), c2, end)
        } else {
            assertionFailure("Unsupported mascot stroke: \(svg)")
            self.init(p0, p0, p0, p0, p0)
        }
    }

    var points: [CGPoint] { (0..<5).map { CGPoint(x: storage[$0 * 2], y: storage[$0 * 2 + 1]) } }

    /// Open path in unit-canvas coordinates.
    var path: Path {
        let p = points
        var path = Path()
        path.move(to: p[0])
        path.addQuadCurve(to: p[2], control: p[1])
        path.addQuadCurve(to: p[4], control: p[3])
        return path
    }

    func offset(dx: CGFloat, dy: CGFloat) -> StrokePoints {
        var copy = self
        for index in 0..<5 { copy.storage[index * 2] += dx; copy.storage[index * 2 + 1] += dy }
        return copy
    }

    // MARK: VectorArithmetic

    static var zero: StrokePoints { StrokePoints(storage: .zero) }
    static func + (lhs: StrokePoints, rhs: StrokePoints) -> StrokePoints { StrokePoints(storage: lhs.storage + rhs.storage) }
    static func - (lhs: StrokePoints, rhs: StrokePoints) -> StrokePoints { StrokePoints(storage: lhs.storage - rhs.storage) }
    mutating func scale(by rhs: Double) { storage *= rhs }
    var magnitudeSquared: Double { (storage * storage).sum() }
}

/// Both eyes, morphing together.
struct MascotEyesShape: Shape {
    var left: StrokePoints
    var right: StrokePoints

    var animatableData: AnimatablePair<StrokePoints, StrokePoints> {
        get { AnimatablePair(left, right) }
        set { left = newValue.first; right = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        var path = left.path
        path.addPath(right.path)
        return path.applying(MascotGeometry.transform(into: rect))
    }
}

enum MascotEyes {
    /// Eye strokes for each expression. `cool` keeps happy eyes hidden under the
    /// sunglasses; `hidden` keeps neutral geometry so it can fade in gracefully.
    static func strokes(for expression: MascotExpression) -> (left: StrokePoints, right: StrokePoints) {
        switch expression {
        // Resting eyes are round dots / short ovals, never Face ID-style long dashes.
        case .searching: pair("M22 29 V31", "M42 29 V31")
        case .attentive: pair("M22 28 V32", "M42 28 V32")        // searching, slightly larger
        case .thinking: pair("M18 29 H26", "M38 25 H46")
        case .recognized, .cool: pair("M17 32 Q22 21 27 32", "M37 32 Q42 21 47 32")
        case .confused: pair("M22 24 V32", "M38 29 L46 25")
        // Wide, shallow arcs: curvature radius stays well above half the 6-unit stroke.
        case .sleepy: pair("M17 30 Q22 32 27 30", "M37 30 Q42 32 47 30")
        case .winking: pair("M22 25 V33", "M38 25 L46 30 L38 35")
        case .squint: pair("M18 29 L26 31", "M38 31 L46 29")     // narrowed slits for poor light
        case .neutral, .hidden: pair("M22 29.5 V30.5", "M42 29.5 V30.5")
        }
    }

    private static func pair(_ left: String, _ right: String) -> (left: StrokePoints, right: StrokePoints) {
        (StrokePoints(svg: left), StrokePoints(svg: right))
    }
}
