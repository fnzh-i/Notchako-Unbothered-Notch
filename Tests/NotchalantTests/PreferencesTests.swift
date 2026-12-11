import Foundation
import Testing
@testable import Notchalant

@MainActor
@Suite struct PreferencesTests {
    private func freshStore() -> UserDefaults {
        let name = "notchalant.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func startsWithDefaults() {
        let p = Preferences(store: freshStore())
        #expect(p.expandedWidth == Preferences.Defaults.expandedWidth)
        #expect(p.lowBatteryThreshold == 20)
        #expect(p.showCameraButton)
    }

    @Test func changesAreSavedAndReloaded() {
        let store = freshStore()
        let p = Preferences(store: store)
        p.expandedWidth = 600
        p.lowBatteryThreshold = 35
        p.hapticsEnabled = false
        let reloaded = Preferences(store: store)
        #expect(reloaded.expandedWidth == 600)
        #expect(reloaded.lowBatteryThreshold == 35)
        #expect(reloaded.hapticsEnabled == false)
    }

    @Test func restoreDefaults() {
        let store = freshStore()
        let p = Preferences(store: store)
        p.bounce = 0.4
        p.resetToDefaults()
        #expect(p.bounce == Preferences.Defaults.bounce)
        #expect(Preferences(store: store).bounce == Preferences.Defaults.bounce)
    }

    @Test func notchSizeFollowsPreferences() {
        let model = NotchModel(prefs: Preferences(store: freshStore()))
        model.notchSize = CGSize(width: 200, height: 32)
        model.state = .expanded
        model.prefs.expandedWidth = 520
        model.prefs.expandedHeight = 150
        #expect(model.size == CGSize(width: 520, height: 182))
        model.page = .mirror
        #expect(model.size == CGSize(width: 520, height: 32 + Preferences.mirrorHeight))
    }

    @Test func lowBatteryAlertFiresOnlyWhenCrossingThreshold() {
        let model = NotchModel(prefs: Preferences(store: freshStore()))
        model.updateBattery(BatteryInfo(percent: 22, isCharging: false, isPluggedIn: false), plugChanged: false)
        #expect(model.state == .collapsed)              // first reading: no alert
        model.updateBattery(BatteryInfo(percent: 20, isCharging: false, isPluggedIn: false), plugChanged: false)
        #expect(model.state == .peek && model.peekKind == .lowBattery)
    }

    @Test func settingsPourOutLargerAndStayOpen() {
        let model = NotchModel(prefs: Preferences(store: freshStore()))
        model.notchSize = CGSize(width: 200, height: 32)
        model.hoverBegan()
        let pulses = model.liquidPulse
        model.openSettings()
        #expect(model.page == .settings)
        #expect(model.size == CGSize(width: 540, height: 32 + SettingsTab.general.bodyHeight))
        #expect(model.liquidPulse == pulses + 1 && model.liquidGrowing)   // liquid wobble played
        model.hoverEnded()
        #expect(model.state == .expanded && model.page == .settings)      // sticky while adjusting
        model.closeSettings()
        #expect(model.liquidGrowing == false)                              // poured back in
    }

    @Test func switchingTabsResizesTheLiquid() {
        let model = NotchModel(prefs: Preferences(store: freshStore()))
        model.state = .expanded
        model.page = .settings
        let before = model.size.height
        model.selectTab(.about)
        #expect(model.size.height == before - (SettingsTab.general.bodyHeight - SettingsTab.about.bodyHeight))
    }

    @Test func tinyCircleMirrorIsTheDefault() {
        let store = freshStore()
        let p = Preferences(store: store)
        #expect(p.mirrorStyle == .tiny && p.mirrorShape == .circle)
        p.mirrorStyle = .full
        p.mirrorShape = .squircle
        let reloaded = Preferences(store: store)
        #expect(reloaded.mirrorStyle == .full && reloaded.mirrorShape == .squircle)
    }

    @Test func tinyMirrorTurnsOffWhenNotchCloses() {
        let model = NotchModel(prefs: Preferences(store: freshStore()))
        model.hoverBegan()
        model.tinyMirrorLive = true
        model.openSettings()
        model.hoverEnded()               // mouse leaves (settings stay open)
        model.closeSettings()            // not hovering → notch collapses
        #expect(model.tinyMirrorLive == false)
    }

    @Test func pressingTheMirrorGrowsTheNotch() {
        let model = NotchModel(prefs: Preferences(store: freshStore()))
        model.hoverBegan()
        let closed = model.size
        model.setMirrorOpen(true)
        #expect(model.size.height > closed.height)
        #expect(model.size.height >= model.notchSize.height + NotchModel.mirrorTileSize)
        model.setMirrorOpen(false)
        #expect(model.size == closed)
    }

    @Test func logoIsBuiltIntoTheApp() {
        #expect(AppInfo.logo != nil)
    }

    @Test func creditsAreCorrect() {
        #expect(AppInfo.creator == "Evert Matthew Matias")
        #expect(AppInfo.email == "fanshi.dev@gmail.com")
    }
}
