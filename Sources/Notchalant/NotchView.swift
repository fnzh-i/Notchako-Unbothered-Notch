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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let size = model.size
        let shadow = model.state == .expanded && model.prefs.showShadow
        ZStack(alignment: .top) {
            shades(size)
                .shadow(color: .black.opacity(shadow ? 0.4 : 0), radius: 14, y: 6)

            content
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipped()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
        .fluidMotion(.notch)
    }

    private func shape(_ size: CGSize, _ wobble: LiquidWobble) -> LiquidNotch {
        LiquidNotch(width: size.width, height: size.height,
                    cornerRadius: model.bottomRadius, ear: model.topRadius,
                    bridgeWidth: model.bridgeWidth, bridgeDepth: model.bridgeDepth,
                    wobble: wobble)
    }

    @ViewBuilder private func shades(_ size: CGSize) -> some View {
        if reduceMotion {
            shape(size, LiquidWobble())          // Reduce Motion: no squash and stretch
        } else {
            KeyframeAnimator(initialValue: LiquidWobble(), trigger: model.liquidPulse) { wobble in
                shape(size, wobble)
            } keyframes: { _ in
                let grow = model.liquidGrowing
                let k = model.liquidAmount
                // Opening: stretch down, rebound, settle. Closing: the reverse.
                KeyframeTrack(\.stretch) {
                    CubicKeyframe((grow ? 1 : -0.8) * k, duration: 0.14)
                    SpringKeyframe((grow ? -0.45 : 0.4) * k, duration: 0.22, spring: .snappy)
                    SpringKeyframe(0, duration: 0.55, spring: .bouncy)
                }
                // The shades shape forms while it flows, then smooths out flat.
                KeyframeTrack(\.bridge) {
                    CubicKeyframe(1, duration: 0.16)
                    CubicKeyframe(0.9, duration: 0.1)
                    SpringKeyframe(0, duration: 0.45, spring: .smooth)
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .collapsed:
            if model.musicActive {
                MusicActivityView(model: model)
                    .frame(height: model.notchSize.height)
                    .transition(.notchContent)
            } else {
                Color.clear
            }
        case .peek:
            PeekView(kind: model.peekKind, battery: model.battery)
                .frame(height: model.notchSize.height)
                .transition(.notchContent)
        case .expanded:
            Group {
                switch model.page {
                case .home:
                    // Home uses the strip beside the camera for its controls.
                    HomeView(model: model).transition(.notchContent)
                case .mirror:
                    MirrorView(model: model).transition(.notchContent)
                        .padding(.top, model.notchSize.height)    // stay below the camera
                case .settings:
                    NotchSettingsView(model: model).transition(.notchContent)
                        .padding(.top, model.notchSize.height)
                }
            }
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
        VStack(spacing: 0) {
            // Top strip: controls sit either side of the camera cutout.
            HStack(spacing: 0) {
                HStack(spacing: 4) {
                    NotchButton(symbol: "power", help: "Quit Notchalant", plain: true) { NSApp.terminate(nil) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Color.clear.frame(width: model.notchSize.width)   // the hardware notch

                HStack(spacing: 4) {
                    if model.prefs.showCameraButton && model.prefs.mirrorStyle == .full {
                        NotchButton(symbol: "web.camera", help: "Mirror", plain: true) { model.show(.mirror) }
                    }
                    NotchButton(symbol: "gearshape", help: "Settings", plain: true) { model.openSettings() }
                    if let b = model.battery {
                        BatteryBadge(info: b).padding(.leading, 6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 16)
            .frame(height: model.notchSize.height)

            // Body: the music player when something plays, otherwise the clock.
            HStack(spacing: 14) {
                if model.showsPlayer {
                    MusicPlayerView(model: model, artSize: min(model.size.height - model.notchSize.height - 30, 96))
                        .transition(.notchContent)
                } else {
                    clock.transition(.notchContent)
                    Spacer()
                }
                if model.prefs.showCameraButton && model.prefs.mirrorStyle == .tiny {
                    TinyMirror(model: model, size: min(model.prefs.expandedHeight - 18, 124))
                }
            }
            .padding(.leading, model.showsPlayer ? 18 : 26)
            .padding(.trailing, 14)
            .padding(.bottom, 4)
            .frame(maxHeight: .infinity)
        }
        .foregroundStyle(.white)
    }

    private var clock: some View {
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
    }
}

// MARK: - Tiny mirror tile

/// A small live mirror on the home page. Shows "Mirror" until you click it;
/// the camera only runs while the live preview is showing.
private struct TinyMirror: View {
    let model: NotchModel
    let size: CGFloat
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: model.prefs.mirrorShape.cornerRadius(size),
                                     style: model.prefs.mirrorShape.style)
        let camera = model.camera
        ZStack {
            if model.tinyMirrorLive {
                Group {
                    switch camera.status {
                    case .denied:
                        label("video.slash", "Allow camera")
                    case .unavailable:
                        label("video.slash", "No camera")
                    default:
                        CameraPreview(session: camera.session, isRunning: camera.status == .running)
                            .scaleEffect(x: model.prefs.mirrorFlip ? -1 : 1, y: 1)
                            .overlay {
                                if camera.status != .running { ProgressView().controlSize(.small) }
                            }
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 1.08)))
                .onAppear { camera.start() }
                .onDisappear { camera.stop() }
            } else {
                label("web.camera", "Mirror")
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .frame(width: size, height: size)
        .background(Color.white.opacity(hovering ? 0.12 : 0.08))
        .clipShape(shape)
        .overlay(shape.stroke(.white.opacity(0.1), lineWidth: 1))
        .contentShape(shape)
        .scaleEffect(hovering ? 1.03 : 1)
        .onHover { hovering = $0 }
        .onTapGesture {
            if camera.status == .denied && model.tinyMirrorLive {
                CameraController.openPrivacySettings()
                return
            }
            withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { model.tinyMirrorLive.toggle() }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.75), value: model.prefs.mirrorShape)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help(model.tinyMirrorLive ? "Turn off mirror" : "Turn on mirror")
    }

    private func label(_ symbol: String, _ text: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: size * 0.26, weight: .medium))
            Text(text).font(.system(size: 12, weight: .medium, design: .rounded))
        }
        .foregroundStyle(.white.opacity(0.6))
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

struct NotchButton: View {
    let symbol: String
    let help: String
    /// Plain = icon only, with a highlight on hover (used in the top strip).
    var plain = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: plain ? 14 : 12, weight: plain ? .semibold : .bold))
                .frame(width: 28, height: 28)
                .background(Circle().fill(.white.opacity(hovering ? 0.2 : (plain ? 0 : 0.1))))
                .contentShape(Circle())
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
        .font(.system(size: 13, weight: .semibold))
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
