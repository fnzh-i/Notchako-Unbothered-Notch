import AppKit
import SwiftUI
import FluidMotion

/// RGB interpolation uses the six requested stops; solid plateaus protect low warnings.
enum BatteryPalette {
    static let stops: [(Double, UInt32)] = [(10, 0xFF453A), (20, 0xFF9F0A), (40, 0xEABF42),
                                          (60, 0xC4D84A), (80, 0x8BD450), (100, 0x34C759)]
    static func rgb(_ percentage: Double) -> (Double, Double, Double) {
        let p = min(100, max(0, percentage))
        let upper = stops.firstIndex { p <= $0.0 } ?? stops.count - 1
        let lower = max(0, upper - 1)
        let a = stops[lower], b = stops[upper]
        let t = a.0 == b.0 ? 0 : (p - a.0) / (b.0 - a.0)
        func channel(_ shift: UInt32) -> Double {
            let x = Double((a.1 >> shift) & 255), y = Double((b.1 >> shift) & 255)
            return (x + (y - x) * t) / 255
        }
        return (channel(16), channel(8), channel(0))
    }
    static func color(_ percent: Double) -> Color {
        let c = rgb(percent)
        return Color(red: c.0, green: c.1, blue: c.2)
    }
}

/// The compact charging row's actual content and typography. Measure the
/// unconstrained row, not a flexible SwiftUI container already given a width.
/// Keeping the specification shared avoids layout feedback and reserve gaps.
struct ChargingBannerLayout {
    static let spacing: CGFloat = 8
    static let iconBodyWidth: CGFloat = 24
    static let iconTerminalWidth: CGFloat = 1.5
    static let iconGap: CGFloat = 1
    static let percentageSize: CGFloat = 14
    static let statusSize: CGFloat = 12
    static let detailSize: CGFloat = 11
    static let separator = "·"
    static let lowPowerTitle = "Low Power Mode"

    let percentage: String
    let status: String?
    let estimate: String?
    let lowPower: String?

    @MainActor init(info: BatteryInfo, prefs: Preferences, expanded: Bool) {
        percentage = info.reportedPercent.map { "\($0)%" } ?? "—"
        status = expanded || prefs.playfulChargingMessages
            ? info.status(playful: prefs.playfulChargingMessages) : nil
        estimate = info.chargingEstimateText(enabled: prefs.showTimeToFull)
        lowPower = expanded && info.lowPowerMode ? Self.lowPowerTitle : nil
    }

    var hasDetails: Bool { status != nil || estimate != nil || lowPower != nil }

    private static func measured(_ text: String, font: NSFont) -> CGFloat {
        // Round each label outward like SwiftUI's point-sized layout. The
        // small final allowance covers glyph sidebearings and digit transitions.
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    var rowWidth: CGFloat {
        var widths: [CGFloat] = [
            Self.iconBodyWidth + Self.iconGap + Self.iconTerminalWidth,
            Self.measured(percentage, font: .monospacedDigitSystemFont(ofSize: Self.percentageSize, weight: .semibold))
        ]
        if let status {
            widths.append(Self.measured(status, font: .systemFont(ofSize: Self.statusSize, weight: .medium)))
        }
        for detail in [estimate, lowPower].compactMap({ $0 }) {
            widths.append(Self.measured(Self.separator, font: .systemFont(ofSize: Self.detailSize, weight: .medium)))
            widths.append(Self.measured(detail, font: .systemFont(ofSize: Self.detailSize, weight: .regular)))
        }
        return widths.reduce(0, +) + CGFloat(widths.count - 1) * Self.spacing
    }

    func shellWidth(hardwareWidth: CGFloat, edgeInset: CGFloat, maximumWidth: CGFloat) -> CGFloat {
        // The existing shade ears extend outward from the body. In the
        // absence of enough text, the body still covers the physical cutout.
        let fitted = ceil(rowWidth + 2 * edgeInset + 2)
        return min(maximumWidth, max(hardwareWidth, fitted))
    }
}

/// A single resolved RGBA tint owns the entire icon. Missing readings cannot
/// be interpreted as 0%; valid zero is deliberately red in the dynamic palette.
struct BatteryTint: Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var opacity: Double = 1

    var color: Color { Color(red: red, green: green, blue: blue, opacity: opacity) }

    static let neutral = Self(red: 1, green: 1, blue: 1, opacity: 0.65)
    static let charging = Self(red: 52.0 / 255, green: 199.0 / 255, blue: 89.0 / 255)
    static let low = Self(red: 1, green: 69.0 / 255, blue: 58.0 / 255)

    static func resolved(info: BatteryInfo, dynamicColors: Bool, lowThreshold: Int) -> Self {
        guard let percent = info.reportedPercent else { return .neutral }
        if dynamicColors {
            let c = BatteryPalette.rgb(Double(percent))
            return Self(red: c.0, green: c.1, blue: c.2)
        }
        switch info.state {
        case .charging, .fullyCharged: return .charging
        case .discharging: return percent <= lowThreshold ? .low : .neutral
        default: return .neutral
        }
    }
}

struct DynamicBatteryView: View {
    let info: BatteryInfo
    let prefs: Preferences
    var visible = true
    var compact = false
    var compactBanner = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    private var motion: Bool {
        // Missing readings snap empty and neutral rather than fading a stale
        // reported percentage or tint through an unavailable state.
        prefs.dynamicCharging && !reduceMotion && visible && !info.lowPowerMode && info.reportedPercent != nil
    }
    private var active: Bool { motion && appeared && prefs.chargingEnergyEffect && info.state == .charging }
    private var tint: BatteryTint {
        .resolved(info: info, dynamicColors: prefs.dynamicBatteryColors, lowThreshold: prefs.lowBatteryThreshold)
    }
    private var fraction: Double { info.reportedPercent == nil ? 0 : info.fraction }

    var body: some View {
        let animateFill = motion && prefs.animatedBatteryFill
        BatteryGlyph(fraction: fraction, tint: tint, state: info.state, compact: compact,
                     compactBanner: compactBanner, energy: active, motion: motion, animateFill: animateFill)
            // One RGBA timeline drives stroke, terminal and fill. Disabled
            // fill animation snaps only the fraction, not the shared tint.
            .animation(motion ? .easeInOut(duration: 0.60) : nil,
                       value: BatteryGlyphKey(tint: tint, fraction: animateFill ? fraction : 0))
            .phaseAnimator([false, true], trigger: appeared && info.state == .fullyCharged) { content, pulse in
                content.scaleEffect(pulse && info.state == .fullyCharged && motion ? 1.06 : 1)
            } animation: { _ in motion ? .easeInOut(duration: 0.3) : .linear(duration: 0) }
            .onAppear { appeared = true }
            .onDisappear { appeared = false }
            .accessibilityLabel("\(info.reportedPercent.map { "\($0) percent, " } ?? "")\(info.status(playful: false))")
            .transaction { if !motion { $0.disablesAnimations = true } }
    }
}

private struct BatteryGlyphKey: Equatable {
    let tint: BatteryTint
    let fraction: Double
}

/// Interpolate the tint exactly once, then use that same presentation color
/// for every piece of the glyph. The individual shapes do not run their own
/// color transitions or chase one another with different timing.
private struct BatteryGlyph: View, Animatable {
    var fraction: Double
    var tint: BatteryTint
    let state: BatteryInfo.State
    let compact: Bool
    let compactBanner: Bool
    let energy: Bool
    let motion: Bool
    let animateFill: Bool

    typealias TintData = AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>>
    var animatableData: AnimatablePair<Double, TintData> {
        get {
            .init(animateFill ? fraction : 0,
                  .init(.init(tint.red, tint.green), .init(tint.blue, tint.opacity)))
        }
        set {
            if animateFill { fraction = newValue.first }
            tint = BatteryTint(red: newValue.second.first.first, green: newValue.second.first.second,
                               blue: newValue.second.second.first, opacity: newValue.second.second.second)
        }
    }

    var body: some View {
        let color = tint.color
        HStack(spacing: compact ? 1 : compactBanner ? ChargingBannerLayout.iconGap : 2) {
            ZStack {
                RoundedRectangle(cornerRadius: compact ? 2.5 : compactBanner ? 3 : 4)
                    .strokeBorder(color, lineWidth: compact || compactBanner ? 1 : 1.3)
                    .transaction { $0.animation = nil }
                GeometryReader { g in
                    BatteryFill(fraction: fraction, tint: color, energy: energy, cornerRadius: compact ? 1 : 2)
                        .frame(width: g.size.width, height: g.size.height)
                }
                .padding(compact ? 1.5 : compactBanner ? 2 : 3)
                .transaction { $0.animation = nil }
                if state == .charging || state == .fullyCharged || state == .pluggedIn {
                    Image(systemName: state == .fullyCharged ? "checkmark" : state == .charging ? "bolt.fill" : "pause.fill")
                        .font(.system(size: compact ? 6.5 : compactBanner ? 8 : 10, weight: .bold))
                        .foregroundStyle(.primary)
                        .shadow(color: .black.opacity(0.6), radius: 1)
                        .contentTransition(.symbolEffect(.replace))
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                        .animation(motion ? .easeInOut(duration: 0.25) : nil, value: state)
                }
            }
            .frame(width: compact ? 18 : compactBanner ? ChargingBannerLayout.iconBodyWidth : 36,
                   height: compact ? 10 : compactBanner ? 13 : 18)
            RoundedRectangle(cornerRadius: 1).fill(color)
                .frame(width: compact ? 1.5 : compactBanner ? ChargingBannerLayout.iconTerminalWidth : 2,
                       height: compact || compactBanner ? 4 : 7)
                .transaction { $0.animation = nil }
        }
    }
}

/// The energy stripe is clipped inside the actual shared-tint fill.
private struct BatteryFill: View {
    var fraction: Double
    var tint: Color
    var energy: Bool
    var cornerRadius: CGFloat
    var body: some View {
        GeometryReader { g in
            let fillWidth = g.size.width * min(1, max(0, fraction))
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(tint)
                .frame(width: fillWidth, height: g.size.height)
                .overlay {
                    if energy && fillWidth > 0 {
                        TimelineView(.animation(minimumInterval: 1.0 / 20)) { context in
                            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4) / 2.4
                            LinearGradient(colors: [.clear, .white.opacity(0.24), .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 12)
                                .offset(x: (fillWidth + 12) * phase - 12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct BatteryPercentage: View {
    let info: BatteryInfo
    let animated: Bool
    var width: CGFloat? = 43
    /// Only the normal expanded badge opts into an entrance roll. Charging peeks and previews do not.
    var rollOnMount = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var text: String { info.reportedPercent.map { "\($0)%" } ?? "—" }
    static func shouldRoll(animated: Bool, reduceMotion: Bool, info: BatteryInfo) -> Bool {
        animated && !reduceMotion && !info.lowPowerMode && info.reportedPercent != nil
    }
    var body: some View {
        Group {
            if Self.shouldRoll(animated: animated, reduceMotion: reduceMotion, info: info) {
                FluidDigits(text, enterOnMount: rollOnMount, rollOnMount: rollOnMount)
                    .fluidMotion(Self.config)
            } else { Text(text) }
        }
        .monospacedDigit()
        .frame(width: width, alignment: .trailing)
    }
    private static var config: FluidMotionConfig {
        var c = FluidMotionConfig.notch
        c.text.replacementDurationMs = 350
        return c
    }
}

struct ChargingPresentation: View {
    let info: BatteryInfo
    let prefs: Preferences
    var expanded = false
    var visible = true
    var compactBanner = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let estimateTransitionDuration: TimeInterval = 0.20
    static func shouldAnimateEstimate(compactBanner: Bool, visible: Bool, reduceMotion: Bool,
                                      dynamicCharging: Bool, lowPowerMode: Bool, estimate: String?) -> Bool {
        compactBanner && visible && !reduceMotion && dynamicCharging && !lowPowerMode && estimate != nil
    }

    private var compactLayout: ChargingBannerLayout {
        ChargingBannerLayout(info: info, prefs: prefs, expanded: expanded)
    }

    private var estimate: String? { compactLayout.estimate }

    private var estimateMotion: Bool {
        Self.shouldAnimateEstimate(compactBanner: compactBanner, visible: visible, reduceMotion: reduceMotion,
                                   dynamicCharging: prefs.dynamicCharging, lowPowerMode: info.lowPowerMode,
                                   estimate: estimate)
    }

    var body: some View {
        HStack(spacing: compactBanner ? ChargingBannerLayout.spacing : 12) {
            DynamicBatteryView(info: info, prefs: prefs, visible: visible, compactBanner: compactBanner)
            BatteryPercentage(info: info, animated: prefs.dynamicCharging && prefs.rollingBatteryPercentage && visible,
                              width: compactBanner ? nil : 43)
                .font(.system(size: ChargingBannerLayout.percentageSize, weight: .semibold))
            if compactBanner {
                if let status = compactLayout.status {
                    Text(status)
                        .font(.system(size: ChargingBannerLayout.statusSize, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                }
                if let time = estimate {
                    Text(ChargingBannerLayout.separator)
                        .font(.system(size: ChargingBannerLayout.detailSize, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                        .accessibilityHidden(true)
                    Text(time)
                        .font(.system(size: ChargingBannerLayout.detailSize))
                        .foregroundStyle(.white.opacity(0.72))
                        .fixedSize(horizontal: true, vertical: false)
                        // No staging or cache: SwiftUI immediately receives the
                        // latest estimate and briefly fades the old pixels out.
                        .contentTransition(estimateMotion ? .opacity : .identity)
                }
                if let lowPower = compactLayout.lowPower {
                    Text(ChargingBannerLayout.separator)
                        .font(.system(size: ChargingBannerLayout.detailSize, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                        .accessibilityHidden(true)
                    Text(lowPower)
                        .font(.system(size: ChargingBannerLayout.detailSize))
                        .foregroundStyle(.white.opacity(0.72))
                        .fixedSize(horizontal: true, vertical: false)
                }
            } else if expanded {
                VStack(alignment: .leading, spacing: 3) {
                    Text(info.status(playful: prefs.playfulChargingMessages)).font(.system(size: 12, weight: .medium))
                    if let time = info.chargingEstimateText(enabled: prefs.showTimeToFull) {
                        Text(time).font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    if info.lowPowerMode { Text("Low Power Mode").font(.system(size: 10)).foregroundStyle(.secondary) }
                }
                .lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .lineLimit(1)
        // Resolve the row at its intrinsic width so the enclosing banner
        // centers the complete group rather than distributing empty slots.
        .fixedSize(horizontal: compactBanner, vertical: false)
        // Hold the local presentation's center while its intrinsic row width
        // changes. This transaction animates only the ETA row, not the notch
        // shell, hover, alert deadline, or other activity.
        .frame(maxWidth: compactBanner ? .infinity : nil, alignment: .center)
        .animation(estimateMotion ? .easeInOut(duration: Self.estimateTransitionDuration) : nil, value: estimate)
        .accessibilityElement(children: .combine)
    }
}
