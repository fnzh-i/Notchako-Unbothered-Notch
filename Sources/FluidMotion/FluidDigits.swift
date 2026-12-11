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

    public init(_ text: String, direction: FluidDirection = .up, enterOnMount: Bool = false) {
        self.text = text
        self.direction = direction
        self.enterOnMount = enterOnMount
    }

    public var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.slots(text), id: \.id) { slot in
                FluidTextTransition(slot.character, direction: direction, enterOnMount: enterOnMount)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
    }

    /// One slot per character, numbered from the right-hand end.
    static func slots(_ text: String) -> [(id: Int, character: String)] {
        let chars = Array(text)
        return chars.enumerated().map { (id: chars.count - 1 - $0.offset, character: String($0.element)) }
    }
}
