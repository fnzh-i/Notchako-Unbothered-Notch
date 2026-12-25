import AppKit
import IOKit.ps
import SwiftUI
import Testing
@testable import Notchako
#if NOTCHWHO_EXTENSION
import NotchWhoContract
#endif

@MainActor
@Suite(.serialized) struct ChargingTests {
    private func preferences() -> Preferences {
        Preferences(store: UserDefaults(suiteName: "notchako.charging.tests.\(UUID())")!)
    }
    private func info(_ percent: Int, _ charging: Bool = true, _ plugged: Bool = true,
                      charged: Bool = false) -> BatteryInfo {
        BatteryInfo(percent: percent, isCharging: charging, isPluggedIn: plugged, isCharged: charged)
    }
    private func dictionary(_ percent: Int = 45) -> [String: Any] {
        [kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSCurrentCapacityKey: percent,
         kIOPSMaxCapacityKey: 100, kIOPSIsChargingKey: true,
         kIOPSPowerSourceStateKey: kIOPSACPowerValue, kIOPSIsChargedKey: false]
    }
    @Test(arguments: 0...100) func exactFillAndDecode(_ percent: Int) {
        let result = BatteryInfo.decode([dictionary(percent)], lowPowerMode: false)
        #expect(result.percent == percent)
        #expect(abs(result.fraction - Double(percent) / 100) < 0.00001)
        #expect(result.state == .charging)
        #expect(result.state != .fullyCharged) // even 100% needs system confirmation
    }
    @Test func filtersExternalBatteriesAndHandlesMissingData() {
        var external = dictionary(99)
        external[kIOPSTypeKey] = "UPS"
        #expect(BatteryInfo.decode([external, dictionary(45)], lowPowerMode: false).percent == 45)
        #expect(BatteryInfo.decode([external], lowPowerMode: false).state == .noBattery)
        #expect(BatteryInfo.decode(nil, lowPowerMode: false).state == .unavailable)
        var invalid = dictionary()
        invalid[kIOPSMaxCapacityKey] = 0
        #expect(BatteryInfo.decode([invalid], lowPowerMode: false).reportedPercent == nil)
        invalid = dictionary(); invalid.removeValue(forKey: kIOPSCurrentCapacityKey)
        #expect(BatteryInfo.decode([invalid], lowPowerMode: false).state == .unavailable)
        invalid = dictionary(); invalid[kIOPSIsPresentKey] = false
        #expect(BatteryInfo.decode([invalid], lowPowerMode: false).state == .noBattery)
    }
    @Test func pausedAndConfirmedFullPreserveActualPercentage() {
        var d = dictionary(80)
        d[kIOPSIsChargingKey] = false
        d[kIOPSTimeToFullChargeKey] = -1
        var result = BatteryInfo.decode([d], lowPowerMode: true)
        #expect(result.state == .pluggedIn)
        #expect(result.timeToFull == nil)
        #expect(result.lowPowerMode)
        #expect(!result.status(playful: false).contains("Optimized"))
        d[kIOPSCurrentCapacityKey] = 97
        d[kIOPSIsChargedKey] = true
        result = BatteryInfo.decode([d], lowPowerMode: false)
        #expect(result.state == .fullyCharged)
        #expect(result.percent == 97)
        #expect(result.status(playful: false) == "Fully charged")
    }
    @Test func estimateOnlyWhenChargingAndKnown() {
        var d = dictionary()
        for minutes in [-1, 0, 42, 125] {
            d[kIOPSTimeToFullChargeKey] = minutes
            let result = BatteryInfo.decode([d], lowPowerMode: false)
            #expect((result.timeToFull != nil) == (minutes > 0))
        }
        d[kIOPSPowerSourceStateKey] = kIOPSBatteryPowerValue
        #expect(BatteryInfo.decode([d], lowPowerMode: false).state == .discharging)
    }
    @Test func estimateLabelUsesCurrentReadingAndOnlyActiveCharging() {
        var value = info(77)
        for minutes in [nil, -1, 0] as [Int?] {
            value.minutesToFull = minutes
            #expect(value.timeToFull == nil)
            #expect(value.chargingEstimateText(enabled: true) == "Calculating…")
            #expect(value.chargingEstimateText(enabled: false) == nil)
        }
        value.minutesToFull = 77
        #expect(value.chargingEstimateText(enabled: true) == "1h 17m until full")
        value.minutesToFull = 599
        #expect(value.chargingEstimateText(enabled: true) == "9h 59m until full")
        value.minutesToFull = nil
        #expect(value.chargingEstimateText(enabled: true) == "Calculating…")
        for var other in [info(77, false, false), info(77, false), info(100, false, true, charged: true),
                          BatteryInfo.decode(nil, lowPowerMode: false), BatteryInfo.decode([], lowPowerMode: false)] {
            other.minutesToFull = 77 // stale input must not show after state change
            #expect(other.chargingEstimateText(enabled: true) == nil)
        }
    }

    /// Pure monotonic cases prove exact bound/consumption without relying on
    /// wall-clock changes or the scheduler's wake-up latency.
    @Test func estimateReadingWindowIsStrictlyBoundedAndOneShot() {
        let start = DispatchTime(uptimeNanoseconds: 10_000_000_000)
        let duration: TimeInterval = 2
        var early = BatteryPeekTiming(start: start, duration: duration, waitingForFirstEstimate: true)
        early.estimateResolved(at: start + 0.2, eligible: true)
        #expect(early.deadline == early.baseDeadline)
        #expect(!early.waitingForFirstEstimate)
        early.estimateResolved(at: start + 1.9, eligible: true)
        #expect(early.deadline == early.baseDeadline)

        var late = BatteryPeekTiming(start: start, duration: duration, waitingForFirstEstimate: true)
        late.estimateResolved(at: start + 1.9, eligible: true)
        #expect(late.deadline == start + 3.4)
        #expect(late.deadline <= late.baseDeadline + BatteryPeekTiming.etaReadSeconds)
        late.estimateResolved(at: start + 2.8, eligible: true)
        #expect(late.deadline == start + 3.4)
        late.withdrawEstimateWindow()
        #expect(late.deadline == late.baseDeadline)
        #expect(!late.waitingForFirstEstimate)

        for (arrival, eligible, pending) in [(2.0, true, true), (2.1, true, true),
                                            (1.9, false, true), (1.9, true, false)] {
            var timing = BatteryPeekTiming(start: start, duration: duration, waitingForFirstEstimate: pending)
            timing.estimateResolved(at: start + arrival, eligible: eligible)
            #expect(timing.deadline == timing.baseDeadline)
            #expect(!timing.waitingForFirstEstimate)
        }
    }

    private func sleepUntil(_ deadline: DispatchTime, extra: TimeInterval = 0.08) async throws {
        let now = DispatchTime.now()
        let target = deadline + extra
        // Always yield MainActor so DispatchQueue.main can execute its
        // deadline callback, even if a native render already delayed this task.
        let remaining = target > now ? target.uptimeNanoseconds - now.uptimeNanoseconds : 0
        try await Task.sleep(for: .nanoseconds(Int64(max(remaining, 80_000_000))))
    }

    @Test func independentEstimatePreferenceFitsWidthAndGivesOneReadableWindow() async throws {
        for retained in [false, true] {
            let p = preferences()
            p.showTimeToFull = true
            p.expandedCharging = false
            p.playfulChargingMessages = false
            p.peekDuration = 0.55
            p.keepBatteryWhileCharging = retained
            let m = NotchModel(prefs: p)
            let monitor = BatteryMonitor()
            monitor.onChange = { info, plugChanged in m.updateBattery(info, plugChanged: plugChanged) }
            monitor.accept(info(77, false, false))
            monitor.accept(info(77))
            #expect(m.chargingBannerVisible)
            let originalSize = m.size
            let originalTiming = try #require(m.batteryPeekTiming)
            #expect(originalTiming.waitingForFirstEstimate)
            // The model's saved window is shorter than the read floor;
            // use an immediate real event here to avoid scheduler contention.
            // The separate pure test proves the near-expiry 1.9s case exactly.
            var resolved = info(77)
            resolved.minutesToFull = 77
            let arrival = DispatchTime.now()
            monitor.accept(resolved)
            #expect(m.battery?.chargingEstimateText(enabled: true) == "1h 17m until full")
            #expect(m.size.height == originalSize.height)
            #expect(m.size.width >= originalSize.width)
            let granted = try #require(m.batteryPeekTiming)
            #expect(granted.deadline >= arrival + 1.5)
            #expect(granted.deadline <= originalTiming.baseDeadline + 1.5)
            #expect(granted.deadline > originalTiming.baseDeadline)
            #expect(!granted.waitingForFirstEstimate)

            monitor.accept(info(77))
            #expect(m.battery?.chargingEstimateText(enabled: true) == "Calculating…")
            #expect(m.size == originalSize)
            monitor.accept(resolved)
            #expect(m.batteryPeekTiming?.deadline == granted.deadline)
            try await sleepUntil(originalTiming.baseDeadline)
            #expect(m.chargingBannerVisible) // stale original timer cannot close the grace
            try await sleepUntil(granted.deadline)
            #expect(m.state == (retained ? .peek : .collapsed))
            #expect(!m.chargingBannerVisible)
            #expect(m.size.height == m.notchSize.height)
            #expect(m.batteryPeekTiming == nil)
            monitor.accept(info(77))
            monitor.accept(resolved)
            #expect(m.state == (retained ? .peek : .collapsed))
            #expect(!m.chargingBannerVisible)
        }
    }

    @Test func estimateGraceIsNotGrantedWhenKnownDisabledOrUtilityExpanded() throws {
        var resolved = info(77)
        resolved.minutesToFull = 77
        for scenario in ["known", "disabled", "expanded"] {
            let p = preferences()
            p.peekDuration = 0.35
            p.showTimeToFull = scenario != "disabled"
            p.expandedCharging = true
            let m = NotchModel(prefs: p)
            m.updateBattery(info(77, false, false), plugChanged: false)
            m.updateBattery(scenario == "known" ? resolved : info(77), plugChanged: true)
            let base = try #require(m.batteryPeekTiming).baseDeadline
            if scenario == "expanded" { m.state = .expanded; m.page = .settings }
            m.updateBattery(info(77), plugChanged: false)
            m.updateBattery(resolved, plugChanged: false)
            #expect(m.batteryPeekTiming?.deadline == base)
            #expect(m.batteryPeekTiming?.waitingForFirstEstimate == false)
            if scenario == "expanded" { #expect(m.state == .expanded && m.page == .settings) }
        }
    }

    @Test func grantedGraceRevokesOnPausePreferenceOffHoverDisconnectAndReplacement() throws {
        var resolved = info(77)
        resolved.minutesToFull = 77
        for scenario in ["pause", "preference", "hover", "disconnect", "full"] {
            let p = preferences()
            p.peekDuration = 0.35
            p.openDelay = 0
            p.hapticsEnabled = false
            p.soundsEnabled = false
            p.showTimeToFull = true
            let m = NotchModel(prefs: p)
            m.updateBattery(info(77, false, false), plugChanged: false)
            m.updateBattery(info(77), plugChanged: true)
            m.updateBattery(resolved, plugChanged: false)
            let granted = try #require(m.batteryPeekTiming)
            #expect(granted.deadline > granted.baseDeadline)
            switch scenario {
            case "pause":
                m.updateBattery(info(77, false), plugChanged: false)
                #expect(m.battery?.chargingEstimateText(enabled: true) == nil)
            case "preference":
                p.showTimeToFull = false
                m.chargingPreferencesChanged()
            case "hover":
                m.hoverBegan()
                #expect(m.state == .expanded)
            case "disconnect":
                m.updateBattery(info(77, false, false), plugChanged: true)
                #expect(m.state == .collapsed)
                #expect(m.batteryPeekTiming == nil)
                continue
            default:
                m.updateBattery(info(100, false, true, charged: true), plugChanged: false)
                #expect(m.peekKind == .fullyCharged)
                #expect(m.batteryPeekTiming?.waitingForFirstEstimate == false)
                #expect(m.batteryPeekTiming?.deadline == m.batteryPeekTiming?.baseDeadline)
                continue
            }
            #expect(m.batteryPeekTiming?.deadline == granted.baseDeadline)
            #expect(m.batteryPeekTiming?.waitingForFirstEstimate == false)
        }
    }

    @Test func withdrawingGraceAfterBaseExpiryFinishesImmediatelyAndNeverReopens() async throws {
        let p = preferences()
        p.peekDuration = 0.2
        p.showTimeToFull = true
        let m = NotchModel(prefs: p)
        m.updateBattery(info(77, false, false), plugChanged: false)
        m.updateBattery(info(77), plugChanged: true)
        var resolved = info(77)
        resolved.minutesToFull = 77
        m.updateBattery(resolved, plugChanged: false)
        let granted = try #require(m.batteryPeekTiming)
        try await sleepUntil(granted.baseDeadline)
        #expect(m.chargingBannerVisible)
        p.showTimeToFull = false
        m.chargingPreferencesChanged()
        #expect(m.state == .collapsed)
        #expect(m.batteryPeekTiming == nil)
        p.showTimeToFull = true
        m.chargingPreferencesChanged()
        m.updateBattery(info(77), plugChanged: false)
        m.updateBattery(resolved, plugChanged: false)
        #expect(m.state == .collapsed)
    }

    @Test func replacedGraceCannotExpireNewerAlert() async throws {
        let p = preferences()
        p.peekDuration = 0.25
        p.showTimeToFull = true
        let m = NotchModel(prefs: p)
        m.updateBattery(info(77, false, false), plugChanged: false)
        m.updateBattery(info(77), plugChanged: true)
        var resolved = info(77)
        resolved.minutesToFull = 77
        m.updateBattery(resolved, plugChanged: false)
        let old = try #require(m.batteryPeekTiming)
        #expect(old.deadline > old.baseDeadline)
        m.updateBattery(info(77, false, false), plugChanged: true)
        p.peekDuration = 2.5
        m.updateBattery(resolved, plugChanged: true)
        let newer = try #require(m.batteryPeekTiming)
        #expect(newer.deadline > old.deadline)
        #expect(newer.deadline == newer.baseDeadline)
        try await sleepUntil(old.deadline)
        #expect(m.chargingBannerVisible)
        try await sleepUntil(newer.deadline)
        #expect(m.state == .collapsed)
    }

    @Test func reentrantGeometryReplacementKeepsNewTimer() throws {
        let p = preferences()
        p.peekDuration = 0.35
        p.expandedCharging = true
        let m = NotchModel(prefs: p)
        var replaced = false
        m.chargingGeometryChanged = {
            guard !replaced else { return }
            replaced = true
            p.peekDuration = 2
            m.showPeek(.fullyCharged)
        }
        defer { m.chargingGeometryChanged = nil }
        m.battery = info(77)
        m.showPeek(.charging)
        #expect(replaced)
        #expect(m.peekKind == .fullyCharged)
        let timing = try #require(m.batteryPeekTiming)
        #expect(timing.deadline > DispatchTime.now() + 1)
        #expect(!timing.waitingForFirstEstimate)
    }

    #if NOTCHWHO_EXTENSION
    @Test func notchWhoTakesPriorityOverGrace() throws {
        let p = preferences()
        p.peekDuration = 0.35
        p.showTimeToFull = true
        let m = NotchModel(prefs: p, extensions: makeTestHost().0)
        m.updateBattery(info(77, false, false), plugChanged: false)
        m.updateBattery(info(77), plugChanged: true)
        var resolved = info(77)
        resolved.minutesToFull = 77
        m.updateBattery(resolved, plugChanged: false)
        #expect(try #require(m.batteryPeekTiming).waitingForFirstEstimate == false)
        m.notchWhoPhaseChanged(.searching)
        #expect(m.batteryPeekTiming == nil)
        m.updateBattery(info(77), plugChanged: false)
        m.updateBattery(resolved, plugChanged: false)
        #expect(m.peekKind == .notchWho(.searching))
        #expect(m.batteryPeekTiming == nil)
        m.notchWhoPhaseChanged(.idle)
        #expect(m.state == .collapsed)
    }
    #endif

    /// Compare color ratios rather than absolute intensity so edge anti-aliasing
    /// cannot disguise an incorrect hue or confuse the white bolt with fill.
    private func matchesTint(_ color: NSColor, _ tint: BatteryTint) -> Bool {
        guard let c = color.usingColorSpace(.deviceRGB),
              let expected = NSColor(srgbRed: tint.red, green: tint.green, blue: tint.blue, alpha: 1).usingColorSpace(.deviceRGB) else { return false }
        let peak = max(c.redComponent, c.greenComponent, c.blueComponent)
        let ref = max(expected.redComponent, expected.greenComponent, expected.blueComponent)
        guard peak > 0.20 && ref > 0 else { return false }
        return abs(c.redComponent / peak - expected.redComponent / ref) < 0.14
            && abs(c.greenComponent / peak - expected.greenComponent / ref) < 0.14
            && abs(c.blueComponent / peak - expected.blueComponent / ref) < 0.14
    }

    @Test func semanticOffAndUnknownTintStayTruthful() throws {
        let p = preferences()
        p.dynamicBatteryColors = false
        for (name, battery, expected) in [
            ("charging", info(77), BatteryTint.charging),
            ("full", info(100, false, true, charged: true), .charging),
            ("low", info(15, false, false), .low),
            ("paused", info(77, false), .neutral),
            ("on-battery", info(77, false, false), .neutral),
            ("unavailable", BatteryInfo.decode(nil, lowPowerMode: false), .neutral),
            ("no-battery", BatteryInfo.decode([], lowPowerMode: false), .neutral)
        ] {
            #expect(BatteryTint.resolved(info: battery, dynamicColors: false, lowThreshold: 20) == expected)
            if battery.reportedPercent == nil {
                #expect(BatteryTint.resolved(info: battery, dynamicColors: true, lowThreshold: 20) == .neutral)
            }
            let renderer = ImageRenderer(content: DynamicBatteryView(info: battery, prefs: p, visible: false, compactBanner: true)
                .foregroundStyle(.white).background(.black))
            renderer.scale = 4
            let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            // Top/bottom edges exclude the proportional fill and symbol.
            let samples = (16..<80).flatMap { x in
                [1, 2, bitmap.pixelsHigh - 2, bitmap.pixelsHigh - 3].compactMap { y in bitmap.colorAt(x: x, y: y) }
            }
            #expect(samples.filter { matchesTint($0, expected) }.count > 30, "Expected semantic border for \(name)")
            let tip = try #require(bitmap.colorAt(x: bitmap.pixelsWide - 3, y: bitmap.pixelsHigh / 2))
            #expect(matchesTint(tip, expected))
            if battery.reportedPercent == nil {
                let interior = (8..<88).flatMap { x in (8..<44).compactMap { y in bitmap.colorAt(x: x, y: y) } }
                #expect(interior.filter { matchesTint($0, .neutral) }.isEmpty)
            }
        }
    }

    @Test func dynamicPaletteMatchesStrokeTipAndProportionalFillAtEveryIconSize() throws {
        let p = preferences()
        p.dynamicBatteryColors = true
        let scale: CGFloat = 8
        let variants: [(String, Bool, Bool, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
            ("full", false, false, 36, 18, 3, 2, 2),
            ("banner", false, true, 24, 13, 2, 1, 1.5),
            ("wing", true, false, 18, 10, 1.5, 1, 1.5)
        ]
        for (name, compact, banner, body, height, pad, gap, tipWidth) in variants {
            for percent in [0, 1, 15, 20, 40, 60, 77, 100] {
                let battery = info(percent)
                let target = BatteryTint.resolved(info: battery, dynamicColors: true, lowThreshold: p.lowBatteryThreshold)
                let palette = BatteryPalette.rgb(Double(percent))
                #expect(abs(target.red - palette.0) < 0.000001)
                #expect(abs(target.green - palette.1) < 0.000001)
                #expect(abs(target.blue - palette.2) < 0.000001)
                let renderer = ImageRenderer(content: DynamicBatteryView(info: battery, prefs: p, visible: false,
                    compact: compact, compactBanner: banner).foregroundStyle(.white).background(.black))
                renderer.scale = scale
                let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
                #expect(bitmap.pixelsWide == Int((body + gap + tipWidth) * scale))
                #expect(bitmap.pixelsHigh == Int(height * scale))

                // Independent regions: top stroke, terminal center, and
                // proportional interior. White bolt pixels fail the hue test.
                let strokePixels = (Int(body * scale * 0.30)..<Int(body * scale * 0.70)).flatMap { x in
                    (1..<Int(scale * 0.75)).compactMap { y in bitmap.colorAt(x: x, y: y) }
                }
                #expect(strokePixels.filter { matchesTint($0, target) }.count > 20, "\(name) \(percent)% stroke")
                let tipX = Int((body + gap + tipWidth / 2) * scale)
                let tip = try #require(bitmap.colorAt(x: tipX, y: bitmap.pixelsHigh / 2))
                #expect(matchesTint(tip, target), "\(name) \(percent)% terminal")

                let left = Int(pad * scale)
                let right = Int((body - pad) * scale)
                let top = Int(pad * scale)
                let bottom = Int((height - pad) * scale)
                let matching = (top..<bottom).map { y in
                    (left..<right).filter { x in
                        guard let c = bitmap.colorAt(x: x, y: y) else { return false }
                        return matchesTint(c, target)
                    }
                }
                let widest = try #require(matching.max(by: { $0.count < $1.count }))
                let expectedFill = (body - 2 * pad) * scale * CGFloat(percent) / 100
                if percent == 0 { #expect(widest.isEmpty, "\(name) empty zero fill") }
                else if percent == 1 { #expect(!widest.isEmpty, "\(name) visible 1% fill") }
                else {
                    #expect(CGFloat(widest.count) >= max(expectedFill * 0.6, expectedFill - 28), "\(name) \(percent)% proportional fill")
                }
                if let last = widest.last {
                    #expect(CGFloat(last) < CGFloat(left) + expectedFill + 3, "\(name) \(percent)% fill exceeds actual percentage")
                }

                if let output = ProcessInfo.processInfo.environment["NOTCHAKO_BATTERY_SNAPSHOTS"],
                   [0, 15, 40, 77, 100].contains(percent) {
                    let folder = URL(fileURLWithPath: output)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let data = try #require(bitmap.representation(using: .png, properties: [:]))
                    try data.write(to: folder.appendingPathComponent("palette-\(name)-\(percent).png"))
                }
            }
        }
    }

    @Test func settingsChargingPreviewUsesProductionBannerAndGraceWithoutRealMutation() async throws {
        let p = preferences()
        p.dynamicCharging = true
        p.showTimeToFull = true
        p.playfulChargingMessages = true
        p.peekDuration = 1.0
        p.keepBatteryWhileCharging = false
        let m = NotchModel(prefs: p)
        m.isSnapshot = true
        let actual = info(43, false, false)
        m.updateBattery(actual, plugChanged: false)
        m.state = .expanded
        m.page = .settings
        m.settingsTab = .alerts
        var geometryEvents = 0
        m.chargingGeometryChanged = { geometryEvents += 1 }
        #expect(m.previewChargingAnimation())
        #expect(m.state == .collapsed && m.page == .home)
        #expect(m.chargingPreviewBattery == nil)
        #expect(m.battery == actual && m.batteryPeekTiming == nil)
        // The actual Settings entry point gives the collapse its own time.
        try await Task.sleep(for: .milliseconds(420))
        #expect(m.state == .peek && m.isChargingPreviewActive && m.chargingBannerVisible)
        #expect(m.presentationBattery?.reportedPercent == 77)
        #expect(m.presentationBattery?.chargingEstimateText(enabled: true) == "Calculating…")
        #expect(m.size.height == m.notchSize.height + NotchModel.chargingBannerHeight)
        let pendingWidth = m.size.width
        let timing = try #require(m.chargingPreviewTiming)
        #expect(timing.waitingForFirstEstimate)
        #expect(m.battery == actual && m.batteryPeekTiming == nil)
        let pending = try #require(ImageRenderer(content: NotchView(model: m).frame(width: 760, height: 120)
            .background(Color(white: 0.22))).cgImage)
        try await sleepUntil(timing.baseDeadline)
        let granted = try #require(m.chargingPreviewTiming)
        #expect(granted.deadline > timing.baseDeadline)
        #expect(granted.deadline <= timing.baseDeadline + 1.5)
        #expect(!granted.waitingForFirstEstimate)
        #expect(m.presentationBattery?.chargingEstimateText(enabled: true) == "1h 17m until full")
        #expect(m.size.width > pendingWidth && m.size.width < 340)
        let simulated = try #require(m.chargingPreviewBattery)
        let layout = ChargingBannerLayout(info: simulated, prefs: p, expanded: p.expandedCharging)
        #expect(m.size.width == layout.shellWidth(hardwareWidth: m.notchSize.width,
                  edgeInset: NotchModel.edgeInset, maximumWidth: NotchModel.maxWidth))
        let resolved = try #require(ImageRenderer(content: NotchView(model: m).frame(width: 760, height: 120)
            .background(Color(white: 0.22))).cgImage)
        #expect(pending.width == resolved.width && pending.height == resolved.height)
        if let path = ProcessInfo.processInfo.environment["NOTCHAKO_BATTERY_SNAPSHOTS"] {
            let folder = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, image) in [("simulated-preview-pending", pending), ("simulated-preview-resolved", resolved)] {
                let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try data.write(to: folder.appendingPathComponent("\(name).png"))
            }
        }
        try await sleepUntil(granted.deadline)
        #expect(m.state == .collapsed && m.chargingPreviewBattery == nil)
        #expect(m.chargingPreviewTiming == nil && m.batteryPeekTiming == nil)
        #expect(m.battery == actual && m.presentationBattery == actual)
        #expect(geometryEvents >= 3)
        #expect(p.peekDuration == 1.0 && p.showTimeToFull)
    }

    @Test func previewNeverRetainsFixtureAndRespectsDisabledEstimate() async throws {
        let p = preferences()
        p.showTimeToFull = false
        p.playfulChargingMessages = false
        p.expandedCharging = false
        p.peekDuration = 0.2
        p.keepBatteryWhileCharging = true
        let m = NotchModel(prefs: p)
        let actual = info(46)
        m.updateBattery(actual, plugChanged: false)
        #expect(m.batteryPeekRetained && m.presentationBattery == actual)
        #expect(m.previewChargingAnimation())
        #expect(m.isChargingPreviewActive && !m.batteryPeekRetained)
        #expect(!m.chargingBannerVisible)
        #expect(m.chargingPreviewTiming?.waitingForFirstEstimate == false)
        var latest = info(47)
        latest.minutesToFull = 28
        m.updateBattery(latest, plugChanged: false)
        #expect(m.battery == latest && m.presentationBattery?.reportedPercent == 77)
        #expect(m.chargingPreviewBattery?.minutesToFull == nil)
        let timing = try #require(m.chargingPreviewTiming)
        try await sleepUntil(timing.deadline)
        #expect(m.chargingPreviewBattery == nil && m.chargingPreviewTiming == nil)
        #expect(m.batteryPeekRetained && m.state == .peek)
        #expect(m.presentationBattery == latest)
        #expect(m.size.height == m.notchSize.height)
        #expect(!p.showTimeToFull)
        #expect(m.batteryPeekTiming == nil)
    }

    @Test func realAlertsPreemptPreviewAndKeepActualMilestoneAccounting() throws {
        for scenario in ["plug", "full", "low", "milestone", "unavailable", "unplug"] {
            let p = preferences()
            p.chargingAlert = true
            p.fullChargeAlert = true
            p.lowBatteryAlert = true
            p.chargingMilestones = true
            p.peekDuration = 1
            let m = NotchModel(prefs: p)
            let initial = scenario == "plug" || scenario == "low" ? info(21, false, false) : info(74)
            m.updateBattery(initial, plugChanged: false)
            #expect(m.previewChargingAnimation())
            #expect(m.chargingPreviewBattery?.reportedPercent == 77)
            #expect(m.battery == initial && m.batteryPeekTiming == nil)
            let next: BatteryInfo
            switch scenario {
            case "plug": next = info(21)
            case "full": next = info(100, false, true, charged: true)
            case "low": next = info(19, false, false)
            case "milestone": next = info(75)
            case "unavailable": next = BatteryInfo.decode(nil, lowPowerMode: false)
            default: next = info(74, false, false)
            }
            m.updateBattery(next, plugChanged: scenario == "plug" || scenario == "unplug")
            #expect(m.chargingPreviewBattery == nil && m.chargingPreviewTiming == nil, "Scenario \(scenario)")
            #expect(m.battery == next && m.presentationBattery == next)
            if scenario == "unavailable" || scenario == "unplug" {
                #expect(m.state == .collapsed && m.batteryPeekTiming == nil)
            } else {
                #expect(m.state == .peek && m.batteryPeekTiming != nil)
                #expect(!m.previewChargingAnimation()) // cannot overwrite a real timed alert
            }
            if scenario == "full" { #expect(m.peekKind == .fullyCharged) }
            if scenario == "low" { #expect(m.peekKind == .lowBattery) }
        }
    }

    @Test func rapidPreviewRetriggerInvalidatesOldActivationAndEstimateWork() async throws {
        let p = preferences()
        p.peekDuration = 1
        p.showTimeToFull = true
        let m = NotchModel(prefs: p)
        let actual = info(48, false, false)
        m.updateBattery(actual, plugChanged: false)
        m.state = .expanded
        m.page = .settings
        #expect(m.previewChargingAnimation()) // delayed start
        #expect(m.previewChargingAnimation()) // immediate next preview, replaces pending work
        let first = try #require(m.chargingPreviewTiming)
        try await Task.sleep(for: .milliseconds(400))
        #expect(m.chargingPreviewTiming?.baseDeadline == first.baseDeadline)
        #expect(m.chargingPreviewBattery?.reportedPercent == 77)
        #expect(m.previewChargingAnimation()) // cancels first active ETA and finish
        let second = try #require(m.chargingPreviewTiming)
        #expect(second.baseDeadline > first.baseDeadline)
        // Even when the old resolution would execute, the new fixture is
        // still pending because its generation starts later.
        try await sleepUntil(first.baseDeadline, extra: 0.01)
        #expect(m.chargingPreviewTiming?.baseDeadline == second.baseDeadline)
        #expect(m.chargingPreviewBattery?.minutesToFull == nil)
        m.displaySleeping = true
        #expect(m.chargingPreviewBattery == nil && m.chargingPreviewTiming == nil)
        #expect(m.battery == actual && m.presentationBattery == actual)
        #expect(!m.previewChargingAnimation())
        m.displaySleeping = false
        try await sleepUntil(second.deadline)
        #expect(m.state == .collapsed && m.chargingPreviewBattery == nil)
    }

    @Test func previewHoverSleepAndPreferenceWithdrawalNeverLeakFixture() async throws {
        let p = preferences()
        p.showTimeToFull = true
        p.peekDuration = 0.35
        p.openDelay = 0
        p.hapticsEnabled = false
        p.soundsEnabled = false
        let m = NotchModel(prefs: p)
        let actual = info(55, false, false)
        m.updateBattery(actual, plugChanged: false)
        #expect(m.previewChargingAnimation())
        m.hoverBegan()
        #expect(m.state == .expanded && m.chargingPreviewBattery == nil)
        #expect(m.presentationBattery == actual && m.chargingPreviewTiming == nil)
        m.page = .settings
        #expect(m.previewChargingAnimation()) // delayed from settings
        m.displaySleeping = true
        m.displaySleeping = false
        try await Task.sleep(for: .milliseconds(430))
        #expect(m.chargingPreviewBattery == nil && m.chargingPreviewTiming == nil)
        #expect(m.state == .collapsed)
        #expect(m.previewChargingAnimation())
        p.showTimeToFull = false
        m.chargingPreferencesChanged()
        let timing = try #require(m.chargingPreviewTiming)
        #expect(!timing.waitingForFirstEstimate)
        try await sleepUntil(timing.deadline)
        #expect(m.chargingPreviewBattery == nil && m.presentationBattery == actual)
        #expect(m.batteryPeekTiming == nil)
    }

    #if NOTCHWHO_EXTENSION
    @Test func notchWhoPreemptsAndDeniesPreview() throws {
        let p = preferences()
        let m = NotchModel(prefs: p, extensions: makeTestHost().0)
        m.updateBattery(info(49, false, false), plugChanged: false)
        #expect(m.previewChargingAnimation())
        m.notchWhoPhaseChanged(.searching)
        #expect(m.chargingPreviewBattery == nil && m.chargingPreviewTiming == nil)
        #expect(m.peekKind == .notchWho(.searching))
        #expect(!m.previewChargingAnimation())
        m.notchWhoPhaseChanged(.idle)
        #expect(m.state == .collapsed)
        #expect(m.presentationBattery?.reportedPercent == 49)
    }
    #endif

    @Test func estimateCrossfadeIsFastScopedAndRespectsVisibilityAndReducedMotion() {
        let duration = ChargingPresentation.estimateTransitionDuration
        #expect((0.18...0.22).contains(duration))
        for label in ["Calculating…", "1h 17m until full", "1h 16m until full"] {
            #expect(ChargingPresentation.shouldAnimateEstimate(compactBanner: true, visible: true,
                    reduceMotion: false, dynamicCharging: true, lowPowerMode: false, estimate: label))
            #expect(!ChargingPresentation.shouldAnimateEstimate(compactBanner: true, visible: false,
                    reduceMotion: false, dynamicCharging: true, lowPowerMode: false, estimate: label))
            #expect(!ChargingPresentation.shouldAnimateEstimate(compactBanner: true, visible: true,
                    reduceMotion: true, dynamicCharging: true, lowPowerMode: false, estimate: label))
            #expect(!ChargingPresentation.shouldAnimateEstimate(compactBanner: true, visible: true,
                    reduceMotion: false, dynamicCharging: false, lowPowerMode: false, estimate: label))
            #expect(!ChargingPresentation.shouldAnimateEstimate(compactBanner: true, visible: true,
                    reduceMotion: false, dynamicCharging: true, lowPowerMode: true, estimate: label))
            #expect(!ChargingPresentation.shouldAnimateEstimate(compactBanner: false, visible: true,
                    reduceMotion: false, dynamicCharging: true, lowPowerMode: false, estimate: label))
        }
        #expect(!ChargingPresentation.shouldAnimateEstimate(compactBanner: true, visible: true,
                reduceMotion: false, dynamicCharging: true, lowPowerMode: false, estimate: nil))
    }

    @Test func chargingEtaBannerFitsVisibleGroupAndCentersWithOriginalInset() throws {
        let p = preferences()
        p.playfulChargingMessages = true
        p.expandedCharging = false
        let m = NotchModel(prefs: p)
        m.isSnapshot = true
        for notch in [CGSize(width: 175, height: 30), CGSize(width: 200, height: 34)] {
            m.notchSize = notch
            m.state = .peek
            for (name, percent, minutes, enabled, power) in [
                ("pending", 77, nil, true, false), ("actual", 77, 77, true, false),
                ("minute-tick", 77, 76, true, false), ("long", 77, 599, true, false),
                ("extreme", 77, Int.max, true, false), ("off", 77, 77, false, false),
                ("power-100", 100, 125, true, true), ("extreme-power-100", 100, Int.max, true, true)
            ] as [(String, Int, Int?, Bool, Bool)] {
                var value = info(percent)
                value.minutesToFull = minutes
                value.lowPowerMode = power
                m.battery = value
                p.showTimeToFull = enabled
                p.expandedCharging = power
                let layout = ChargingBannerLayout(info: value, prefs: p, expanded: power)
                let expectedWidth = layout.shellWidth(hardwareWidth: notch.width,
                    edgeInset: NotchModel.edgeInset, maximumWidth: NotchModel.maxWidth)
                #expect(m.chargingBannerVisible)
                #expect(m.size.width == expectedWidth)
                #expect(m.size.width >= notch.width && m.size.width <= NotchModel.maxWidth)
                if name == "actual" { #expect(m.size.width < 340) } // previously fixed at 420
                #expect(m.size.height == notch.height + NotchModel.chargingBannerHeight)
                let renderer = ImageRenderer(content: NotchView(model: m).frame(width: 760, height: 120)
                    .background(Color(white: 0.22)))
                let image = try #require(renderer.cgImage)
                let bitmap = NSBitmapImageRep(cgImage: image)
                var inkX: [Int] = []
                var greenOutlinePixels = 0
                var brightPercentagePixels = 0
                for x in 0..<bitmap.pixelsWide {
                    var visible = false
                    for y in 0..<bitmap.pixelsHigh {
                        guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                        if max(c.redComponent, c.greenComponent, c.blueComponent) > 0.48 { visible = true }
                        if c.greenComponent > c.redComponent + 0.20 && c.greenComponent > c.blueComponent + 0.15 {
                            greenOutlinePixels += 1
                        }
                        if c.redComponent > 0.8 && c.greenComponent > 0.8 && c.blueComponent > 0.8 { brightPercentagePixels += 1 }
                    }
                    if visible { inkX.append(x) }
                }
                let first = try #require(inkX.first)
                let last = try #require(inkX.last)
                // Pixel-space midpoint of the complete actually visible glyph
                // group (including both battery and ETA), not a logical frame.
                #expect(abs(Double(first + last + 1) / 2 - Double(bitmap.pixelsWide) / 2) <= 4,
                        "Banner \(name) margins differ: \(first) / \(bitmap.pixelsWide - last - 1)")
                let leftMargin = Double(first) - (760 - m.size.width) / 2
                let rightMargin = (760 + m.size.width) / 2 - Double(last + 1)
                #expect(leftMargin >= 13 && rightMargin >= 13,
                        "Ink clips original padding for \(name): \(leftMargin)/\(rightMargin)")
                // Wider hardware can impose more than the natural inset.
                // Otherwise verify actual rendered pixels, not only math.
                if expectedWidth > notch.width {
                    #expect(leftMargin <= 20 && rightMargin <= 20,
                            "Unexpected dead space for \(name): \(leftMargin)/\(rightMargin)")
                }
                #expect(abs(leftMargin - rightMargin) <= 4)
                #expect(greenOutlinePixels > 15)
                #expect(brightPercentagePixels > 20)
                if enabled {
                    let etaInk = (last - 45...last).flatMap { x in
                        (0..<bitmap.pixelsHigh).compactMap { y in bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) }
                    }.filter { c in c.redComponent > 0.48 && abs(c.redComponent - c.greenComponent) < 0.1 }
                    #expect(etaInk.count > 15)
                }
                if let output = ProcessInfo.processInfo.environment["NOTCHAKO_BATTERY_SNAPSHOTS"] {
                    let folder = URL(fileURLWithPath: output)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let data = try #require(bitmap.representation(using: .png, properties: [:]))
                    try data.write(to: folder.appendingPathComponent("eta-\(name)-\(Int(notch.width))x\(Int(notch.height)).png"))
                }
            }
        }
    }

    @Test func notificationsAreDeduplicatedAndLifecycleIsRepeatable() {
        let monitor = BatteryMonitor()
        var updates = 0, connections = 0
        monitor.onChange = { _, changed in updates += 1; if changed { connections += 1 } }
        monitor.accept(info(45, false, false))
        for _ in 0..<1000 { monitor.accept(info(45, false, false)) }
        #expect(updates == 1)
        monitor.accept(info(45))
        #expect(updates == 2 && connections == 1)
        monitor.stop()
        monitor.start(); monitor.start(); monitor.stop(); monitor.stop()
    }
    @Test func milestonesDoNotRepeatOnFluctuations() {
        var tracker = ChargingMilestones()
        var previous = info(24)
        #expect(tracker.update(previous: nil, current: previous) == nil)
        var notifications: [Int] = []
        for p in [25, 24, 25, 50, 49, 50, 75, 80, 90, 100] {
            let next = info(p)
            if let crossed = tracker.update(previous: previous, current: next) { notifications.append(crossed) }
            previous = next
        }
        #expect(notifications == [25, 50, 75, 80, 90, 100])
        #expect(tracker.delivered == Set([25, 50, 75, 80, 90, 100]))
        _ = tracker.update(previous: previous, current: info(99, false, false))
        #expect(tracker.delivered.isEmpty)
    }
    @Test func etaOnlyGeometryReconcilesPauseAndResumeWithoutRenewingAlert() throws {
        let p = preferences()
        p.expandedCharging = false
        p.playfulChargingMessages = false
        p.showTimeToFull = true
        p.peekDuration = 2
        let m = NotchModel(prefs: p)
        m.updateBattery(info(77, false, false), plugChanged: false)
        m.updateBattery(info(77), plugChanged: true)
        #expect(m.chargingBannerVisible)
        let base = try #require(m.batteryPeekTiming).baseDeadline
        var sizes: [CGSize] = []
        m.chargingGeometryChanged = { [weak m] in if let m { sizes.append(m.size) } }
        defer { m.chargingGeometryChanged = nil }
        m.updateBattery(info(77, false), plugChanged: false)
        #expect(!m.chargingBannerVisible && m.state == .peek)
        #expect(m.batteryPeekTiming?.deadline == base)
        var resumed = info(77)
        resumed.minutesToFull = 77
        m.updateBattery(resumed, plugChanged: false)
        #expect(m.chargingBannerVisible)
        #expect(m.batteryPeekTiming?.deadline == base)
        #expect(m.batteryPeekTiming?.waitingForFirstEstimate == false)
        #expect(sizes.map(\.height) == [m.notchSize.height, m.notchSize.height + NotchModel.chargingBannerHeight])
    }

    @Test func previewResizeCallbackCanPreemptItWithRealAlertWithoutRevivingFixture() async throws {
        let p = preferences()
        p.peekDuration = 1.0
        p.showTimeToFull = true
        p.playfulChargingMessages = true
        let m = NotchModel(prefs: p)
        m.updateBattery(info(45, false, false), plugChanged: false)
        var preempted = false
        m.chargingGeometryChanged = { [weak m] in
            guard let m, !preempted, m.chargingPreviewBattery?.minutesToFull == 77 else { return }
            preempted = true
            m.updateBattery(info(45), plugChanged: true)
        }
        defer { m.chargingGeometryChanged = nil }
        #expect(m.previewChargingAnimation())
        let previewBase = try #require(m.chargingPreviewTiming).baseDeadline
        try await sleepUntil(previewBase)
        #expect(preempted)
        #expect(m.chargingPreviewTiming == nil && m.chargingPreviewBattery == nil)
        #expect(m.battery?.reportedPercent == 45 && m.presentationBattery == m.battery)
        #expect(m.batteryPeekTiming != nil && m.state == .peek)
    }

    @Test func chargingBannerNeverShrinksUnderPhysicalHardwareAndCapsPanelWidth() {
        let p = preferences()
        p.expandedCharging = true
        p.playfulChargingMessages = false
        p.showTimeToFull = false
        let layout = ChargingBannerLayout(info: info(77), prefs: p, expanded: true)
        #expect(layout.shellWidth(hardwareWidth: 250, edgeInset: NotchModel.edgeInset,
                                 maximumWidth: NotchModel.maxWidth) == 250)
        #expect(layout.shellWidth(hardwareWidth: 720, edgeInset: NotchModel.edgeInset,
                                 maximumWidth: NotchModel.maxWidth) == 720)
        #expect(layout.shellWidth(hardwareWidth: 760, edgeInset: NotchModel.edgeInset,
                                 maximumWidth: NotchModel.maxWidth) == NotchModel.maxWidth)
    }

    @Test func playfulCompactBannerFoldsToNarrowPersistentWings() throws {
        let p = preferences()
        p.playfulChargingMessages = true
        p.keepBatteryWhileCharging = true
        p.expandedCharging = false
        p.showTimeToFull = false // this existing fixture isolates playful-copy layout
        let m = NotchModel(prefs: p)
        m.isSnapshot = true
        for notch in [CGSize(width: 175, height: 30), CGSize(width: 200, height: 34)] {
            m.notchSize = notch
            m.updateBattery(info(64, false, false), plugChanged: false)
            m.updateBattery(info(64), plugChanged: true)
            #expect(m.chargingBannerVisible && !m.batteryPeekRetained)
            #expect(m.size.height == notch.height + 28)
            let layout = ChargingBannerLayout(info: info(64), prefs: p, expanded: false)
            #expect(m.size.width == layout.shellWidth(hardwareWidth: notch.width,
                      edgeInset: NotchModel.edgeInset, maximumWidth: NotchModel.maxWidth))
            #expect(m.battery?.status(playful: true) == "We're getting there.")
            let banner = ImageRenderer(content: NotchView(model: m).frame(width: 760, height: 120).background(Color(white: 0.22)))
            let bannerImage = try #require(banner.cgImage)
            #expect(bannerImage.width == 760)
            m.finishBatteryPresentation()
            #expect(m.state == .peek && m.batteryPeekRetained)
            #expect(!m.chargingBannerVisible)
            #expect(m.size.height == notch.height)
            #expect(m.size.width == notch.width + NotchModel.chargingWingWidth)
            let wings = ImageRenderer(content: NotchView(model: m).frame(width: 760, height: 120).background(Color(white: 0.22)))
            let wingsImage = try #require(wings.cgImage)
            #expect(wingsImage.width == 760)
            // The right wing must contain visible white percentage digits on
            // black instead of inheriting the desktop's light-appearance text.
            let bitmap = NSBitmapImageRep(cgImage: wingsImage)
            let rightWingCenter = Int(380 + notch.width / 2 + NotchModel.chargingWingWidth / 4)
            let visibleDigits = (rightWingCenter - 18...rightWingCenter + 18).flatMap { x in
                (0..<bitmap.pixelsHigh).map { y in bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) }
            }.compactMap { $0 }.filter { $0.redComponent > 0.7 && $0.greenComponent > 0.7 && $0.blueComponent > 0.7 }
            #expect(visibleDigits.count > 20)
            if let output = ProcessInfo.processInfo.environment["NOTCHAKO_BATTERY_SNAPSHOTS"] {
                let folder = URL(fileURLWithPath: output)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for (name, image) in [("banner", bannerImage), ("wings", wingsImage)] {
                    let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                    try data.write(to: folder.appendingPathComponent("\(name)-\(Int(notch.width))x\(Int(notch.height)).png"))
                }
            }
        }
        p.keepBatteryWhileCharging = false
        m.chargingPreferencesChanged()
        let idleImage = try #require(ImageRenderer(content: NotchView(model: m).frame(width: 760, height: 120).background(Color(white: 0.22))).cgImage)
        #expect(m.state == .collapsed)
        #expect(m.size == m.notchSize)
        p.expandedCharging = true
        p.showTimeToFull = true
        var detailed = info(100)
        detailed.minutesToFull = 125
        detailed.lowPowerMode = true
        m.updateBattery(info(100, false, false), plugChanged: true)
        m.updateBattery(detailed, plugChanged: true)
        #expect(m.state == .collapsed && m.batteryPeekTiming == nil)
        // Native geometry stress fixture only: a *real* reported 100% now
        // folds rather than starting a charging alert. Render the isolated
        // 100% row here to preserve the width/typography regression evidence.
        m.state = .peek
        #expect(m.chargingBannerVisible)
        #expect(m.size.height == m.notchSize.height + 28)
        let detailedLayout = ChargingBannerLayout(info: detailed, prefs: p, expanded: true)
        #expect(m.size.width == detailedLayout.shellWidth(hardwareWidth: m.notchSize.width,
                  edgeInset: NotchModel.edgeInset, maximumWidth: NotchModel.maxWidth))
        let detailsImage = try #require(ImageRenderer(content: NotchView(model: m).frame(width: 760, height: 120).background(Color(white: 0.22))).cgImage)
        if let output = ProcessInfo.processInfo.environment["NOTCHAKO_BATTERY_SNAPSHOTS"] {
            let folder = URL(fileURLWithPath: output)
            for (name, image) in [("idle", idleImage), ("details", detailsImage)] {
                let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try data.write(to: folder.appendingPathComponent("\(name).png"))
            }
        }
    }

    private func musicTestModel(_ prefs: Preferences) -> NotchModel {
        #if EXTENSION_HOST
        NotchModel(prefs: prefs, extensions: makeTestHost().0)
        #else
        NotchModel(prefs: prefs)
        #endif
    }

    private func syntheticMusic(playing: Bool) -> NowPlayingInfo {
        NowPlayingInfo(title: "Test activity", artist: "Synthetic", album: "", bundleID: "example.synthetic",
                       appBundleID: "example.synthetic", playing: playing, rate: playing ? 1 : 0,
                       duration: 120, elapsed: 10, timestamp: nil, shuffleMode: nil, repeatMode: nil,
                       supportedCommands: [])
    }

    private func captureMusicPriorityFixture(_ model: NotchModel, _ name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["NOTCHAKO_BATTERY_SNAPSHOTS"] else { return }
        let priorSnapshot = model.isSnapshot
        model.isSnapshot = true
        defer { model.isSnapshot = priorSnapshot }
        let renderer = ImageRenderer(content: NotchView(model: model).frame(width: 760, height: 120)
            .background(Color(white: 0.22)))
        let image = try #require(renderer.cgImage)
        let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let folder = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent("priority-\(name).png"))
    }

    @Test func musicTakesChargingOwnershipAndRestoresCurrentActualWings() async throws {
        let p = preferences()
        p.keepBatteryWhileCharging = true
        p.chargingMilestones = true
        p.peekDuration = 0.25
        let m = musicTestModel(p)
        m.updateBattery(info(74, false, false), plugChanged: false)
        m.updateBattery(info(74), plugChanged: true)
        #expect(m.state == .peek && m.batteryPeekTiming != nil)
        let oldDeadline = try #require(m.batteryPeekTiming).deadline
        try captureMusicPriorityFixture(m, "charging")
        m.startMusicPreview(syntheticMusic(playing: true), artwork: nil)
        #expect(m.musicActive && m.state == .collapsed && m.batteryPeekTiming == nil)
        #expect(!m.batteryPeekRetained && !m.chargingBannerVisible)
        #expect(m.size.width == m.notchSize.width + 2 * (m.notchSize.height + 6))
        try captureMusicPriorityFixture(m, "music")
        m.updateBattery(info(75), plugChanged: false) // consumed milestone
        m.updateBattery(info(82), plugChanged: false)
        #expect(m.state == .collapsed && m.batteryPeekTiming == nil)
        m.startMusicPreview(syntheticMusic(playing: false), artwork: nil)
        #expect(!m.musicActive && m.state == .peek && m.batteryPeekRetained)
        #expect(m.presentationBattery?.reportedPercent == 82)
        #expect(m.size.height == m.notchSize.height && !m.chargingBannerVisible)
        #expect(m.batteryPeekTiming == nil)
        try captureMusicPriorityFixture(m, "paused-restored")
        try await sleepUntil(oldDeadline)
        #expect(m.state == .peek && m.batteryPeekRetained) // obsolete timer cannot close restored state
        m.startMusicPreview(syntheticMusic(playing: true), artwork: nil) // retained → waves
        #expect(m.state == .collapsed && m.musicActive && !m.batteryPeekRetained)
        m.startMusicPreview(nil, artwork: nil) // stopped, not merely paused
        #expect(!m.musicActive && m.batteryPeekRetained && m.state == .peek)
    }

    @Test func musicSuppressesPlugMilestoneAndFullWithoutReplay() throws {
        let p = preferences()
        p.keepBatteryWhileCharging = true
        p.chargingAlert = true
        p.chargingMilestones = true
        p.fullChargeAlert = true
        let m = musicTestModel(p)
        m.updateBattery(info(49, false, false), plugChanged: false)
        m.startMusicPreview(syntheticMusic(playing: true), artwork: nil)
        m.updateBattery(info(49), plugChanged: true)
        for percent in [50, 75, 80, 90, 99, 100] {
            m.updateBattery(info(percent), plugChanged: false)
            #expect(m.battery?.reportedPercent == percent)
            #expect(m.state == .collapsed && m.musicActive && m.batteryPeekTiming == nil && !m.batteryPeekRetained)
        }
        #expect(m.battery?.state == .charging) // reported 100 is not confirmed full
        try captureMusicPriorityFixture(m, "music-reported-100")
        m.updateBattery(info(100, false, true, charged: true), plugChanged: false)
        #expect(m.battery?.state == .fullyCharged && m.state == .collapsed && m.musicActive)
        m.startMusicPreview(nil, artwork: nil)
        #expect(m.state == .collapsed && !m.musicActive)
        #expect(m.batteryPeekTiming == nil && !m.batteryPeekRetained && m.size == m.notchSize)
        m.updateBattery(info(99, false), plugChanged: false)
        m.updateBattery(info(100, false, true, charged: true), plugChanged: false)
        #expect(m.state == .collapsed && m.batteryPeekTiming == nil) // same connection, already consumed
    }

    @Test func reportedHundredFoldsRetainedOrTimedWithoutClaimingFull() throws {
        for startRetained in [false, true] {
            let p = preferences()
            p.keepBatteryWhileCharging = true
            p.chargingAlert = true
            p.chargingMilestones = true
            p.fullChargeAlert = true
            let m = musicTestModel(p)
            if startRetained {
                m.updateBattery(info(99), plugChanged: false)
                #expect(m.batteryPeekRetained)
            } else {
                m.updateBattery(info(99, false, false), plugChanged: false)
                m.updateBattery(info(99), plugChanged: true)
                #expect(m.batteryPeekTiming != nil)
            }
            m.updateBattery(info(100), plugChanged: false)
            #expect(m.battery?.state == .charging && m.battery?.reportedPercent == 100)
            #expect(m.state == .collapsed && m.size == m.notchSize)
            #expect(!m.batteryPeekRetained && m.batteryPeekTiming == nil)
            try captureMusicPriorityFixture(m, "reported-100")
            m.chargingPreferencesChanged()
            #expect(m.state == .collapsed)
            m.updateBattery(info(100, false, true, charged: true), plugChanged: false)
            #expect(m.state == .peek && m.peekKind == .fullyCharged && m.batteryPeekTiming != nil)
            #expect(!m.batteryPeekRetained)
            try captureMusicPriorityFixture(m, "confirmed-full-alert")
            m.finishBatteryPresentation()
            #expect(m.state == .collapsed && m.batteryPeekTiming == nil)
            try captureMusicPriorityFixture(m, "confirmed-full-folded")
            m.updateBattery(info(100, false, false), plugChanged: true)
            m.updateBattery(info(100), plugChanged: true)
            #expect(m.state == .collapsed && m.batteryPeekTiming == nil)
        }
        let p = preferences()
        p.keepBatteryWhileCharging = true
        let m = musicTestModel(p)
        m.updateBattery(info(100), plugChanged: false)
        #expect(m.state == .collapsed && !m.batteryPeekRetained)
        #expect(m.previewChargingAnimation()) // explicit simulated 77% still allowed
    }

    @Test func lowUnpluggedWarningCanBrieflyPreemptMusicButPlugNeverLeavesStaleWarning() {
        let p = preferences()
        p.keepBatteryWhileCharging = true
        p.lowBatteryAlert = true
        p.lowBatteryThreshold = 20
        let m = musicTestModel(p)
        m.updateBattery(info(21, false, false), plugChanged: false)
        m.startMusicPreview(syntheticMusic(playing: true), artwork: nil)
        m.updateBattery(info(19, false, false), plugChanged: false)
        #expect(m.state == .peek && m.peekKind == .lowBattery && m.musicActive)
        #expect(m.batteryPeekTiming != nil)
        m.finishBatteryPresentation()
        #expect(m.state == .collapsed && m.musicActive && m.batteryPeekTiming == nil)
        m.updateBattery(info(21, false, false), plugChanged: false)
        m.updateBattery(info(19, false, false), plugChanged: false)
        #expect(m.state == .peek && m.peekKind == .lowBattery)
        m.updateBattery(info(19), plugChanged: true)
        #expect(m.state == .collapsed && m.musicActive && m.batteryPeekTiming == nil)
        m.startMusicPreview(nil, artwork: nil)
        #expect(m.state == .peek && m.batteryPeekRetained && m.presentationBattery?.reportedPercent == 19)
    }

    @Test func musicStartPreservesActiveLowWarningButClosesConfirmedFullWarning() throws {
        let p = preferences()
        p.lowBatteryAlert = true
        p.lowBatteryThreshold = 20
        p.fullChargeAlert = true
        p.peekDuration = 2
        let m = musicTestModel(p)
        m.updateBattery(info(21, false, false), plugChanged: false)
        m.updateBattery(info(19, false, false), plugChanged: false)
        let lowDeadline = try #require(m.batteryPeekTiming).deadline
        m.startMusicPreview(syntheticMusic(playing: true), artwork: nil)
        #expect(m.state == .peek && m.peekKind == .lowBattery && m.musicActive)
        #expect(m.batteryPeekTiming?.deadline == lowDeadline)
        m.finishBatteryPresentation()
        #expect(m.state == .collapsed && m.musicActive)
        m.startMusicPreview(nil, artwork: nil)
        m.updateBattery(info(99), plugChanged: true)
        m.updateBattery(info(100, false, true, charged: true), plugChanged: false)
        #expect(m.state == .peek && m.peekKind == .fullyCharged && m.batteryPeekTiming != nil)
        m.startMusicPreview(syntheticMusic(playing: true), artwork: nil)
        #expect(m.state == .collapsed && m.musicActive && m.batteryPeekTiming == nil)
        m.startMusicPreview(nil, artwork: nil)
        #expect(m.state == .collapsed && !m.musicActive && m.batteryPeekTiming == nil)
    }

    @Test func sleepingMusicStopAtReportedHundredNeverRetainsOnWake() {
        let p = preferences()
        p.keepBatteryWhileCharging = true
        let m = musicTestModel(p)
        m.updateBattery(info(98), plugChanged: false)
        #expect(m.batteryPeekRetained)
        m.displaySleeping = true
        m.startMusicPreview(syntheticMusic(playing: true), artwork: nil)
        m.updateBattery(info(100), plugChanged: false)
        m.startMusicPreview(nil, artwork: nil)
        #expect(m.state == .collapsed && !m.batteryPeekRetained)
        m.displaySleeping = false
        m.chargingPreferencesChanged()
        #expect(m.state == .collapsed && m.size == m.notchSize && m.batteryPeekTiming == nil)
    }

    @Test func musicHiddenAndDisabledPreferencesYieldToCurrentCharging() {
        let p = preferences()
        p.keepBatteryWhileCharging = true
        p.showMusicActivity = false
        let m = musicTestModel(p)
        m.updateBattery(info(60), plugChanged: false)
        m.startMusicPreview(syntheticMusic(playing: true), artwork: nil)
        #expect(!m.musicActive && m.batteryPeekRetained)
        p.showMusicActivity = true
        m.musicChanged()
        #expect(m.musicActive && m.state == .collapsed)
        p.showMusicActivity = false
        m.musicChanged()
        #expect(!m.musicActive && m.batteryPeekRetained)
        p.showMusicActivity = true
        p.showNowPlaying = false
        m.musicChanged()
        #expect(!m.musicActive && m.batteryPeekRetained)
        p.showNowPlaying = true
        m.musicChanged()
        #expect(m.musicActive && m.state == .collapsed)
        p.keepBatteryWhileCharging = false
        m.chargingPreferencesChanged()
        m.startMusicPreview(nil, artwork: nil)
        #expect(!m.musicActive && m.state == .collapsed && m.batteryPeekTiming == nil)
    }

    @Test func musicStopDoesNotRestoreIneligibleBatteryAndDoesNotCloseUtility() {
        for state in [info(80, false), info(80, false, false), info(100),
                      BatteryInfo.decode(nil, lowPowerMode: false)] {
            let p = preferences()
            p.keepBatteryWhileCharging = true
            let m = musicTestModel(p)
            m.updateBattery(info(60), plugChanged: false)
            m.startMusicPreview(syntheticMusic(playing: true), artwork: nil)
            m.updateBattery(state, plugChanged: !state.isPluggedIn)
            m.startMusicPreview(nil, artwork: nil)
            #expect(m.state == .collapsed && m.size == m.notchSize && !m.batteryPeekRetained)
        }
        let p = preferences()
        p.keepBatteryWhileCharging = true
        let m = musicTestModel(p)
        m.updateBattery(info(60, false, false), plugChanged: false)
        m.updateBattery(info(60), plugChanged: true)
        m.state = .expanded
        m.page = .settings
        m.startMusicPreview(syntheticMusic(playing: true), artwork: nil)
        #expect(m.state == .expanded && m.page == .settings && m.batteryPeekTiming == nil)
        m.startMusicPreview(nil, artwork: nil)
        #expect(m.state == .expanded && m.page == .settings && m.batteryPeekRetained)
        m.clickedOutside()
        #expect(m.state == .peek && m.batteryPeekRetained && !m.chargingBannerVisible)
    }

    @Test func musicPreemptsAndDeniesBothActiveAndPendingChargingPreview() async throws {
        let p = preferences()
        p.keepBatteryWhileCharging = true
        p.peekDuration = 0.5
        let m = musicTestModel(p)
        m.updateBattery(info(61), plugChanged: false)
        #expect(m.previewChargingAnimation())
        #expect(m.isChargingPreviewActive)
        m.startMusicPreview(syntheticMusic(playing: true), artwork: nil)
        #expect(!m.isChargingPreviewActive && m.chargingPreviewTiming == nil)
        #expect(m.state == .collapsed && m.musicActive && !m.previewChargingAnimation())
        m.startMusicPreview(nil, artwork: nil)
        #expect(m.batteryPeekRetained && m.presentationBattery?.reportedPercent == 61)
        m.state = .expanded
        m.page = .settings
        #expect(m.previewChargingAnimation()) // pending Settings contraction
        m.startMusicPreview(syntheticMusic(playing: true), artwork: nil)
        try await Task.sleep(for: .milliseconds(470))
        #expect(m.state == .collapsed && m.musicActive)
        #expect(m.chargingPreviewBattery == nil && m.chargingPreviewTiming == nil)
        #expect(m.presentationBattery?.reportedPercent == 61)
    }

    #if NOTCHWHO_EXTENSION
    @Test func musicPreservesNotchWhoAndDiscardsDeferredChargingOrFull() {
        for full in [false, true] {
            let p = preferences()
            p.keepBatteryWhileCharging = true
            p.fullChargeAlert = true
            let m = musicTestModel(p)
            m.updateBattery(full ? info(99) : info(49, false, false), plugChanged: false)
            m.notchWhoPhaseChanged(.searching)
            let next = full ? info(100, false, true, charged: true) : info(49)
            m.updateBattery(next, plugChanged: !full)
            #expect(m.peekKind == .notchWho(.searching))
            m.startMusicPreview(syntheticMusic(playing: true), artwork: nil)
            #expect(m.peekKind == .notchWho(.searching) && m.state == .peek)
            m.notchWhoPhaseChanged(.idle)
            #expect(m.state == .collapsed && m.musicActive && m.batteryPeekTiming == nil)
            m.startMusicPreview(nil, artwork: nil)
            #expect(m.batteryPeekRetained == !full)
            #expect(m.state == (full ? .collapsed : .peek))
        }
    }
    #endif

    @Test func timedAlertExpiresWhileExpandedWithoutResurrecting() async throws {
        for keep in [false, true] {
            let p = preferences()
            p.keepBatteryWhileCharging = keep
            p.expandedCharging = true
            p.playfulChargingMessages = true
            p.peekDuration = 0.1
            let m = NotchModel(prefs: p)
            m.updateBattery(info(64, false, false), plugChanged: false)
            m.updateBattery(info(64), plugChanged: true)
            m.state = .expanded
            m.page = .settings
            try await Task.sleep(for: .milliseconds(220))
            #expect(m.state == .expanded && m.page == .settings)
            #expect(m.batteryPeekRetained == keep)
            m.clickedOutside()
            #expect(m.state == (keep ? .peek : .collapsed))
            #expect(m.size.height == m.notchSize.height)
        }
    }

    @Test func automaticGeometryChangeReconcilesPointerWithoutPolling() {
        let p = preferences()
        p.expandedCharging = true
        p.keepBatteryWhileCharging = true
        let m = NotchModel(prefs: p)
        var heights: [CGFloat] = []
        m.chargingGeometryChanged = { heights.append(m.size.height) }
        m.updateBattery(info(64, false, false), plugChanged: false)
        m.updateBattery(info(64), plugChanged: true)
        for percent in 65...68 { m.updateBattery(info(percent), plugChanged: false) }
        m.finishBatteryPresentation()
        m.updateBattery(info(68, false, false), plugChanged: true)
        #expect(heights == [m.notchSize.height + 28, m.notchSize.height, m.notchSize.height])
    }

    @Test func savedDurationAndReplacementDeadlineAreIndependent() async throws {
        let p = preferences()
        p.peekDuration = 0.30
        p.expandedCharging = true
        let m = NotchModel(prefs: p)
        m.battery = info(64)
        m.showPeek(.charging)
        try await Task.sleep(for: .milliseconds(180))
        m.showPeek(.charging)
        try await Task.sleep(for: .milliseconds(160))
        #expect(m.state == .peek && m.chargingBannerVisible)
        try await Task.sleep(for: .milliseconds(220))
        #expect(m.state == .collapsed)
        #expect(p.peekDuration == 0.30)
    }

    @Test func firstReadingAndPreferenceToggleUseSideWingsWithoutBanner() {
        let p = preferences()
        p.keepBatteryWhileCharging = true
        p.expandedCharging = true
        let m = NotchModel(prefs: p)
        m.updateBattery(info(64), plugChanged: false)
        #expect(m.batteryPeekRetained && !m.chargingBannerVisible)
        #expect(m.size.height == m.notchSize.height)
        p.keepBatteryWhileCharging = false
        m.chargingPreferencesChanged()
        #expect(m.state == .collapsed)
        p.keepBatteryWhileCharging = true
        m.chargingPreferencesChanged()
        #expect(m.batteryPeekRetained)
        p.resetToDefaults()
        m.chargingPreferencesChanged()
        #expect(m.state == .collapsed)
    }

    #if NOTCHWHO_EXTENSION
    @Test func persistentBatteryReturnsAfterNotchWhoWithoutTransient() {
        let p = preferences()
        p.keepBatteryWhileCharging = true
        p.expandedCharging = true
        let m = NotchModel(prefs: p, extensions: makeTestHost().0)
        m.updateBattery(info(64), plugChanged: false)
        #expect(m.batteryPeekRetained)
        m.notchWhoPhaseChanged(.searching)
        #expect(!m.batteryPeekRetained && m.peekKind == .notchWho(.searching))
        m.notchWhoPhaseChanged(.idle)
        #expect(m.batteryPeekRetained && m.peekKind == .charging)
        #expect(m.size.height == m.notchSize.height)
    }
    #endif

    @Test func percentageChangesDoNotExpandAgainAndDisconnectRestores() {
        let m = NotchModel(prefs: preferences())
        m.updateBattery(info(44, false, false), plugChanged: false)
        m.updateBattery(info(45), plugChanged: true)
        #expect(m.state == .peek)
        let pulse = m.liquidPulse
        for p in [46, 47, 46, 48] { m.updateBattery(info(p), plugChanged: false) }
        #expect(m.liquidPulse == pulse)
        m.updateBattery(info(48, false, false), plugChanged: true)
        #expect(m.state == .collapsed)
        #expect(m.battery?.percent == 48)
    }
    @Test func completionUsesSystemFlagAndIsOncePerConnection() {
        let m = NotchModel(prefs: preferences())
        m.updateBattery(info(99), plugChanged: false)
        m.updateBattery(info(100), plugChanged: false)
        #expect(m.state == .collapsed)
        m.updateBattery(info(97, false, true, charged: true), plugChanged: false)
        #expect(m.peekKind == .fullyCharged && m.state == .peek)
        m.finishBatteryPresentation()
        m.updateBattery(info(96, false), plugChanged: false)
        m.updateBattery(info(97, false, true, charged: true), plugChanged: false)
        #expect(m.state == .collapsed)
    }
    @Test func retainedChargingEndsOnPauseAndSettingsPreserveOldKeys() {
        let p = preferences()
        p.keepBatteryWhileCharging = true
        let m = NotchModel(prefs: p)
        m.updateBattery(info(40, false, false), plugChanged: false)
        m.updateBattery(info(40), plugChanged: true)
        m.finishBatteryPresentation()
        #expect(m.state == .peek)
        m.updateBattery(info(40, false), plugChanged: false)
        #expect(m.state == .collapsed)
        #expect(!p.chargingMilestones && !p.playfulChargingMessages)
        p.animatedBatteryFill = false
        p.resetToDefaults()
        #expect(p.animatedBatteryFill && !p.keepBatteryWhileCharging)
    }
    @Test func batteryNeverReplacesExpandedUtility() {
        let m = NotchModel(prefs: preferences())
        m.state = .expanded; m.page = .shelf
        m.updateBattery(info(40, false, false), plugChanged: false)
        m.updateBattery(info(40), plugChanged: true)
        #expect(m.state == .expanded && m.page == .shelf)
    }
    @Test func longSessionAndRapidChangesRemainBounded() {
        let m = NotchModel(prefs: preferences())
        for index in 0..<10000 {
            m.updateBattery(info(index % 101, index % 3 == 0, index % 2 == 0), plugChanged: true)
        }
        #expect(m.battery?.reportedPercent != nil)
        #expect(m.size.width <= NotchModel.maxWidth)
    }
    @Test func paletteEndpointsAndContinuity() {
        for (p, hex) in BatteryPalette.stops {
            let c = BatteryPalette.rgb(p)
            #expect(abs(c.0 - Double((hex >> 16) & 255) / 255) < 0.000001)
            #expect(abs(c.1 - Double((hex >> 8) & 255) / 255) < 0.000001)
            #expect(abs(c.2 - Double(hex & 255) / 255) < 0.000001)
        }
        for p in 0..<100 {
            let a = BatteryPalette.rgb(Double(p)), b = BatteryPalette.rgb(Double(p) + 0.01)
            #expect(abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2) < 0.01)
        }
    }
    // Check actual rendered pixels, not just the decoded value: a full green
    // charging glyph at 15% must fail even when the numeric label is correct.
    @Test(arguments: [0, 15, 16, 50, 80, 100])
    func chargingIconRendersProportionalFill(_ percent: Int) throws {
        let p = preferences()
        p.dynamicBatteryColors = false
        for charging in [false, true] {
            for dynamic in [false, true] {
                p.dynamicCharging = dynamic
                let battery = info(percent, charging, charging)
                let target = BatteryTint.resolved(info: battery, dynamicColors: false, lowThreshold: p.lowBatteryThreshold)
                let renderer = ImageRenderer(content: DynamicBatteryView(info: battery, prefs: p, visible: false)
                    .foregroundStyle(.white).background(.black))
                renderer.scale = 4
                let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
                #expect(bitmap.pixelsWide == 160)
                #expect(bitmap.pixelsHigh == 72)
                // Scan interior rows excluding the outline; the green fill
                // has 30 points of available width (36 less two 3pt insets).
                let rows = (18...24).map { y in
                    (12..<132).filter { x in
                        guard let c = bitmap.colorAt(x: x, y: y) else { return false }
                        return matchesTint(c, target)
                    }
                }
                let widest = try #require(rows.max(by: { $0.count < $1.count }))
                let expected = 120.0 * Double(percent) / 100
                // The overlay bolt and rounded antialiasing can obscure a few
                // pixels; they must never extend the green fill to the right.
                #expect(Double(widest.count) <= expected + 2)
                #expect(Double(widest.count) >= max(expected * 0.6, expected - 18))
                if let last = widest.last { #expect(Double(last) < 12 + expected + 2) }
            }
        }
    }

    @Test func entranceRollDoesNotReplaceStaticOrUnavailablePercentage() throws {
        func render(_ value: BatteryInfo, animated: Bool) throws -> Data {
            let renderer = ImageRenderer(content: BatteryPercentage(info: value, animated: animated,
                                                                    width: nil, rollOnMount: true)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white).background(.black))
            renderer.scale = 4
            let image = try #require(renderer.cgImage)
            return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        }
        var lowPower = info(15)
        lowPower.lowPowerMode = true
        var unavailable = info(15)
        unavailable.availability = .unavailable
        #expect(!BatteryPercentage.shouldRoll(animated: true, reduceMotion: true, info: info(15)))
        #expect(!BatteryPercentage.shouldRoll(animated: false, reduceMotion: false, info: info(100)))
        #expect(BatteryPercentage.shouldRoll(animated: true, reduceMotion: false, info: info(15)))
        for value in [lowPower, unavailable] {
            #expect(!BatteryPercentage.shouldRoll(animated: true, reduceMotion: false, info: value))
            let rolled = try render(value, animated: true)
            let staticValue = try render(value, animated: false)
            #expect(rolled == staticValue)
        }
    }

    @Test(arguments: [15, 21, 50, 100])
    func compactBadgeKeepsPercentageLeftAndIconSmall(_ percent: Int) throws {
        let p = preferences()
        p.dynamicBatteryColors = true
        let target = BatteryTint.resolved(info: info(percent), dynamicColors: true, lowThreshold: p.lowBatteryThreshold)
        let renderer = ImageRenderer(content: BatteryBadge(info: info(percent), prefs: p, visible: false)
            .foregroundStyle(.white).background(.black))
        renderer.scale = 4
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        #expect(bitmap.pixelsWide < 260)
        #expect(bitmap.pixelsHigh <= 76)
        let tinted = (0..<bitmap.pixelsWide).filter { x in
            (0..<bitmap.pixelsHigh).contains { y in
                guard let c = bitmap.colorAt(x: x, y: y) else { return false }
                return matchesTint(c, target)
            }
        }
        let first = try #require(tinted.first)
        let last = try #require(tinted.last)
        #expect(first > bitmap.pixelsWide / 2) // all tinted pixels are right of the label
        #expect(last - first < 84) // original approx. 20pt glyph, not the large 40pt glyph
        let icon = ImageRenderer(content: DynamicBatteryView(info: info(percent), prefs: p, visible: false, compact: true)
            .foregroundStyle(.white).background(.black))
        icon.scale = 4
        let glyph = NSBitmapImageRep(cgImage: try #require(icon.cgImage))
        #expect(glyph.pixelsHigh == 40)
        #expect(glyph.pixelsWide == 82)
        // Interior rows exclude the palette outline. Fill must never extend past
        // the actual percentage, even with the compact charging bolt visible.
        let rows = (10...14).map { y in
            (6..<66).filter { x in
                guard let c = glyph.colorAt(x: x, y: y) else { return false }
                return matchesTint(c, target)
            }
        }
        let widest = try #require(rows.max(by: { $0.count < $1.count }))
        let expected = 60.0 * Double(percent) / 100
        #expect(Double(widest.count) >= max(expected * 0.6, expected - 12))
        if let lastFill = widest.last { #expect(Double(lastFill) < 6 + expected + 2) }
        if let output = ProcessInfo.processInfo.environment["NOTCHAKO_COMPACT_BATTERY_SNAPSHOT"] {
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: output).appendingPathComponent("badge-\(percent).png"))
        }
    }

    @Test func presentationsRenderAllStatesAndAccessibilityModes() throws {
        let p = preferences()
        for state in [info(0, false, false), info(45), info(80, false), info(97, false, true, charged: true),
                      BatteryInfo.decode(nil, lowPowerMode: false), BatteryInfo.decode([], lowPowerMode: false)] {
            for expanded in [false, true] {
                for light in [false, true] {
                    let renderer = ImageRenderer(content: ChargingPresentation(info: state, prefs: p, expanded: expanded, visible: false)
                        .preferredColorScheme(light ? .light : .dark).padding().frame(width: 340, height: 80))
                    #expect(try #require(renderer.cgImage).width == 340)
                }
            }
        }
    }
    @Test func notchLayoutsAndPreviewArtifacts() throws {
        let p = preferences()
        p.showTimeToFull = false // this existing fixture isolates the details preference
        let m = NotchModel(prefs: p)
        m.isSnapshot = true
        m.state = .peek
        m.battery = info(45)
        for notch in [CGSize(width: 185, height: 32), CGSize(width: 0, height: 24), CGSize(width: 220, height: 38)] {
            m.notchSize = notch
            for expanded in [false, true] {
                p.expandedCharging = expanded
                #expect(m.size.height == notch.height + (expanded ? NotchModel.chargingBannerHeight : 0))
                let renderer = ImageRenderer(content: NotchView(model: m).frame(width: 760, height: 180))
                #expect(renderer.cgImage != nil)
            }
        }
        guard let output = ProcessInfo.processInfo.environment["NOTCHAKO_BATTERY_SNAPSHOTS"] else { return }
        let dir = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, state) in [("charging-45", info(45)), ("paused-80", info(80, false)),
                              ("full-97", info(97, false, true, charged: true)), ("low-10", info(10, false, false))] {
            let renderer = ImageRenderer(content: ChargingPresentation(info: state, prefs: p, expanded: true, visible: false)
                .foregroundStyle(.white).padding(24).frame(width: 360, height: 100).background(.black))
            renderer.scale = 2
            let cg = try #require(renderer.cgImage)
            let data = try #require(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
            try data.write(to: dir.appendingPathComponent(name + ".png"))
        }
    }

    @Test func sleepWakeAndScreenSleepSuspendAndResumePresentation() {
        let monitor = BatteryMonitor()
        var sleeping = false
        monitor.onDisplaySleep = { sleeping = $0 }
        monitor.start()
        let center = NSWorkspace.shared.notificationCenter
        center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        #expect(sleeping)
        center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        #expect(!sleeping)
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(sleeping)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(!sleeping)
        monitor.stop()
        center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        #expect(!sleeping)
    }
    @Test func unavailableOrDisabledCompletionReleasesRetainedPeek() {
        for unavailable in [true, false] {
            let p = preferences()
            p.keepBatteryWhileCharging = true
            p.fullChargeAlert = false
            let m = NotchModel(prefs: p)
            m.updateBattery(info(90), plugChanged: false)
            m.finishBatteryPresentation()
            #expect(m.state == .peek)
            m.updateBattery(unavailable ? BatteryInfo.decode(nil, lowPowerMode: false) : info(97, false, true, charged: true),
                            plugChanged: false)
            #expect(m.state == .collapsed)
        }
    }
    @Test func chargingOptionsPersistAndResetWithoutLosingExistingValues() {
        let name = "notchako.charging.preferences.\(UUID())"
        let store = UserDefaults(suiteName: name)!
        defer { store.removePersistentDomain(forName: name) }
        let p = Preferences(store: store)
        p.lowBatteryThreshold = 15
        p.peekDuration = 4
        p.animatedBatteryFill = false; p.dynamicBatteryColors = false
        p.chargingMilestones = true; p.expandedCharging = true
        p.keepBatteryWhileCharging = true; p.playfulChargingMessages = true
        let restored = Preferences(store: store)
        #expect(restored.chargingMilestones && restored.expandedCharging && restored.keepBatteryWhileCharging)
        #expect(!restored.animatedBatteryFill && !restored.dynamicBatteryColors && restored.playfulChargingMessages)
        #expect(restored.lowBatteryThreshold == 15 && restored.peekDuration == 4)
        restored.resetToDefaults()
        let reset = Preferences(store: store)
        #expect(!reset.chargingMilestones && !reset.expandedCharging && !reset.keepBatteryWhileCharging)
        #expect(reset.dynamicBatteryColors && reset.animatedBatteryFill)
    }

    #if NOTCHWHO_EXTENSION
    @Test func importantBatteryEventWaitsForNotchWhoAndStaleConnectionIsDropped() {
        for disconnect in [false, true] {
            let m = makeTestModel(extensions: makeTestHost().0)
            m.updateBattery(info(96), plugChanged: false)
            m.notchWhoPhaseChanged(.searching)
            m.updateBattery(info(97, false, true, charged: true), plugChanged: false)
            #expect(m.peekKind == .notchWho(.searching))
            if disconnect { m.updateBattery(info(97, false, false), plugChanged: true) }
            m.notchWhoPhaseChanged(.idle)
            if disconnect { #expect(m.state == .collapsed) }
            else { #expect(m.peekKind == .fullyCharged && m.state == .peek) }
        }
    }
    #endif

}
