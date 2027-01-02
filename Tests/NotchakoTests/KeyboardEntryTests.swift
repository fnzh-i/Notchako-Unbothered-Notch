import AppKit
import SwiftUI
import Testing
@testable import Notchako

private final class EntryFixtureAudio: AudioLevelSource, @unchecked Sendable {
    func snapshot() -> (levels: [Float], live: Bool) { ([0, 0, 0, 0], false) }
    func setActive(_ active: Bool) {} // no real hardware
}

private struct TopStripFixture: View {
    let model: NotchModel
    @Namespace private var mirror
    var body: some View {
        TopStrip(model: model, mirrorSpace: mirror)
            .frame(width: model.size.width, height: model.notchSize.height)
            .background(.black)
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
            .environment(\.colorScheme, .dark)
    }
}

@MainActor @Suite struct KeyboardEntryTests {
    @Test func nativeMenuRoutesOnlyExplicitSafeDestinationsAndQuit() {
        _ = NSApplication.shared
        var destinations: [NotchEntryDestination] = []
        var quit = 0
        var allowed = true
        let menu = NotchStatusMenu(installStatusItem: false, canOpen: { allowed }, open: { destinations.append($0) }, quit: { quit += 1 })
        #expect(menu.menu.items.filter { !$0.isSeparatorItem }.map(\.title) == ["Open Notchako", "Settings…", "Shelf", "Quit Notchako"])
        #expect(menu.menu.items.count == 5 && menu.menu.items[3].isSeparatorItem)
        #expect(menu.menu.items[1].keyEquivalent == ",")
        #expect(menu.menu.items[4].keyEquivalent == "q")
        menu.menuWillOpen(menu.menu)
        for index in 0..<3 { menu.menu.performActionForItem(at: index) }
        #expect(destinations == [.home, .settings, .shelf] && quit == 0)
        allowed = false
        menu.menuWillOpen(menu.menu)
        #expect(menu.menu.items.prefix(3).allSatisfy { !$0.isEnabled })
        #expect(menu.menu.items[4].isEnabled)
        // Even direct target-action invocation must respect the live gate.
        let action = menu.menu.items[0].action!
        _ = menu.perform(action)
        #expect(destinations == [.home, .settings, .shelf])
        menu.menu.performActionForItem(at: 4)
        #expect(quit == 1)
    }

    @Test func realDelegateReopenUsesHomeAndSuppressesExtraWindow() {
        let app = NSApplication.shared
        var destinations: [NotchEntryDestination] = []
        let delegate = AppDelegate(fixtureEntry: { destinations.append($0); return true })
        #expect(!delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false))
        #expect(!delegate.applicationShouldHandleReopen(app, hasVisibleWindows: true))
        #expect(destinations == [.home, .home])
        let blocked = AppDelegate(fixtureEntry: { _ in false })
        #expect(!blocked.applicationShouldHandleReopen(app, hasVisibleWindows: false))
    }

    private func withModel(_ body: (NotchModel) throws -> Void) rethrows {
        let suite = "notchako.keyboard-entry.\(UUID())"
        let store = UserDefaults(suiteName: suite)!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer { store.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
        let prefs = Preferences(store: store)
        let shelf = ShelfStore(store: store, folder: folder, keepsTemporaryFiles: false)
        let layouts = LayoutStore(store: store)
        // Snapshots suppress camera preview, animation/audio and live companion discovery.
        #if EXTENSION_HOST
        let host = ExtensionHost(backend: InertExtensionBackend(), preferences: ExtensionPreferenceStore(defaults: store),
                                 reveal: { _ in }, openURL: { _ in })
        let model = NotchModel(prefs: prefs, shelf: shelf, layouts: layouts, extensions: host, audioLevels: EntryFixtureAudio())
        #else
        let model = NotchModel(prefs: prefs, shelf: shelf, layouts: layouts, audioLevels: EntryFixtureAudio())
        #endif
        model.isSnapshot = true
        try body(model)
    }

    @Test func keyboardEntryIsStickyAndLocalEscapeReleasesWithoutCameraRestore() {
        withModel { model in
            model.notchSize = CGSize(width: 190, height: 32)
            #expect(model.state == .collapsed)
            var releases = 0
            model.releaseKeyboard = { releases += 1 }
            #expect(model.openFromKeyboard(.settings))
            #expect(model.state == .expanded && model.page == .settings && model.isSticky)
            #expect(model.keyboardSessionActive && model.keyboardEntryDestination == .settings && model.keyboardEntryGeneration == 1)
            model.hoverEnded()
            #expect(model.state == .expanded)
            model.closeSettings()
            #expect(model.page == .home && model.keyboardSessionActive && model.keyboardEntryDestination == nil)
            #expect(model.openFromKeyboard(.shelf))
            #expect(model.page == .shelf && model.keyboardEntryGeneration == 2)
            #expect(model.camera.status == .idle && !model.camera.hasCaptureLease && !model.tinyMirrorLive)
            let panel = NotchPanel()
            panel.onKeyboardEscape = { model.endKeyboardSession() }
            #expect(!panel.isVisible && panel.becomesKeyOnlyIfNeeded)
            panel.cancelOperation(nil) // actual local responder method, never a global event
            #expect(model.state == .collapsed && !model.keyboardSessionActive && model.keyboardEntryDestination == nil)
            #expect(releases == 1 && !panel.isVisible)
            #expect(!model.endKeyboardSession())
        }
    }

    @Test func blockedEntryAndWakeDoNotReactivateKeyboardOrCamera() {
        withModel { model in
            #expect(model.openFromKeyboard(.home))
            model.setCaptureBlocked(true, for: .displaySleep)
            #expect(!model.keyboardSessionActive && model.keyboardEntryDestination == nil)
            #expect(!model.openFromKeyboard(.settings) && !model.openFromKeyboard(.shelf))
            #expect(model.keyboardEntryGeneration == 1 && !model.camera.hasCaptureLease)
            model.setCaptureBlocked(false, for: .displaySleep)
            #expect(!model.keyboardSessionActive && model.state != .expanded && !model.camera.hasCaptureLease)
            #expect(model.openFromKeyboard(.settings) && model.keyboardEntryGeneration == 2)
            _ = model.endKeyboardSession()
        }
    }

    @Test func compactTopStripFitsBothWingsAndActualNativeRender() throws {
        try withModel { model in
            model.state = .expanded
            model.prefs.showCameraButton = true
            model.prefs.mirrorStyle = .full // render actual top-strip camera button, not tiny overlay anchor
            model.battery = BatteryInfo(percent: 100, isCharging: false, isPluggedIn: true, isCharged: true)
            for (bodyWidth, notchWidth): (CGFloat, CGFloat) in [(400, 190), (570, 360), (520, 190)] {
                let metrics = TopStripMetrics(bodyWidth: bodyWidth, notchWidth: notchWidth)
                #expect(metrics.leadingControlsWidth <= metrics.wingWidth)
                if metrics.compact { #expect(metrics.compactTrailingControlsWidth <= metrics.wingWidth) }
                #expect(2 * metrics.wingWidth + notchWidth + 2 * metrics.padding == bodyWidth)
                #expect(metrics.compact == (bodyWidth != 520))
                model.notchSize = CGSize(width: notchWidth, height: 32)
                model.panelConstraints = PanelConstraints(canvas: CGSize(width: bodyWidth + 28, height: 460))
                let renderer = ImageRenderer(content: TopStripFixture(model: model))
                renderer.scale = 1
                let image = try #require(renderer.cgImage)
                #expect(image.width == Int(bodyWidth) && image.height == 32)
                if let output = ProcessInfo.processInfo.environment["NOTCHAKO_AX_QA_OUTPUT"] {
                    let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                    try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("topstrip-\(Int(bodyWidth))-gap-\(Int(notchWidth)).png"))
                }
            }
        }
    }
}
