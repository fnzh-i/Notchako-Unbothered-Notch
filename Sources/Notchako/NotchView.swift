import SwiftUI
import FluidMotion
#if NOTCHWHO_EXTENSION
import NotchWhoContract
#endif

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
    /// Shared by the camera button (top strip) and the mirror tile (home).
    @Namespace private var mirrorSpace

    var body: some View {
        let size = model.size
        let shadow = model.state == .expanded && model.prefs.showShadow
        ZStack(alignment: .top) {
            shades(size)
                .shadow(color: .black.opacity(shadow ? 0.4 : 0), radius: 14, y: 6)

            content
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipped()
                .modifier(ShelfDropZone(model: model))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
        .fluidMotion(.notch)
        .onChange(of: model.prefs.keepBatteryWhileCharging) { model.chargingPreferencesChanged() }
        .onChange(of: model.prefs.dynamicCharging) { model.chargingPreferencesChanged() }
        .onChange(of: model.prefs.showTimeToFull) { model.chargingPreferencesChanged() }
        .onChange(of: model.prefs.showNowPlaying) { _, enabled in model.setNowPlayingEnabled(enabled) }
        .onChange(of: model.prefs.showMusicActivity) { model.musicChanged() }
        .onChange(of: model.prefs.visualizerMode) { model.musicChanged() }
        .onChange(of: model.prefs.showCameraButton) { model.mirrorPreferencesChanged() }
        .onChange(of: model.prefs.mirrorStyle) { model.mirrorPreferencesChanged() }
        .allowsHitTesting(model.captureAvailability.isAllowed)
        .transaction { transaction in
            if reduceMotion || model.displaySleeping { transaction.animation = nil; transaction.disablesAnimations = true }
        }
    }

    private func shape(_ size: CGSize, _ wobble: LiquidWobble) -> LiquidNotch {
        LiquidNotch(width: size.width, height: size.height,
                    cornerRadius: model.bottomRadius, ear: model.topRadius,
                    bridgeWidth: model.bridgeWidth, bridgeDepth: model.bridgeDepth,
                    wobble: wobble)
    }

    @ViewBuilder private func shades(_ size: CGSize) -> some View {
        if reduceMotion || model.isSnapshot || model.displaySleeping {
            shape(size, LiquidWobble())          // Reduce Motion (and still renders): no squash and stretch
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
            #if NOTCHWHO_EXTENSION
            if case .notchWho(let phase) = model.peekKind {
                NotchWhoPeek(phase: phase, notchHeight: model.notchSize.height)
                    .transition(.notchContent)
            } else {
                PeekView(kind: model.peekKind, battery: model.presentationBattery,
                         notchWidth: model.notchSize.width, totalWidth: model.size.width,
                         prefs: model.prefs, visible: !model.displaySleeping && !model.isSnapshot,
                         hardwareHeight: model.notchSize.height, showBanner: model.chargingBannerVisible,
                         retained: model.batteryPeekRetained)
                    .accessibilityHint(model.isChargingPreviewActive ? "Simulated charging preview" : "")
                    .frame(height: model.size.height)
                    .transition(.notchContent)
            }
            #else
            PeekView(kind: model.peekKind, battery: model.presentationBattery,
                     notchWidth: model.notchSize.width, totalWidth: model.size.width,
                         prefs: model.prefs, visible: !model.displaySleeping && !model.isSnapshot,
                         hardwareHeight: model.notchSize.height, showBanner: model.chargingBannerVisible,
                         retained: model.batteryPeekRetained)
                .accessibilityHint(model.isChargingPreviewActive ? "Simulated charging preview" : "")
                .frame(height: model.size.height)
                .transition(.notchContent)
            #endif
        case .expanded:
            VStack(spacing: 0) {
                // One top strip for every page, so the controls never jump around.
                TopStrip(model: model, mirrorSpace: mirrorSpace)
                    .frame(height: model.notchSize.height)
                Group {
                    switch model.page {
                    case .home:
                        WidgetBoard(model: model, mirrorSpace: mirrorSpace, mirrorAnchor: MirrorAnchor.tile)
                            .transition(.notchContent)
                    case .mirror: MirrorView(model: model).transition(.notchContent)
                    case .settings: NotchSettingsView(model: model).transition(.notchContent)
                    case .shelf: ShelfView(model: model).transition(.notchContent)
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .overlay(alignment: .topLeading) {
                // The camera button that pours down into the mirror tile.
                if model.prefs.showCameraButton && model.prefs.mirrorStyle == .tiny {
                    MirrorBlob(model: model, tileSize: NotchModel.mirrorTileSize)
                        .matchedGeometryEffect(id: model.tinyMirrorLive ? MirrorAnchor.tile : MirrorAnchor.button,
                                               in: mirrorSpace, isSource: false)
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
    let notchWidth: CGFloat
    let totalWidth: CGFloat
    let prefs: Preferences
    let visible: Bool
    var hardwareHeight: CGFloat = 32
    var showBanner = false
    var retained = false

    var body: some View {
        Group {
            #if NOTCHWHO_EXTENSION
            batteryContent   // NotchWho peeks render NotchWhoPeek instead
            #else
            batteryContent
            #endif
        }
        .font(.system(size: 13, weight: .semibold))
        // The notch is black regardless of desktop appearance.
        .foregroundStyle(.white)
        .padding(.horizontal, retained ? 8 : NotchModel.edgeInset)
    }

    @ViewBuilder private var batteryContent: some View {
        if prefs.dynamicCharging, let battery {
            if showBanner {
                VStack(spacing: 0) {
                    Color.clear.frame(height: hardwareHeight)
                    ChargingPresentation(info: battery, prefs: prefs, expanded: prefs.expandedCharging,
                                         visible: visible, compactBanner: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
                .transition(.opacity)
            } else {
                let wingWidth = max(0, (totalWidth - notchWidth) / 2 - (retained ? 8 : 14))
                HStack(spacing: 0) {
                    DynamicBatteryView(info: battery, prefs: prefs, visible: visible && !retained, compact: true)
                        .frame(width: wingWidth)
                    Color.clear.frame(width: notchWidth)
                    BatteryPercentage(info: battery, animated: prefs.rollingBatteryPercentage && visible, width: nil)
                        .frame(width: wingWidth)
                }
                .transition(.opacity)
            }
        } else {
            HStack {
                Image(systemName: symbol).foregroundStyle(color)
                Spacer(minLength: notchWidth)
                Text(battery?.reportedPercent.map { "\($0)%" } ?? "—").monospacedDigit()
            }
        }
    }

    private var symbol: String {
        switch kind {
        case .charging: "bolt.fill"
        case .lowBattery: "battery.25percent"
        case .fullyCharged: "battery.100percent"
        #if NOTCHWHO_EXTENSION
        case .notchWho: "person.crop.circle.badge.questionmark"
        #endif
        }
    }
    private var color: Color { kind == .lowBattery ? .red : .green }
}

#if NOTCHWHO_EXTENSION
/// NotchWho activity below the hardware notch. The top strip stays empty so the
/// camera and cutout are never covered; no camera indicator is drawn here.
private struct NotchWhoPeek: View {
    let phase: NotchWhoPhase
    let notchHeight: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: notchHeight)
            NotchWhoActivityView(phase: phase)
                .frame(maxWidth: .infinity)
                .frame(height: NotchWhoActivityView.contentHeight)
        }
    }
}
#endif

// MARK: - Home page

// MARK: - Top strip

/// Fixed equal wings preserve the physical notch centre on every display.
/// Below the normal wing budget, keep all 28pt controls and use the battery
/// glyph (with its real percentage/status accessible), not clipped text.
struct TopStripMetrics: Equatable {
    let compact: Bool
    let padding: CGFloat
    let spacing: CGFloat
    let wingWidth: CGFloat
    init(bodyWidth: CGFloat, notchWidth: CGFloat) {
        compact = (bodyWidth - notchWidth - 32) / 2 < 142
        padding = compact ? 10 : 16
        spacing = compact ? 2 : 4
        wingWidth = max(0, (bodyWidth - notchWidth - 2 * padding) / 2)
    }
    var leadingControlsWidth: CGFloat { 3 * 28 + 2 * spacing }
    var compactTrailingControlsWidth: CGFloat { 2 * 28 + 24 + 2 * spacing }
}

/// Controls either side of the camera cutout. The button for the page you're
/// on shows a filled icon; the rest are outlines.
struct TopStrip: View {
    let model: NotchModel
    let mirrorSpace: Namespace.ID

    var body: some View {
        let page = model.page
        let metrics = TopStripMetrics(bodyWidth: model.size.width, notchWidth: model.notchSize.width)
        HStack(spacing: 0) {
            HStack(spacing: metrics.spacing) {
                NotchButton(symbol: "house", active: page == .home, help: "Home") { model.show(.home) }
                ShelfButton(model: model)
                CustomizeButton(model: model)
            }
            .frame(width: metrics.wingWidth, alignment: .leading)

            Color.clear.frame(width: model.notchSize.width)   // the hardware notch

            HStack(spacing: metrics.spacing) {
                if model.prefs.showCameraButton && model.prefs.mirrorStyle == .tiny {
                    // Where the camera button lives. The outlined button itself is the
                    // floating blob, so it can travel down to the tile.
                    Color.clear.frame(width: 28, height: 28)
                        .matchedGeometryEffect(id: MirrorAnchor.button, in: mirrorSpace)
                        .overlay {
                            // Mirror open: a filled camera sits here; press it to turn off.
                            if model.tinyMirrorLive {
                                NotchButton(symbol: "camera", active: true, help: "Turn off camera") {
                                    model.setMirrorOpen(false)
                                }
                                .transition(.asymmetric(
                                    insertion: .scale(scale: 0.4).combined(with: .opacity)
                                        .animation(.spring(response: 0.3, dampingFraction: 0.6).delay(0.2)),
                                    removal: .opacity.animation(.easeOut(duration: 0.06))))
                            }
                        }
                } else if model.prefs.showCameraButton {
                    NotchButton(symbol: "camera", active: page == .mirror, help: model.canOpenMirror || page == .mirror ? "Mirror" : "Camera is busy") {
                        model.show(page == .mirror ? .home : .mirror)
                    }
                    .disabled(page != .mirror && !model.canOpenMirror)
                }
                NotchButton(symbol: "gearshape", active: page == .settings, help: "Settings") {
                    page == .settings ? model.closeSettings() : model.openSettings()
                }
                if let b = model.battery {
                    if metrics.compact {
                        DynamicBatteryView(info: b, prefs: model.prefs,
                                           visible: !model.displaySleeping && !model.isSnapshot, compact: true)
                            .frame(width: 24, height: 28)
                            .help("\(b.reportedPercent.map { "\($0)% · " } ?? "")\(b.status(playful: false))")
                    } else {
                        BatteryBadge(info: b, prefs: model.prefs,
                                     visible: !model.displaySleeping && !model.isSnapshot,
                                     rollOnMount: !model.isSnapshot).padding(.leading, 6)
                    }
                }
            }
            .frame(width: metrics.wingWidth, alignment: .trailing)
        }
        .padding(.horizontal, metrics.padding)
        .foregroundStyle(.white)
    }
}

/// Turns edit mode on and off. Right-click to switch layout profiles.
private struct CustomizeButton: View {
    let model: NotchModel

    var body: some View {
        NotchButton(symbol: "rectangle.3.group", active: model.isEditing, help: "Customize") {
            model.setEditing(!model.isEditing)
        }
        .contextMenu {
            ForEach(model.layouts.profiles) { p in
                Toggle(p.name, isOn: Binding(
                    get: { p.id == model.layouts.activeID },
                    set: { _ in
                        if model.page != .home { model.show(.home) }
                        model.editLayout { $0.select(p.id) }
                    }))
            }
        }
    }
}

// MARK: - Tiny mirror (button that pours into a tile)

/// Shared IDs for the mirror's matched geometry. Keep one concrete type on both sides:
/// SwiftUI does not match `AnyHashable(.tile)` with `.tile`.
enum MirrorAnchor: Hashable { case button, tile }

/// Squash and stretch while the blob travels.
private struct BlobWobble {
    var x: CGFloat = 1
    var y: CGFloat = 1
}

/// One view that is the camera button in the top strip and, when pressed,
/// flows down into the live mirror tile (and back). The camera only runs
/// while it is a tile.
private struct MirrorBlob: View {
    let model: NotchModel
    let tileSize: CGFloat
    @State private var hovering = false
    @State private var pulse = 0
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let open = model.tinyMirrorLive
        let camera = model.camera
        let request = model.mirrorRequest
        let radius = open ? model.prefs.mirrorShape.cornerRadius(tileSize) : 14
        let shape = RoundedRectangle(cornerRadius: radius, style: model.prefs.mirrorShape.style)

        KeyframeAnimator(initialValue: BlobWobble(), trigger: pulse) { wobble in
            ZStack {
                if open {
                    ZStack {
                        switch camera.status {
                        case .denied: label("Allow camera")
                        case .unavailable: label("No camera")
                        default:
                            CameraPreview(session: camera.session, isRunning: camera.status == .running)
                                .scaleEffect(x: model.prefs.mirrorFlip ? -1 : 1, y: 1)
                                .overlay {
                                    if camera.status != .running { ProgressView().controlSize(.small) }
                                }
                        }
                    }
                    // The picture fades in once the liquid has mostly arrived.
                    .transition(.asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.25).delay(0.18)),
                        removal: .opacity.animation(.easeOut(duration: 0.08))))
                    .onAppear { model.mirrorPresentationAppeared(request: request, tiny: true) }
                    .onDisappear { model.mirrorPresentationDisappeared(request: request) }
                } else {
                    MirrorGlyph(size: 16)
                        .foregroundStyle(.white.opacity(0.9))
                        .transition(.asymmetric(
                            insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.2)),
                            removal: .opacity.animation(.easeOut(duration: 0.06))))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white.opacity(open ? (hovering ? 0.12 : 0.08) : (hovering ? 0.2 : 0)))
            .clipShape(shape)
            .overlay(shape.stroke(.white.opacity(open ? 0.1 : 0), lineWidth: 1))
            .contentShape(shape)
            .scaleEffect(x: wobble.x, y: wobble.y, anchor: open ? .top : .center)
        } keyframes: { _ in
            // Opening: stretch tall as it drips down, then bounce wide and settle.
            // Closing: squeeze thin as it's sucked back up.
            KeyframeTrack(\.x) {
                CubicKeyframe(open ? 0.86 : 0.8, duration: 0.14)
                SpringKeyframe(open ? 1.06 : 1.05, duration: 0.2, spring: .snappy)
                SpringKeyframe(1, duration: 0.5, spring: .bouncy)
            }
            KeyframeTrack(\.y) {
                CubicKeyframe(open ? 1.14 : 1.12, duration: 0.14)
                SpringKeyframe(open ? 0.95 : 0.96, duration: 0.2, spring: .snappy)
                SpringKeyframe(1, duration: 0.5, spring: .bouncy)
            }
        }
        .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
        .overlay {
            // Native keyboard/AX action only on the closed mirror or the
            // explicit denied-permission affordance; a preview is not a button.
            if !open || camera.status == .denied {
                Button {
                    if !open && model.canOpenMirror { toggle() }
                    else if open && camera.status == .denied { CameraController.openPrivacySettings() }
                } label: {
                    Color.clear.contentShape(shape)
                        .overlay { if focused { shape.strokeBorder(.white, lineWidth: 1.5) } }
                }
                .buttonStyle(.plain)
                .focused($focused)
                .accessibilityLabel(open ? "Open Camera Privacy Settings" : "Open Mirror")
                .disabled(!open && !model.canOpenMirror)
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.75), value: model.prefs.mirrorShape)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help(open ? "" : model.canOpenMirror ? "Mirror" : "Camera is busy")
    }

    private func toggle() {
        Sounds.play(.press)
        let open = model.tinyMirrorLive
        if !open && model.page != .home { model.show(.home) }
        if !reduceMotion { pulse += 1 }
        model.setMirrorOpen(!open)
    }

    private func label(_ text: String) -> some View {
        VStack(spacing: 6) {
            MirrorGlyph(size: tileSize * 0.3, off: true)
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
        let request = model.mirrorRequest
        ZStack(alignment: .topLeading) {
            Group {
                switch camera.status {
                case .denied:
                    message("Camera access is off",
                            button: "Open Privacy Settings") { CameraController.openPrivacySettings() }
                case .unavailable:
                    message("No camera found", button: nil) {}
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
            .clipShape(RoundedRectangle(cornerRadius: model.concentricRadius(), style: .continuous))

        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 14)
        .onAppear { model.mirrorPresentationAppeared(request: request, tiny: false) }
        .onDisappear { model.mirrorPresentationDisappeared(request: request) }
    }

    private func message(_ text: String, button: String?, action: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            MirrorGlyph(size: 24, off: true)
            Text(text).font(.system(size: 13, weight: .semibold))
            if let button {
                Button(button, action: action).controlSize(.small)
            }
        }
        .foregroundStyle(.white.opacity(0.8))
    }
}

// MARK: - Small pieces

extension NotchButton where Icon == AnyView {
    init(symbol: String, help: String, plain: Bool = false, action: @escaping () -> Void) {
        self.init(help: help, plain: plain, action: action) { AnyView(Image(systemName: symbol)) }
    }

    /// Top-strip button: outlined icon, or filled while it's the active one.
    init(symbol: String, active: Bool, help: String, action: @escaping () -> Void) {
        self.init(help: help, plain: true, selected: active, action: action) {
            AnyView(Image(systemName: active ? symbol + ".fill" : symbol)
                .contentTransition(.symbolEffect(.replace)))
        }
    }
}

/// The mirror's camera icon. `off` adds a slash, cut cleanly through the camera.
struct MirrorGlyph: View {
    var size: CGFloat = 16
    var off = false

    var body: some View {
        let lw = max(1.4, size * 0.09)
        Image(systemName: "camera")
            .resizable()
            .scaledToFit()
            .fontWeight(.semibold)
            .frame(width: size, height: size)
            .mask {
                Canvas { ctx, s in
                    ctx.fill(Path(CGRect(origin: .zero, size: s)), with: .color(.black))
                    if off {
                        // Cut a thin gap around the slash so it reads clearly.
                        ctx.blendMode = .clear
                        ctx.stroke(slash(s), with: .color(.black),
                                   style: StrokeStyle(lineWidth: lw * 2.8, lineCap: .round))
                    }
                }
            }
            .overlay {
                if off {
                    Canvas { ctx, s in
                        ctx.stroke(slash(s), with: .foreground, style: StrokeStyle(lineWidth: lw, lineCap: .round))
                    }
                }
            }
            .frame(width: size, height: size)
    }

    private func slash(_ s: CGSize) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: s.width * 0.12, y: s.height * 0.1))
        p.addLine(to: CGPoint(x: s.width * 0.88, y: s.height * 0.9))
        return p
    }
}

struct NotchButton<Icon: View>: View {
    let help: String
    /// Plain = icon only, with a highlight on hover (used in the top strip).
    var plain = false
    var selected = false
    let action: () -> Void
    @ViewBuilder let icon: Icon
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: { Sounds.play(.press); action() }) {
            icon
                .font(.system(size: plain ? 14 : 12, weight: plain ? .semibold : .bold))
                .frame(width: 28, height: 28)
                .background(Circle().fill(.white.opacity(hovering ? 0.2 : (plain ? 0 : 0.1))))
                .overlay { if focused { Circle().strokeBorder(.white, lineWidth: 1.5) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focused($focused)
        .accessibilityLabel(help)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .foregroundStyle(.white.opacity(0.9))
        .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
    }
}

struct BatteryBadge: View {
    let info: BatteryInfo
    let prefs: Preferences
    let visible: Bool
    var rollOnMount = false
    var body: some View {
        HStack(spacing: 6) {
            BatteryPercentage(info: info, animated: prefs.dynamicCharging && prefs.rollingBatteryPercentage && visible,
                              width: nil, rollOnMount: rollOnMount)
            DynamicBatteryView(info: info, prefs: prefs, visible: visible && prefs.dynamicCharging, compact: true)
        }
        .font(.system(size: 13, weight: .semibold))
        .fixedSize(horizontal: true, vertical: false)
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
