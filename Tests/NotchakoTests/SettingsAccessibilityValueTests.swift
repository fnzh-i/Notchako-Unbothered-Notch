import SwiftUI
import Testing
@testable import Notchako

@MainActor
@Suite struct SettingsAccessibilityValueTests {
    @Test func pointerAndKeyboardAdjustmentsShareFiniteBoundsAndDirection() {
        let range = 480.0...640.0
        #expect(SettingsControlValue.pointer(0, width: 160, range: range, step: 1, rightToLeft: false) == 480)
        #expect(SettingsControlValue.pointer(160, width: 160, range: range, step: 1, rightToLeft: false) == 640)
        #expect(SettingsControlValue.pointer(0, width: 160, range: range, step: 1, rightToLeft: true) == 640)
        #expect(SettingsControlValue.pointer(160, width: 160, range: range, step: 1, rightToLeft: true) == 480)
        #expect(SettingsControlValue.pointer(41.7, width: 160, range: range, step: 1, rightToLeft: false) == 522)
        #expect(SettingsControlValue.slider(521.8, range: range, step: 1) == 522)
        #expect(SettingsControlValue.slider(-100, range: range, step: 1) == 480)
        #expect(SettingsControlValue.slider(1000, range: range, step: 1) == 640)
        #expect(SettingsControlValue.slider(.nan, range: range, step: 1) == nil)
        #expect(SettingsControlValue.slider(.infinity, range: range, step: 1) == nil)
        #expect(SettingsControlValue.pointer(1, width: 0, range: range, step: nil, rightToLeft: false) == nil)
        #expect(SettingsControlValue.pointer(.nan, width: 160, range: range, step: nil, rightToLeft: false) == nil)
        #expect(SettingsControlValue.slider(0.123456, range: 0.05...0.6, step: nil) == 0.123456)
    }

    @Test func discreteStepsAndEndpointsRemainReachable() {
        #expect(abs((SettingsControlValue.slider(0.8, range: 0.05...1, step: 0.1) ?? 0) - 0.85) < 1e-9)
        #expect(SettingsControlValue.slider(1, range: 0.05...1, step: 0.1) == 1)
        #expect(SettingsControlValue.stepper(20, direction: 1, range: 5...50, step: 5) == 25)
        #expect(SettingsControlValue.stepper(20, direction: -1, range: 5...50, step: 5) == 15)
        #expect(SettingsControlValue.stepper(50, direction: 1, range: 5...50, step: 5) == 50)
        #expect(SettingsControlValue.stepper(5, direction: -1, range: 5...50, step: 5) == 5)
        #expect(SettingsControlValue.stepper(Int.max, direction: 1, range: 0...Int.max, step: 5) == Int.max)
    }

    @Test func disabledAndUnchangedNativeActionsDoNotRewritePreferences() {
        var value = false
        var writes = 0
        let toggle = Binding(get: { value }, set: { value = $0; writes += 1 })
        #expect(!SettingsControlValue.writeIfChanged(true, to: toggle, enabled: false))
        #expect(!SettingsControlValue.writeIfChanged(false, to: toggle, enabled: true))
        #expect(SettingsControlValue.writeIfChanged(true, to: toggle, enabled: true))
        #expect(value && writes == 1)
        #expect(!SettingsControlValue.writeIfChanged(true, to: toggle, enabled: true))
        #expect(writes == 1)

        var exact = 0.123456
        var sliderWrites = 0
        let slider = Binding(get: { exact }, set: { exact = $0; sliderWrites += 1 })
        #expect(!SettingsControlValue.writeIfChanged(exact, to: slider, enabled: true))
        #expect(!SettingsControlValue.writeIfChanged(0.2, to: slider, enabled: false))
        #expect(exact == 0.123456 && sliderWrites == 0)
        #expect(SettingsControlValue.writeIfChanged(0.2, to: slider, enabled: true))
        #expect(exact == 0.2 && sliderWrites == 1)
    }
}
