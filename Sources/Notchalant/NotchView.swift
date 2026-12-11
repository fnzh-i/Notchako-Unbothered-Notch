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
        let shadow = model.state == .expanded && model.prefs.showShadow
        ZStack(alignment: .top) {
            NotchShape(topRadius: model.topRadius, bottomRadius: model.bottomRadius)
                .fill(.black)
                .frame(width: size.width + model.topRadius * 2, height: size.height)
                .shadow(color: .black.opacity(shadow ? 0.4 : 0), radius: 14, y: 6)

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
            PeekView(kind: model.peekKind, battery: model.battery)
                .frame(height: model.notchSize.height)
                .transition(.notchContent)
        case .expanded:
            Group {
                switch model.page {
                case .home: HomeView(model: model).transition(.notchContent)
                case .mirror: MirrorView(model: model).transition(.notchContent)
                }
            }
            .padding(.top, model.notchSize.height) // stay below the camera
            .transition(.notchContent)
        }
    }
}

// MARK: - Peek (side "live activity")

private struct PeekView: View {
    let kind: PeekKind
    let battery: BatteryInfo?

    var body: some View {
        HStack {
            Image(systemName: symbol).foregroundStyle(color)
            Spacer()
            // nil (no battery info yet) shows "—" instead of a made-up 0%.
            RollingCounter(value: battery.map { Double($0.percent) }, suffix: "%")
                .foregroundStyle(color)
        }
        .font(.system(size: 13, weight: .semibold))
        .padding(.horizontal, 14)
    }

    private var symbol: String {
        switch kind {
        case .charging: "bolt.fill"
        case .lowBattery: "battery.25percent"
        case .fullyCharged: "battery.100percent"
        }
    }
    private var color: Color { kind == .lowBattery ? .red : .green }
}

// MARK: - Home page

private struct HomeView: View {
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
            VStack(alignment: .trailing, spacing: 12) {
                if let b = model.battery { BatteryBadge(info: b) }
                HStack(spacing: 8) {
                    if model.prefs.showCameraButton {
                        NotchButton(symbol: "camera.fill", help: "Mirror") { model.show(.mirror) }
                    }
                    NotchButton(symbol: "gearshape.fill", help: "Settings") {
                        SettingsWindowController.shared.show()
                    }
                    NotchButton(symbol: "power", help: "Quit Notchalant") { NSApp.terminate(nil) }
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 26)
        .frame(maxHeight: .infinity)
    }
}

// MARK: - Mirror page

private struct MirrorView: View {
    let model: NotchModel

    var body: some View {
        let camera = model.camera
        ZStack(alignment: .topLeading) {
            Group {
                switch camera.status {
                case .denied:
                    message("Camera access is off", icon: "video.slash.fill",
                            button: "Open Privacy Settings") { CameraController.openPrivacySettings() }
                case .unavailable:
                    message("No camera found", icon: "video.slash.fill", button: nil) {}
                default:
                    CameraPreview(session: camera.session, isRunning: camera.status == .running)
                        .scaleEffect(x: model.prefs.mirrorFlip ? -1 : 1, y: 1)
                        .overlay {
                            if camera.status != .running { ProgressView().controlSize(.small) }
                        }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

            NotchButton(symbol: "chevron.left", help: "Back") { model.show(.home) }
                .padding(8)
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 14)
        .onAppear { camera.start() }
        .onDisappear { camera.stop() }   // camera light goes off as soon as you leave
    }

    private func message(_ text: String, icon: String, button: String?, action: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 22))
            Text(text).font(.system(size: 13, weight: .semibold))
            if let button {
                Button(button, action: action).controlSize(.small)
            }
        }
        .foregroundStyle(.white.opacity(0.8))
    }
}

// MARK: - Small pieces

private struct NotchButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .frame(width: 28, height: 28)
                .background(Circle().fill(.white.opacity(hovering ? 0.22 : 0.1)))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.9))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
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
