#if DIRECT_DISTRIBUTION
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Notchako
import NotchWho

/// Raster layout checks only: no camera, native authentication, or displayed window.
@MainActor
@Suite struct NotchWhoPresentationTests {
    @Test func privacyWindowRendersAtMinimumAndDefaultSizesInBothAppearances() throws {
        let suiteName = "notchako.tests.presentation.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suiteName))
        defer { store.removePersistentDomain(forName: suiteName) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notchwho-ui-review", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = NotchModel(prefs: Preferences(store: store),
                               shelf: ShelfStore(store: store, folder: folder.appendingPathComponent("shelf")),
                               layouts: LayoutStore(store: store))
        model.isSnapshot = true

        // SwiftUI's Reduce Motion environment is read-only on macOS. Preserve
        // the user's actual setting; snapshots do not change system preferences.
        let systemReduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for dark in [false, true] {
            for size in [CGSize(width: 480, height: 480), CGSize(width: 540, height: 600),
                         CGSize(width: 540, height: 1_200)] {
                let view = NotchWhoSettingsWindow(model: model)
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .frame(width: size.width, height: size.height)
                    .background(dark ? Color.black : Color.white)
                // ImageRenderer cannot render macOS ScrollView content.
                let bitmap = try snapshot(view, size: size, dark: dark)
                #expect(bitmap.pixelsWide >= Int(size.width))
                #expect(bitmap.pixelsHigh >= Int(size.height))
                #expect(hasRenderedContent(bitmap))
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                let name = "privacy-\(dark ? "dark" : "light")-system-reduce-motion-\(systemReduceMotion ? "on" : "off")-\(Int(size.width))x\(Int(size.height)).png"
                try png.write(to: folder.appendingPathComponent(name))
            }
        }
        #expect(model.notchWho.phase == .idle)
        #expect(model.notchWho.enrollmentPreviewSession == nil)
    }

    @Test func enrollmentViewRendersWithoutStartingTheCamera() throws {
        let model = try makeModel()
        let folder = try reviewFolder()
        for dark in [false, true] {
            let size = CGSize(width: 560, height: 680)
            let view = NotchWhoEnrollmentView(model: model)
                .environment(\.colorScheme, dark ? .dark : .light)
                .background(dark ? Color.black : Color.white)
            try write(try snapshot(view, size: size, dark: dark), name: "enrollment-\(dark ? "dark" : "light")", folder: folder)
        }
        #expect(model.notchWho.enrollmentStep == .notStarted)
        #expect(model.notchWho.enrollmentPreviewSession == nil)
        #expect(model.camera.status == .idle)
    }

    @Test func settingsPaneAndNotchFeedbackRenderWithoutCameraActivity() throws {
        let suiteName = "notchako.tests.presentation.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suiteName))
        defer { store.removePersistentDomain(forName: suiteName) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notchwho-ui-review", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = NotchModel(prefs: Preferences(store: store),
                               shelf: ShelfStore(store: store, folder: folder.appendingPathComponent("shelf")),
                               layouts: LayoutStore(store: store))
        model.isSnapshot = true
        model.notchSize = CGSize(width: 200, height: 34)
        model.state = .expanded
        model.page = .settings
        model.settingsTab = .notchWho
        let settings = try snapshot(NotchView(model: model).background(Color.gray),
                                    size: CGSize(width: 760, height: 460), dark: true)
        try write(settings, name: "notch-settings", folder: folder)
        model.state = .collapsed
        model.page = .home
        for phase in [NotchWhoPhase.searching, .livenessChallenge(.left), .welcome, .authenticationFallback] {
            model.notchWhoPhaseChanged(phase)
            #expect(model.state == .peek)
            #expect(model.size.height > model.notchSize.height)
            let peek = try snapshot(NotchView(model: model).background(Color.gray),
                                    size: CGSize(width: 760, height: 140), dark: true)
            try write(peek, name: "notch-activity-\(phase.expression.rawValue)", folder: folder)
        }
        model.endNotchWhoPeek()
        #expect(model.notchWho.phase == .idle)
        #expect(model.camera.status == .idle)
    }

    private func reviewFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notchwho-ui-review", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func makeModel() throws -> NotchModel {
        let suiteName = "notchako.tests.presentation.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suiteName))
        let folder = try reviewFolder()
        let model = NotchModel(prefs: Preferences(store: store),
                               shelf: ShelfStore(store: store, folder: folder.appendingPathComponent("shelf-\(suiteName)")),
                               layouts: LayoutStore(store: store))
        model.isSnapshot = true
        return model
    }

    private func snapshot(_ view: some View, size: CGSize, dark: Bool) throws -> NSBitmapImageRep {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        window.contentView = nil
        window.close()
        return bitmap
    }

    private func hasRenderedContent(_ bitmap: NSBitmapImageRep) -> Bool {
        guard let bytes = bitmap.bitmapData else { return false }
        let count = bitmap.bytesPerRow * bitmap.pixelsHigh
        var values = Set<UInt8>()
        for index in stride(from: 0, to: count, by: 7) {
            values.insert(bytes[index])
            if values.count > 16 { return true }
        }
        return false
    }

    private func write(_ bitmap: NSBitmapImageRep, name: String, folder: URL) throws {
        #expect(hasRenderedContent(bitmap))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: folder.appendingPathComponent("\(name).png"))
    }
}
#endif
