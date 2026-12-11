import SwiftUI
import Testing
@testable import Notchalant

@Suite struct CornerTests {
    /// The notch's bottom corners must be the same curve as Apple's own
    /// continuous rounded rectangle.
    @Test func notchCornersMatchApplesContinuousCurve() {
        let w: CGFloat = 400, h: CGFloat = 200, r: CGFloat = 40
        let notch = ShadesShape(bodyWidth: w, bodyHeight: h, cornerRadius: r, ear: 0,
                                bridgeWidth: 0, bridgeDepth: 0)
            .path(in: CGRect(x: 0, y: 0, width: w, height: h))
        // Reference: Apple's shape with round bottom corners only.
        let apple = UnevenRoundedRectangle(bottomLeadingRadius: r, bottomTrailingRadius: r, style: .continuous)
            .path(in: CGRect(x: 0, y: 0, width: w, height: h))
        var mismatches = 0
        // Sample both bottom corners on a fine grid, skipping points right on the curve.
        for corner in [CGPoint(x: 0, y: h), CGPoint(x: w, y: h)] {
            for i in 0...80 {
                for j in 0...80 {
                    let dx = CGFloat(i) - 40, dy = -CGFloat(j)
                    let p = CGPoint(x: corner.x + (corner.x == 0 ? abs(dx) : -abs(dx)) * 1.6, y: corner.y + dy * 1.6)
                    let a = apple.contains(p), b = notch.contains(p)
                    if a != b {
                        // Allow half a point of difference right at the edge.
                        let nearEdge = [-0.5, 0.5].contains { o in
                            apple.contains(CGPoint(x: p.x + o, y: p.y + o)) != a
                                || apple.contains(CGPoint(x: p.x - o, y: p.y + o)) != a
                        }
                        if !nearEdge { mismatches += 1 }
                    }
                }
            }
        }
        #expect(mismatches == 0)
    }

    @MainActor @Test func innerBoxesFollowTheNotchCurve() {
        let model = NotchModel(prefs: Preferences(store: UserDefaults(suiteName: "corner-\(UUID())")!))
        model.hoverBegan()
        #expect(model.concentricRadius() == model.bottomRadius - NotchModel.edgeInset)
    }
}
