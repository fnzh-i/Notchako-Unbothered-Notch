import AppKit
import SwiftUI
import Testing
@testable import Notchako

/// The actual settings body also needs space for the tab bar and insets.
/// Render the unconstrained pane so a future undersized fixed notch cannot
/// silently hide the last row or action.
@MainActor @Suite struct SettingsLayoutTests {
    private let chromeHeight: CGFloat = 62 // tabs, gap, top/bottom insets, scroll padding

    @Test func activePaneMeasurementGrowsShrinksAndCapsTheNotch() {
        let store = UserDefaults(suiteName: "notchako.settings.measurements.\(UUID())")!
        let shelf = ShelfStore(store: store, folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let layouts = LayoutStore(store: store)
        #if EXTENSION_HOST
        let (host, _, _) = makeTestHost()
        let model = NotchModel(prefs: Preferences(store: store), shelf: shelf, layouts: layouts, extensions: host)
        #else
        let model = NotchModel(prefs: Preferences(store: store), shelf: shelf, layouts: layouts)
        #endif
        model.isSnapshot = true
        model.state = .expanded
        model.page = .settings
        model.notchSize = CGSize(width: 200, height: 32)
        model.settingsTab = .notch
        model.recordSettingsPaneHeight(209, for: .notch)
        #expect(model.size.height == 32 + 209 + model.settingsChromeHeight)
        let compact = model.size.height
        model.recordSettingsPaneHeight(260, for: .notch)
        #expect(model.size.height == compact + 51)
        model.recordSettingsPaneHeight(209, for: .notch)
        #expect(model.size.height == compact)
        model.recordSettingsPaneHeight(900, for: .notch)
        #expect(model.size.height <= 460)
        model.recordSettingsPaneHeight(209, for: .notch)
        #expect(model.size.height == compact)
        for invalid in [CGFloat.nan, -CGFloat.infinity, CGFloat.zero, CGFloat(-4)] {
            model.recordSettingsPaneHeight(invalid, for: .notch)
            #expect(model.size.height == compact)
        }
        model.recordSettingsPaneHeight(123, for: .music)
        #expect(model.size.height == compact)
        model.prefs.cornerRadius = 64
        #expect(model.size.height > compact) // extra corner clearance
        model.page = .home
        let home = model.size
        model.recordSettingsPaneHeight(999, for: .notch)
        #expect(model.size == home)
    }

    @Test func musicPaneFitsAtBothWidthLimits() throws {
        let store = UserDefaults(suiteName: "notchako.settings.layout.\(UUID())")!
        let shelf = ShelfStore(store: store, folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let layouts = LayoutStore(store: store)
        #if EXTENSION_HOST
        let (host, _, _) = makeTestHost()
        let model = NotchModel(prefs: Preferences(store: store), shelf: shelf, layouts: layouts, extensions: host)
        #else
        let model = NotchModel(prefs: Preferences(store: store), shelf: shelf, layouts: layouts)
        #endif
        model.isSnapshot = true
        func assertFits() throws {
            for width: CGFloat in [504, 604] { // 540 / 640 minus horizontal insets
                let renderer = ImageRenderer(content: MusicPane(model: model)
                    .frame(width: width).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.white).background(.black).environment(\.colorScheme, .dark))
                renderer.scale = 1
                let image = try #require(renderer.cgImage)
                #expect(CGFloat(image.height) + chromeHeight <= SettingsTab.music.bodyHeight)
            }
        }
        try assertFits()
        model.startMusicPreview(NowPlayingInfo(
            title: String(repeating: "A long track title ", count: 10), artist: "Artist", album: "Album",
            bundleID: "com.apple.Music", appBundleID: "com.apple.Music", playing: false, rate: 0,
            duration: 200, elapsed: 43, timestamp: .now, shuffleMode: nil, repeatMode: nil,
            supportedCommands: []), artwork: nil)
        try assertFits()
    }
}
