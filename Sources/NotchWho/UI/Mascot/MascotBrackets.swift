import CoreGraphics
import SwiftUI

/// Two soft side arcs framing the face, "( )". Deliberately NOT four square corner
/// brackets: corners plus dash eyes would read as Apple's Face ID glyph, and NotchWho
/// must never look like Face ID. They never morph; the view fades and scales them
/// outward (retract) when the sunglasses take over.
struct MascotBracketsShape: Shape {
    static let svg = [
        "M15 12 Q-1 32 15 52",
        "M49 12 Q65 32 49 52",
    ]
    private static let unitPath: Path = svg.reduce(into: Path()) { $0.addPath(MascotGeometry.path($1)) }

    func path(in rect: CGRect) -> Path { Self.unitPath.applying(MascotGeometry.transform(into: rect)) }
}
