import CoreGraphics
import SwiftUI

/// Solid one-piece sunglasses for the `cool` (welcome) expression. Filled, not
/// stroked; they replace both the eyes and the scanning brackets.
struct MascotSunglassesShape: Shape {
    static let svg = "M6 19 Q6 15 12 15 H52 Q58 15 58 19 V27 Q58 37 48 37 H43 Q35 37 34 28 H30 Q29 37 21 37 H16 Q6 37 6 27 Z"
    private static let unitPath = MascotGeometry.path(svg)

    func path(in rect: CGRect) -> Path { Self.unitPath.applying(MascotGeometry.transform(into: rect)) }
}

/// Small four-point sparkle, upper right, shown after a successful welcome.
struct MascotSparkleShape: Shape {
    static let center = CGPoint(x: 56, y: 8)
    static let radius: CGFloat = 6
    private static let unitPath: Path = {
        let c = center, r = radius
        var path = Path()
        path.move(to: CGPoint(x: c.x, y: c.y - r))
        path.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: c)
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: c)
        path.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: c)
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: c)
        path.closeSubpath()
        return path
    }()

    func path(in rect: CGRect) -> Path { Self.unitPath.applying(MascotGeometry.transform(into: rect)) }

    /// Anchor for scale animations, in the view's unit space.
    static var anchor: UnitPoint { UnitPoint(x: center.x / MascotGeometry.canvas, y: center.y / MascotGeometry.canvas) }
}
