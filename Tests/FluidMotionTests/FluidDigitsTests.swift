import Testing
@testable import FluidMotion

@Suite struct FluidDigitsTests {
    /// Which slots get a different character between two texts (these are the ones that roll).
    private func rolling(_ a: String, _ b: String) -> [Int] {
        let old = Dictionary(uniqueKeysWithValues: FluidDigits.slots(a).map { ($0.id, $0.character) })
        return FluidDigits.slots(b).filter { old[$0.id] != $0.character }.map(\.id).sorted()
    }

    @Test func numericEntrancePreservesLeadingZerosSymbolsAndMissingData() {
        let slots = FluidDigits.slots("09:05%")
        #expect(slots.compactMap { FluidDigits.reelDigit($0.character) } == [0, 9, 0, 5])
        for literal in [":", "%", "–", "—", "٠", "AM", "", "10"] {
            #expect(FluidDigits.reelDigit(literal) == nil)
        }
    }

    @Test func onlyTheSecondsRollWhenOnlySecondsChange() {
        #expect(rolling("4:03:12", "4:03:13") == [0])
    }

    @Test func minuteChangeRollsOnlyTheChangedDigits() {
        #expect(rolling("4:59", "5:00") == [0, 1, 3])     // the colon stays put
    }

    @Test func longerTimesKeepTheMinutesInPlace() {
        #expect(rolling("9:59", "10:00") == [0, 1, 3, 4]) // new leading digit is slot 4
        #expect(FluidDigits.slots("10:00").map(\.id) == [4, 3, 2, 1, 0])
    }
}
