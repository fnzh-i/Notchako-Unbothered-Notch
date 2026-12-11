import Foundation

/// One visual slot in a rolling number.
public enum CounterSlot: Equatable, Sendable {
    /// `current` rolls out upward while `next` rolls in from below, by `fraction` (0..<1).
    case digit(place: Int, current: String, next: String, fraction: Double)
    case separator(String, visibility: Double)
    case sign(visibility: Double)
}

/// Pure odometer math. Every digit is derived from ONE continuous value, so
/// carries are always correct (098 → 099 → 100) and no reel ever shows a
/// misleading number.
public enum ReelMath {
    /// Reel position for a decimal place (0 = least significant unit).
    /// Higher places only move while every lower place is rolling 9 → 0,
    /// exactly like a mechanical odometer.
    public static func reel(_ magnitude: Double, place: Int) -> (digit: Int, fraction: Double) {
        let v = max(0, magnitude)
        let p = pow(10.0, Double(place))
        let whole = floor(v / p)
        let digit = Int(whole.truncatingRemainder(dividingBy: 10))
        let remainder = v - whole * p
        let raw = place == 0 ? remainder : max(0, remainder - (p - 1))
        return (digit, min(max(raw, 0), 0.999_999))
    }

    /// Number of digit columns needed for a value in scaled units.
    public static func columns(_ units: Double, precision: Int) -> Int {
        let whole = floor(abs(units))
        let digits = whole < 1 ? 1 : String(Int(whole)).count
        return max(digits, precision + 1)
    }

    public static func slots(units: Double, target: Double, precision: Int, grouping: Bool,
                             decimalSeparator: String = ".", groupingSeparator: String = ",") -> [CounterSlot] {
        let magnitude = abs(units)
        let whole = floor(magnitude)
        // Reserve room for the bigger of "where we are" and "where we're going".
        let count = max(columns(abs(target), precision: precision),
                        columns(ceil(magnitude), precision: precision))
        var out: [CounterSlot] = []
        if target < 0 || units < 0 {
            out.append(.sign(visibility: units < 0 ? 1 : 0))
        }
        for place in stride(from: count - 1, through: 0, by: -1) {
            let (digit, fraction) = reel(magnitude, place: place)
            let leading = place > precision && whole < pow(10.0, Double(place))
            let current = (digit == 0 && leading) ? "" : String(digit)
            out.append(.digit(place: place, current: current, next: String((digit + 1) % 10), fraction: fraction))
            if place == precision && precision > 0 {
                out.append(.separator(decimalSeparator, visibility: 1))
            }
            if grouping && place > precision && (place - precision) % 3 == 0 {
                out.append(.separator(groupingSeparator, visibility: leading ? fraction : 1))
            }
        }
        return out
    }

    /// The exact text a settled counter shows. Used for accessibility and tests.
    public static func formatted(units: Double, precision: Int, grouping: Bool,
                                 decimalSeparator: String = ".", groupingSeparator: String = ",") -> String {
        slots(units: units, target: units, precision: precision, grouping: grouping,
              decimalSeparator: decimalSeparator, groupingSeparator: groupingSeparator)
            .map { slot -> String in
                switch slot {
                case .sign(let v): v > 0 ? "−" : ""
                case .separator(let s, let v): v > 0 ? s : ""
                case .digit(_, let current, _, _): current
                }
            }
            .joined()
    }
}
