import SwiftUI
import FluidMotion

/// Motion tuned for quick glances at the notch (shorter than the page-style defaults).
extension FluidMotionConfig {
    static let notch: FluidMotionConfig = {
        var c = FluidMotionConfig.standard
        c.numbers.smallValueDurationMs = 900
        c.text.durationMs = 600
        c.entrance.initialDelayMs = 90
        return c
    }()
}

struct NotchView: View {
    let model: NotchModel

    var body: some View {
        let size = model.size
        ZStack(alignment: .top) {
            NotchShape(topRadius: model.topRadius, bottomRadius: model.bottomRadius)
                .fill(.black)
                .frame(width: size.width + model.topRadius * 2, height: size.height)
                .shadow(color: .black.opacity(model.state == .expanded ? 0.4 : 0),
                        radius: 14, y: 6)

            content
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipped()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
        .fluidMotion(.notch)
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .collapsed:
            Color.clear
        case .peek:
            PeekView(battery: model.battery)
                .frame(height: model.notchSize.height)
                .transition(.notchContent)
        case .expanded:
            ExpandedView(model: model)
                .padding(.top, model.notchSize.height) // stay below the camera
                .transition(.notchContent)
        }
    }
}

// MARK: - Peek (side "live activity")

private struct PeekView: View {
    let battery: BatteryInfo?
    var body: some View {
        HStack {
            Image(systemName: "bolt.fill").foregroundStyle(.green)
            Spacer()
            // nil (no battery info yet) shows "—" instead of a made-up 0%.
            RollingCounter(value: battery.map { Double($0.percent) }, suffix: "%")
                .foregroundStyle(.green)
        }
        .font(.system(size: 13, weight: .semibold))
        .padding(.horizontal, 14)
    }
}

// MARK: - Expanded panel

private struct ExpandedView: View {
    let model: NotchModel
    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            // TimelineView only ticks while this view exists (i.e. expanded),
            // so the clock costs nothing when the notch is closed.
            TimelineView(.everyMinute) { ctx in
                VStack(alignment: .leading, spacing: 2) {
                    // Times and dates are text, not counters: they roll as a
                    // whole when the minute changes, never count up from 0.
                    FluidTextTransition(ctx.date.formatted(.dateTime.hour().minute()), enterOnMount: true)
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    FluidText(ctx.date.formatted(.dateTime.weekday(.wide).month().day()), mode: .word)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let b = model.battery { BatteryBadge(info: b) }
            Button { NSApp.terminate(nil) } label: {
                Image(systemName: "power").font(.system(size: 12, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Quit")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 26)
        .frame(maxHeight: .infinity)
    }
}

private struct BatteryBadge: View {
    let info: BatteryInfo
    var body: some View {
        HStack(spacing: 6) {
            RollingCounter(value: Double(info.percent), suffix: "%")
            Image(systemName: info.isCharging ? "battery.100percent.bolt" : symbol)
                .foregroundStyle(info.isCharging ? .green : (info.percent <= 20 ? .red : .white))
        }
        .font(.system(size: 14, weight: .semibold))
    }
    private var symbol: String {
        switch info.percent {
        case ..<13: "battery.0percent"
        case ..<38: "battery.25percent"
        case ..<63: "battery.50percent"
        case ..<88: "battery.75percent"
        default: "battery.100percent"
        }
    }
}

// MARK: - Staggered blur/fade transition

private struct BlurFade: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        content
            .blur(radius: active ? 8 : 0)
            .opacity(active ? 0 : 1)
            .scaleEffect(active ? 0.92 : 1, anchor: .top)
    }
}

extension AnyTransition {
    static var notchContent: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: BlurFade(active: true), identity: BlurFade(active: false))
                .animation(Motion.contentIn),
            removal: .opacity.animation(Motion.contentOut)
        )
    }
}
