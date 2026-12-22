#if DIRECT_UPDATER
import SwiftUI
import Testing
@testable import Notchako

@Suite @MainActor struct DirectUpdateReminderTests {
    @Test func reminderRendersAtCompactSizeWithoutAnUpdaterSession() throws {
        let renderer = ImageRenderer(content: UpdateReminder(version: "1.2.0", update: {}, later: {}))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        #expect(image.width == 620)
        #expect(image.height == 212)
    }
}
#endif
