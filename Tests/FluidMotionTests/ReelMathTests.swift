import Foundation
import Testing
@testable import FluidMotion

@Suite struct ReelMathTests {
    private func us(_ precision: Int) -> NumberFormatter {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .decimal
        f.minimumFractionDigits = precision
        f.maximumFractionDigits = precision
        return f
    }

    @Test(arguments: [0, 1, 2, 8, 9, 10, 99, 100, 999, 1_000, 1_195, 9_999, 10_000, 100_000, 1_000_000])
    func integersSettleExactly(_ n: Int) {
        let expected = us(0).string(from: NSNumber(value: n))!
        #expect(ReelMath.formatted(units: Double(n), precision: 0, grouping: true) == expected)
    }

    @Test(arguments: [0.00, 0.01, 1.25, 35.96, 99.99, 100.00, 128.50, 1250.00])
    func decimalsSettleExactly(_ v: Double) {
        let units = (v * 100).rounded()                // scaled integer units
        let expected = us(2).string(from: NSNumber(value: v))!
        #expect(ReelMath.formatted(units: units, precision: 2, grouping: true) == expected)
    }

    @Test func negativeValues() {
        #expect(ReelMath.formatted(units: -42, precision: 0, grouping: true) == "−42")
    }

    @Test func carryOnlyMovesHigherDigitDuringLastStep() {
        // 98 → 99: tens column must not move yet.
        #expect(ReelMath.reel(98.5, place: 1).fraction == 0)
        // 99 → 100: tens and hundreds roll together with the units.
        #expect(abs(ReelMath.reel(99.5, place: 0).fraction - 0.5) < 1e-9)
        #expect(abs(ReelMath.reel(99.5, place: 1).fraction - 0.5) < 1e-9)
        #expect(abs(ReelMath.reel(99.5, place: 2).fraction - 0.5) < 1e-9)
        #expect(ReelMath.reel(99.5, place: 1).digit == 9)
        // 998 → 999: hundreds still parked on 9.
        #expect(ReelMath.reel(998.5, place: 2) == (9, 0))
    }

    @Test func noMisleadingIntermediateNumbers() {
        // Whenever every reel is at rest, the shown text must equal the real value.
        for n in 0...1_200 {
            let shown = ReelMath.formatted(units: Double(n), precision: 0, grouping: true)
            #expect(shown == us(0).string(from: NSNumber(value: n))!)
        }
    }

    @Test func leadingSlotsStayEmpty() {
        // While rolling 9 → 10, the tens reel rolls from blank (not "0") to "1".
        let slots = ReelMath.slots(units: 9.5, target: 10, precision: 0, grouping: true)
        #expect(slots.first == .digit(place: 1, current: "", next: "1", fraction: 0.5))
    }

    @Test func layoutReservesFinalWidth() {
        // Rolling 0 → 1,195: the 4 digit columns exist from the first frame.
        let digits = ReelMath.slots(units: 0, target: 1195, precision: 0, grouping: true)
            .filter { if case .digit = $0 { true } else { false } }
        #expect(digits.count == 4)
    }

    @Test(arguments: [FluidEasing.easeOutCubic, .easeOutQuart, .easeOutQuint])
    func easingIsMonotonicAndNeverOvershoots(_ e: FluidEasing) {
        var last = -1.0
        for i in 0...1000 {
            let v = e(Double(i) / 1000)
            #expect(v >= last && v <= 1)
            last = v
        }
        #expect(e(0) == 0 && e(1) == 1 && e(2) == 1 && e(-1) == 0)
    }

    @Test func valueDependsOnlyOnElapsedTime() {
        // The curve is a pure function of time: sampling at 60 Hz or 120 Hz
        // gives the same value at the same moment.
        let e = FluidEasing.easeOutQuart
        for frame in 0...54 {
            let t60 = Double(frame) / 60, t120 = Double(frame * 2) / 120
            #expect(e(t60 / 1.8) == e(t120 / 1.8))
        }
    }
}
