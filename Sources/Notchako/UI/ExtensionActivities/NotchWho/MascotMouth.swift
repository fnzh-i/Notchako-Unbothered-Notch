import CoreGraphics
import SwiftUI

/// The mouth as a morphable stroke. `closed` adds the straight closing edge so the
/// same geometry can also be filled (the recognized grin); the view fades that fill
/// layer in and out instead of swapping shapes.
struct MascotMouthShape: Shape {
    var stroke: StrokePoints
    var closed = false

    var animatableData: StrokePoints {
        get { stroke }
        set { stroke = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = stroke.path
        if closed { path.closeSubpath() }
        return path.applying(MascotGeometry.transform(into: rect))
    }
}

enum MascotMouth {
    /// Mouth stroke per expression, and whether it is drawn filled.
    static func shape(for expression: MascotExpression) -> (stroke: StrokePoints, filled: Bool) {
        switch expression {
        case .searching: (StrokePoints(svg: "M27 43 Q32 47 37 43"), false)
        case .attentive: (StrokePoints(svg: "M26 43 Q32 48 38 43"), false)
        case .thinking: (StrokePoints(svg: "M29 43 H35"), false)
        case .recognized: (StrokePoints(svg: "M24 41 Q32 53 40 41"), true)
        case .confused: (StrokePoints(svg: "M26 45 Q32 39 38 45"), false)
        case .sleepy: (StrokePoints(svg: "M29 43 Q32 46 35 43"), false)
        case .winking: (StrokePoints(svg: "M24 41 Q32 50 40 41"), false)
        case .cool: (StrokePoints(svg: "M23 47 Q35 56 44 44"), false)       // smirk
        case .squint: (StrokePoints(svg: "M28 44 H36"), false)
        case .neutral, .hidden: (StrokePoints(svg: "M27 44 H37"), false)
        }
    }
}
