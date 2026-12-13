import CoreGraphics
import SwiftUI

/// Four short, thick, softly rounded corner brackets framing the face, like a
/// viewfinder. With the chunky 6-unit stroke and round caps they stay bold and
/// friendly at notch size instead of reading as thin scanner lines. They never
/// morph; the view fades and scales them outward (retract) when the sunglasses
/// take over.
struct MascotBracketsShape: Shape {
    static let svg = [
        "M17 7 H13 Q7 7 7 13 V17",       // top left
        "M47 7 H51 Q57 7 57 13 V17",     // top right
        "M57 47 V51 Q57 57 51 57 H47",   // bottom right
        "M17 57 H13 Q7 57 7 51 V47",     // bottom left
    ]
    private static let unitPath: Path = svg.reduce(into: Path()) { $0.addPath(MascotGeometry.path($1)) }

    func path(in rect: CGRect) -> Path { Self.unitPath.applying(MascotGeometry.transform(into: rect)) }
}
