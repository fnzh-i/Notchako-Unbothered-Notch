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

struct DynamicBatteryView: View {
    let info: BatteryInfo
    let prefs: Preferences
    var visible = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    private var motion: Bool { prefs.dynamicCharging && !reduceMotion && visible && !info.lowPowerMode }
    private var active: Bool { motion && appeared && prefs.chargingEnergyEffect && info.state == .charging }
    var body: some View {
        HStack(spacing: 2) {
            ZStack {
                RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.65), lineWidth: 1.3)
                GeometryReader { g in
                    BatteryFill(fraction: info.reportedPercent == nil ? 0 : info.fraction,
                                dynamicColor: prefs.dynamicBatteryColors,
                                colorPercent: Double(info.reportedPercent ?? 0), energy: active,
                                animateColor: motion && prefs.dynamicBatteryColors)
                        .frame(width: g.size.width, height: g.size.height)
                }
                .padding(3)
                if info.state == .charging || info.state == .fullyCharged || info.state == .pluggedIn {
                    Image(systemName: info.state == .fullyCharged ? "checkmark" : info.state == .charging ? "bolt.fill" : "pause.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.primary)
                        .shadow(color: .black.opacity(0.6), radius: 1)
                        .contentTransition(.symbolEffect(.replace))
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
            }
            .frame(width: 36, height: 18)
            RoundedRectangle(cornerRadius: 1).fill(.primary.opacity(0.65)).frame(width: 2, height: 7)
        }
        .animation(motion && prefs.animatedBatteryFill ? .easeInOut(duration: 0.65) : nil, value: info.fraction)
        .animation(motion ? .easeInOut(duration: 0.25) : nil, value: info.state)
        .phaseAnimator([false, true], trigger: appeared && info.state == .fullyCharged) { content, pulse in
            content.scaleEffect(pulse && info.state == .fullyCharged && motion ? 1.06 : 1)
        } animation: { _ in motion ? .easeInOut(duration: 0.3) : .linear(duration: 0) }
        .onAppear { appeared = true }
        .onDisappear { appeared = false }
        .accessibilityLabel("\(info.reportedPercent.map { "\($0) percent, " } ?? "")\(info.status(playful: false))")
        .transaction { if !motion { $0.disablesAnimations = true } }
    }
}

/// Geometry and color interpolate together; the energy stripe is clipped *inside* the actual fill.
private struct BatteryFill: View, Animatable {
    var fraction: Double
    var dynamicColor: Bool
    var colorPercent: Double
    var energy: Bool
    var animateColor: Bool
    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }
    var body: some View {
        GeometryReader { g in
            let fillWidth = g.size.width * min(1, max(0, fraction))
            RoundedRectangle(cornerRadius: 2)
                .fill(dynamicColor ? BatteryPalette.color(colorPercent) : .green)
                .animation(animateColor ? .easeInOut(duration: 0.6) : nil, value: colorPercent)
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
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct BatteryPercentage: View {
    let info: BatteryInfo
    let animated: Bool
    private var text: String { info.reportedPercent.map { "\($0)%" } ?? "—" }
    var body: some View {
        Group {
            if animated {
                FluidDigits(text).fluidMotion(Self.config)
            } else { Text(text) }
        }
        .monospacedDigit()
        .frame(width: 43, alignment: .trailing)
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
    var body: some View {
        HStack(spacing: 12) {
            DynamicBatteryView(info: info, prefs: prefs, visible: visible)
            BatteryPercentage(info: info, animated: prefs.dynamicCharging && prefs.rollingBatteryPercentage && visible)
                .font(.system(size: 14, weight: .semibold))
            if expanded {
                VStack(alignment: .leading, spacing: 3) {
                    Text(info.status(playful: prefs.playfulChargingMessages)).font(.system(size: 12, weight: .medium))
                    if prefs.showTimeToFull, let time = info.timeToFull {
                        Text(time).font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    if info.lowPowerMode { Text("Low Power Mode").font(.system(size: 10)).foregroundStyle(.secondary) }
                }
                .lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
