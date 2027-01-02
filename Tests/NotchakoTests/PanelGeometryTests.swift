import AppKit
import CoreGraphics
import SwiftUI
import Foundation
import Testing
@testable import Notchako

@Suite struct PanelGeometryTests {
    private func plain(id: UInt32, frame: CGRect, primary: Bool = false, dock: CGFloat = 0) -> PanelDisplay {
        PanelDisplay(id: id, frame: frame,
                     visibleFrame: CGRect(x: frame.minX, y: frame.minY + dock,
                                          width: frame.width, height: frame.height - dock - 24),
                     topInset: 0, auxiliaryLeft: nil, auxiliaryRight: nil, isPrimary: primary)
    }

    @Test func noScreenAndUnusableScreenFailClosed() {
        #expect(PanelPlacement.select([], previousID: 1) == nil)
        let tiny = plain(id: 1, frame: CGRect(x: 0, y: 0, width: 320, height: 200), primary: true)
        #expect(PanelPlacement.select([tiny], previousID: nil) == nil)
        let compact = plain(id: 2, frame: CGRect(x: 0, y: 0, width: 500, height: 350), primary: true, dock: 50)
        let placement = PanelPlacement.select([tiny, compact], previousID: 1)
        #expect(placement?.displayID == 2)
        #expect(placement?.frame == CGRect(x: 0, y: 50, width: 500, height: 300))
        #expect(placement?.constraints.maxBodyWidth == 472)
    }

    @Test func hardwareGapUsesActualAsymmetricCoordinatesOnNegativeOriginScreen() throws {
        let frame = CGRect(x: -1400, y: -200, width: 1400, height: 900)
        let display = PanelDisplay(id: 4, frame: frame, visibleFrame: frame.insetBy(dx: 0, dy: 40),
                                   topInset: 32,
                                   auxiliaryLeft: CGRect(x: -1400, y: 668, width: 580, height: 32),
                                   auxiliaryRight: CGRect(x: -620, y: 668, width: 620, height: 32),
                                   isPrimary: false)
        let primary = plain(id: 5, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), primary: true)
        let result = try #require(PanelPlacement.select([primary, display], previousID: 5))
        #expect(result.displayID == 4)
        #expect(result.hardwareNotch)
        #expect(result.notchSize == CGSize(width: 200, height: 32))
        #expect(result.frame.midX == -720)
        #expect(result.frame.maxY == frame.maxY)
        #expect(frame.contains(result.frame))
        #expect(result.constraints == .desktop)
    }

    @Test func incompleteAuxiliaryGeometryFallsBackRatherThanCoveringScreen() throws {
        let f = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let display = PanelDisplay(id: 1, frame: f, visibleFrame: f, topInset: 32,
                                   auxiliaryLeft: nil, auxiliaryRight: nil, isPrimary: true)
        let result = try #require(PanelPlacement.select([display], previousID: nil))
        #expect(!result.hardwareNotch)
        #expect(result.notchSize == CGSize(width: 190, height: 32))
        #expect(result.frame.midX == f.midX)
        let second = plain(id: 2, frame: CGRect(x: 1440, y: 0, width: 1280, height: 720))
        #expect(PanelPlacement.select([display, second], previousID: 2)?.displayID == 2)
        #expect(PanelPlacement.select([display, second], previousID: 9)?.displayID == 1)
    }

    @Test func actualPeekBodiesAndExpandedLowerReentryAreInTheHitRegion() {
        let canvas = CGRect(x: -380, y: 340, width: 760, height: 460)
        for height: CGFloat in [60, 84] { // charging +28, NotchWho +52
            let region = PanelHitRegion(canvas: canvas, bodySize: CGSize(width: 340, height: height),
                                        hardwareHeight: 32, ear: 6, expanded: false)
            #expect(region.contains(CGPoint(x: 0, y: 800 - height + 1)))
            #expect(!region.contains(CGPoint(x: 0, y: 800 - height - 1)))
            #expect(region.contains(CGPoint(x: 174, y: 798)))
            #expect(!region.contains(CGPoint(x: 174, y: 770)))
        }
        let expanded = PanelHitRegion(canvas: canvas, bodySize: CGSize(width: 520, height: 190),
                                      hardwareHeight: 32, ear: 14, expanded: true)
        #expect(expanded.contains(CGPoint(x: 0, y: 650))) // well below previous 60-point cut-off
        #expect(!expanded.contains(CGPoint(x: 270, y: 650))) // transparent side, not ear band
        #expect(expanded.contains(CGPoint(x: 270, y: 795)))
        let collapsed = PanelHitRegion(canvas: canvas, bodySize: CGSize(width: 190, height: 32),
                                       hardwareHeight: 32, ear: 6, expanded: false)
        #expect(collapsed.contains(CGPoint(x: 0, y: 800)))
        #expect(!collapsed.contains(CGPoint(x: 0, y: 801)))
        #expect(collapsed.contains(CGPoint(x: 0, y: 765)))
        #expect(!collapsed.contains(CGPoint(x: 0, y: 760)))
    }

    @Test func timerTokensAndCurrentEligibilityRejectStaleTransitions() {
        var policy = HoverDelayPolicy()
        var facts = HoverDelayPolicy.Facts(allowed: true, expanded: false, hovering: true, sticky: false, draggingOut: false)
        let firstOpen = policy.request(.open)
        policy.cancel(.open)
        facts.hovering = false
        let result0 = policy.consume(.open, token: firstOpen, facts: facts)
        #expect(result0 == nil)
        facts.hovering = true
        let secondOpen = policy.request(.open)
        let result1 = policy.consume(.open, token: firstOpen, facts: facts)
        #expect(result1 == nil)
        let result2 = policy.consume(.open, token: secondOpen, facts: facts)
        #expect(result2 == true)
        facts.expanded = true
        facts.hovering = false
        let firstClose = policy.request(.close)
        facts.hovering = true
        let result3 = policy.consume(.close, token: firstClose, facts: facts)
        #expect(result3 == false)
        facts.hovering = false
        for block: WritableKeyPath<HoverDelayPolicy.Facts, Bool> in [\.sticky, \.draggingOut] {
            let token = policy.request(.close)
            facts[keyPath: block] = true
            let result4 = policy.consume(.close, token: token, facts: facts)
            #expect(result4 == false)
            facts[keyPath: block] = false
        }
        let blockedClose = policy.request(.close)
        facts.allowed = false
        let result5 = policy.consume(.close, token: blockedClose, facts: facts)
        #expect(result5 == false)
        facts.allowed = true
        let lastClose = policy.request(.close)
        let result6 = policy.consume(.close, token: lastClose, facts: facts)
        #expect(result6 == true)
        let result7 = policy.consume(.close, token: lastClose, facts: facts)
        #expect(result7 == nil)
    }
}

private struct CompactWidgetFixture: View {
    let model: NotchModel
    @Namespace private var mirror
    var body: some View {
        WidgetBoard(model: model, mirrorSpace: mirror, mirrorAnchor: .tile)
            .frame(width: model.size.width, height: model.size.height - model.notchSize.height)
    }
}

@MainActor @Suite struct CompactPanelModelTests {
    @Test func compactPageSizesAndSavedWidgetOverflowPreserveRowsAndControls() throws {
        let suite = "notchako.compact-panel.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: suite)!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer {
            store.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let shelf = ShelfStore(store: store, folder: folder, keepsTemporaryFiles: false)
        let layouts = LayoutStore(store: store)
        #if EXTENSION_HOST
        let host = ExtensionHost(backend: InertExtensionBackend(), preferences: ExtensionPreferenceStore(defaults: store),
                                 reveal: { _ in }, openURL: { _ in })
        let model = NotchModel(prefs: Preferences(store: store), shelf: shelf, layouts: layouts, extensions: host)
        #else
        let model = NotchModel(prefs: Preferences(store: store), shelf: shelf, layouts: layouts)
        #endif
        model.isSnapshot = true
        model.notchSize = CGSize(width: 190, height: 32)
        model.state = .expanded
        #expect(model.size.width == 520)
        #expect(!model.widgetRowOverflows)
        model.panelConstraints = PanelConstraints(canvas: CGSize(width: 500, height: 300))
        for page: ExpandedPage in [.home, .shelf, .mirror, .settings] {
            model.page = page
            #expect(model.size.width <= 472 && model.size.height <= 300)
        }
        model.recordSettingsPaneHeight(900, for: model.settingsTab)
        #expect(model.settingsBodyHeight == 268)
        #expect(model.size.height == 300)
        #expect(model.settingsBodyHeight > model.settingsChromeHeight)

        model.page = .home
        for _ in 0..<6 { layouts.add(.notes) } // persisted wide layouts, independent of new-add cap
        let ids = model.homeWidgets.map(\.id)
        #expect(model.widgetScale >= 0.5)
        #expect(model.widgetRowOverflows)
        #expect(model.widgetStripWidth > model.widgetViewportWidth)
        // A native scroll viewport can reach the final card's right edge.
        let scrollableDistance = model.widgetStripWidth - model.widgetViewportWidth
        #expect(scrollableDistance > 0)
        #expect(abs(scrollableDistance + model.widgetViewportWidth - model.widgetStripWidth) < 0.01)
        #expect(model.homeWidgets.map(\.id) == ids)

        // Real native scroll viewport, offscreen only. This isolated fixture
        // has clock/notes only, no calendar, no playing music or mirror.
        // A window is necessary for native layout but is never ordered front.
        model.isSnapshot = false
        let boardSize = CGSize(width: model.size.width, height: model.size.height - model.notchSize.height)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: boardSize),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let nativeHost = NSHostingView(rootView: CompactWidgetFixture(model: model))
        nativeHost.sizingOptions = []
        window.contentView = nativeHost
        nativeHost.frame = CGRect(origin: .zero, size: boardSize)
        nativeHost.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        nativeHost.layoutSubtreeIfNeeded()
        func scrollViews(_ view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }
        let scroll = try #require(scrollViews(nativeHost).first {
            ($0.documentView?.frame.width ?? 0) > $0.contentView.bounds.width + 1
        })
        let document = try #require(scroll.documentView)
        let visible = scroll.contentView.bounds
        #expect(document.frame.width >= model.widgetStripWidth - 1)
        scroll.contentView.scroll(to: CGPoint(x: document.frame.maxX - visible.width, y: visible.minY))
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(scroll.contentView.bounds.maxX >= document.frame.maxX - 1)
        #expect(!window.isVisible)
        model.isSnapshot = true
        model.panelConstraints = .desktop
        #expect(model.homeWidgets.map(\.id) == ids)
        #expect(model.size.width <= NotchModel.maxWidth)
    }
}
