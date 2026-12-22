import SwiftUI

/// Text where each character rolls on its own, so only what changed moves.
/// Made for clocks and timers: going from 4:03:12 to 4:03:13 rolls just the
/// last digit, and 4:59 to 5:00 rolls the three digits that changed.
///
/// Characters are matched from the right, so when the text gets longer
/// (9:59 → 10:00) the minutes stay in place and the new digit grows in on the left.
public struct FluidDigits: View {
    private let text: String
    private let direction: FluidDirection
    private let enterOnMount: Bool
    private let rollOnMount: Bool
    @Environment(\.fluidMotion) private var config

    public init(_ text: String, direction: FluidDirection = .up, enterOnMount: Bool = false,
                rollOnMount: Bool = false) {
        self.text = text
        self.direction = direction
        self.enterOnMount = enterOnMount
        self.rollOnMount = rollOnMount
    }

    public var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.slots(text), id: \.id) { slot in
                if rollOnMount, let digit = Self.reelDigit(slot.character) {
                    // Each digit owns its own one-column reel. This preserves
                    // leading zeros, clock colons, symbols and tabular widths.
                    // Only the interpolating digits redraw; punctuation stays still.
                    RollingCounter(value: Double(digit), grouping: false,
                                   trigger: enterOnMount ? .mount : .change)
                        .fluidMotion(reelConfig)
                } else if rollOnMount {
                    Text(verbatim: slot.character)
                } else {
                    FluidTextTransition(slot.character, direction: direction, enterOnMount: enterOnMount)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
    }

    private var reelConfig: FluidMotionConfig {
        var value = config
        value.numbers.startValue = direction == .up ? 0 : 9
        return value
    }

    /// Localized non-ASCII glyphs and punctuation retain their original form.
    static func reelDigit(_ character: String) -> Int? {
        guard character.utf8.count == 1, let byte = character.utf8.first,
              (48...57).contains(byte) else { return nil }
        return Int(byte - 48)
    }

    /// One slot per character, numbered from the right-hand end.
    static func slots(_ text: String) -> [(id: Int, character: String)] {
        let chars = Array(text)
        return chars.enumerated().map { (id: chars.count - 1 - $0.offset, character: String($0.element)) }
    }
}
