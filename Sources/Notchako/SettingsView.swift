import AppKit
import Combine
import SwiftUI

/// Settings, poured out of the notch. Same black glass, rounded type and
/// springy motion as the rest of the notch. Every control is custom so it
/// matches the design and works inside the floating notch panel.
struct NotchSettingsView: View {
    let model: NotchModel
    private let loginItem: LoginItemController?
    @Namespace private var tabHighlight

    init(model: NotchModel, loginItem: LoginItemController? = nil) {
        self.model = model
        self.loginItem = loginItem
    }

    var body: some View {
        VStack(spacing: NotchModel.settingsTabGap) {
            ScrollView(.horizontal) {
                tabs
            }
            .scrollIndicators(.hidden)
            .fixedSize(horizontal: false, vertical: true)
            .frame(height: NotchModel.settingsTabHeight)

            ZStack(alignment: .top) {
                switch model.settingsTab {
                case .general: adaptivePane(.general) { GeneralPane(prefs: model.prefs, loginItem: loginItem) }.transition(.settingsPane)
                case .notch: adaptivePane(.notch) { NotchPane(prefs: model.prefs) }.transition(.settingsPane)
                case .music: adaptivePane(.music) { MusicPane(model: model) }.transition(.settingsPane)
                case .sounds: adaptivePane(.sounds) { SoundsPane(prefs: model.prefs) }.transition(.settingsPane)
                case .alerts: adaptivePane(.alerts) { AlertsPane(model: model) }.transition(.settingsPane)
                case .about: adaptivePane(.about) { AboutPane() }.transition(.settingsPane)
                #if EXTENSION_HOST
                case .extensions: adaptivePane(.extensions) { ExtensionsPane(host: model.extensions) }.transition(.settingsPane)
                #endif
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.top, NotchModel.settingsTopInset)
        .padding(.bottom, model.settingsBottomInset)
    }

    /// Every pane reports its intrinsic height, not the viewport height. The
    /// notch follows that measurement; a long pane remains scrollable at the cap.
    private func adaptivePane<Content: View>(_ tab: SettingsTab, @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    ceil(proxy.size.height)
                } action: { height in
                    model.recordSettingsPaneHeight(height, for: tab)
                }
                .padding(.bottom, NotchModel.settingsScrollPadding)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var tabs: some View {
            HStack(spacing: 2) {
                ForEach(SettingsTab.allCases) { tab in
                    TabPill(title: tab.rawValue, selected: model.settingsTab == tab, namespace: tabHighlight) {
                        model.selectTab(tab)
                    }
                }
                Spacer()
            }
    }
}

// MARK: - Panes

@MainActor
struct GeneralPane: View {
    @Bindable var prefs: Preferences
    @State private var loginItem: LoginItemController

    init(prefs: Preferences, loginItem: LoginItemController? = nil) {
        self.prefs = prefs
        _loginItem = State(initialValue: loginItem ?? LoginItemController())
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            Card {
                LoginItemSettingsRow(controller: loginItem)
                Row("Haptic feedback") { LiquidToggle(isOn: $prefs.hapticsEnabled) }
                Row("Open delay", detail: seconds(prefs.openDelay)) {
                    LiquidSlider(value: $prefs.openDelay, range: 0...0.5)
                }
                Row("Close delay", detail: seconds(prefs.closeDelay)) {
                    LiquidSlider(value: $prefs.closeDelay, range: 0.05...0.6)
                }
            }
            Card {
                Row("Mirror") { LiquidToggle(isOn: $prefs.showCameraButton) }
                Row("Style") {
                    Segmented(options: MirrorStyle.allCases, selection: $prefs.mirrorStyle) { style in
                        Text(style.title).font(.system(size: 12, weight: .semibold, design: .rounded))
                    }
                }
                .dimmed(!prefs.showCameraButton)
                Row("Shape") {
                    Segmented(options: MirrorShape.allCases, selection: $prefs.mirrorShape) { shape in
                        RoundedRectangle(cornerRadius: shape.cornerRadius(13), style: shape.style)
                            .stroke(lineWidth: 1.6)
                            .frame(width: 13, height: 13)
                            .help(shape.title)
                    }
                }
                .dimmed(!prefs.showCameraButton || prefs.mirrorStyle != .tiny)
                Row("Flip like a mirror") { LiquidToggle(isOn: $prefs.mirrorFlip) }
                    .dimmed(!prefs.showCameraButton)
            }
            HStack(spacing: 8) {
                PillButton("Quit Notchako", symbol: "power", tint: .red) { NSApp.terminate(nil) }
                Spacer()
                PillButton("Restore Defaults", symbol: "arrow.counterclockwise") {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { prefs.resetToDefaults() }
                }
            }
        }
    }
}

/// Actual system state, shared by the live General pane and isolated render tests.
@MainActor
struct LoginItemSettingsRow: View {
    let controller: LoginItemController

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Row("Launch at Login") {
                LiquidToggle(isOn: Binding(
                    get: { controller.status.isEnabled },
                    set: { controller.setEnabled($0) }
                ))
                .accessibilityLabel("Launch at Login")
                .accessibilityValue(controller.status.accessibilityValue)
                .accessibilityHint(controller.status.explanation ?? "Starts Notchako automatically after you log in.")
                .accessibilityAction { controller.setEnabled(!controller.status.isEnabled) }
                .dimmed(!controller.status.canToggle)
                .accessibilityIdentifier("settings.launchAtLogin.toggle")
            }
            if controller.needsHelp {
                if let explanation = controller.status.explanation {
                    Text(explanation)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.launchAtLogin.status")
                }
                if let errorMessage = controller.errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.launchAtLogin.error")
                }
                if controller.canOpenSettings {
                    HStack(spacing: 6) {
                        PillButton("Open Login Items", symbol: "gearshape") { controller.openSettings() }
                            .accessibilityIdentifier("settings.launchAtLogin.openSettings")
                        if controller.status.canRemove {
                            PillButton("Remove login item", symbol: "xmark.circle") { controller.setEnabled(false) }
                                .accessibilityIdentifier("settings.launchAtLogin.remove")
                        }
                    }
                }
                Spacer(minLength: 3)
            }
        }
        .onAppear { controller.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).receive(on: RunLoop.main)) { _ in
            controller.refresh()
        }
        // The notch is a nonactivating panel. Reopening General and switching
        // the frontmost application also reconcile approval changed externally.
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification).receive(on: RunLoop.main)) { _ in
            controller.refresh()
        }
    }
}

private struct NotchPane: View {
    @Bindable var prefs: Preferences

    var body: some View {
        Card {
            Row("Width", detail: points(prefs.expandedWidth)) {
                LiquidSlider(value: $prefs.expandedWidth, range: 480...640, step: 1)
            }
            Row("Height", detail: points(prefs.expandedHeight)) {
                LiquidSlider(value: $prefs.expandedHeight, range: 100...190, step: 1)
            }
            Row("Roundness", detail: points(prefs.cornerRadius)) {
                LiquidSlider(value: $prefs.cornerRadius, range: 16...64, step: 1)
            }
            Row("Bounciness", detail: percent(prefs.bounce / 0.45)) {
                LiquidSlider(value: $prefs.bounce, range: 0...0.45)
            }
            Row("Speed", detail: seconds(prefs.animationResponse)) {
                LiquidSlider(value: $prefs.animationResponse, range: 0.25...0.6)
            }
            Row("Shadow") { LiquidToggle(isOn: $prefs.showShadow) }
        }
    }
}

struct MusicPane: View {
    let model: NotchModel

    var body: some View {
        @Bindable var prefs = model.prefs
        VStack(alignment: .leading, spacing: 10) {
            Card {
                Row("Show now playing") { LiquidToggle(isOn: $prefs.showNowPlaying) }
                Row("Show while closed") { LiquidToggle(isOn: $prefs.showMusicActivity) }
                    .dimmed(!prefs.showNowPlaying)
                Row("Bars") {
                    Segmented(options: VisualizerMode.allCases, selection: $prefs.visualizerMode) { mode in
                        Text(mode.title).font(.system(size: 12, weight: .semibold, design: .rounded))
                    }
                }
                .dimmed(!prefs.showNowPlaying)
                Row("Colour from album art") { LiquidToggle(isOn: $prefs.tintFromArtwork) }
                    .dimmed(!prefs.showNowPlaying)
                Row("Show app icon") { LiquidToggle(isOn: $prefs.showSourceIcon) }
                    .dimmed(!prefs.showNowPlaying)
            }
            Text(status)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .help(status)
            if prefs.showNowPlaying && model.nowPlaying.canRetryPermissions {
                PillButton("Retry music access", symbol: "arrow.clockwise") {
                    model.nowPlaying.retryPermissions()
                }
                .accessibilityLabel("Retry music access")
                .accessibilityHint("Check permission to control running music apps")
                Text("Open your music app first. Only retry when you want to check its Automation access.")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
            #if EXTENSION_HOST
            // The live bars need system audio, which this build leaves to the
            // Browser Live Audio extension. In Direct it also follows browsers;
            // the App Store edition keeps its own now playing.
            HStack(spacing: 6) {
                Text(ExtensionsPane.musicNote)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                PillButton("Extensions", symbol: "puzzlepiece.extension") { model.selectTab(.extensions) }
            }
            #elseif APPSTORE
            // The App Store only allows public APIs, which can't see browsers.
            VStack(alignment: .leading, spacing: 6) {
                Text("Browser music requires Notchako Direct and the separately installed Browser Live Audio companion. Enable it in Extensions; live bars also require audio permission.")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    LinkText("Direct", url: AppInfo.githubDownload)
                    LinkText("Browser Live Audio", url: AppInfo.browserAudioDownload)
                }
            }
            #endif
        }
    }

    private var status: String {
        #if !APPSTORE && !EXTENSION_HOST
        // Only the GitHub build has a helper that can go missing.
        if !model.nowPlaying.isAvailable { return "Music helper not found. Build with scripts/bundle.sh." }
        #endif
        if let info = model.nowPlaying.info {
            return (info.playing ? "Playing: " : "Paused: ") + info.title
        }
        #if EXTENSION_HOST
        return model.nowPlaying.supportedApps
        #else
        return model.nowPlaying.supportedApps + " \"Live audio\" makes the bars follow the beat."
        #endif
    }
}

private struct SoundsPane: View {
    @Bindable var prefs: Preferences

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Card {
                Row("Sounds") { LiquidToggle(isOn: $prefs.soundsEnabled) }
                Row("Volume", detail: percent(prefs.soundVolume)) {
                    LiquidSlider(value: $prefs.soundVolume, range: 0.05...1)
                }
                .dimmed(!prefs.soundsEnabled)
                Row("Bubble size", detail: pitchLabel) {
                    // Right = bigger, deeper pop. Left = smaller, higher pop.
                    LiquidSlider(value: Binding(get: { 2 - prefs.soundPitch }, set: { prefs.soundPitch = 2 - $0 }),
                                 range: 0...1.5)
                }
                .dimmed(!prefs.soundsEnabled)
                Row("Pop on hover") { LiquidToggle(isOn: $prefs.hoverSounds) }
                    .dimmed(!prefs.soundsEnabled)
                Row("Pop on click") { LiquidToggle(isOn: $prefs.clickSounds) }
                    .dimmed(!prefs.soundsEnabled)
            }
            HStack(spacing: 6) {
                Text("Try it").font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
                PillButton("Hover", symbol: "cursorarrow.rays", clickSound: false) { Sounds.play(.hover) }
                PillButton("Click", symbol: "cursorarrow.click", clickSound: false) { Sounds.play(.press) }
                PillButton("Reset", symbol: "arrow.counterclockwise") {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) {
                        prefs.soundVolume = Preferences.Defaults.soundVolume
                        prefs.soundPitch = Preferences.Defaults.soundPitch
                    }
                }
            }
            .dimmed(!prefs.soundsEnabled)
        }
        // Hear the change while you drag.
        .onChange(of: prefs.soundVolume) { Sounds.play(.press) }
        .onChange(of: prefs.soundPitch) { Sounds.play(.press) }
    }

    private var pitchLabel: String {
        let p = prefs.soundPitch
        if abs(p - 1) < 0.05 { return "Original" }
        return p < 1 ? "Bigger" : "Smaller"
    }
}

private struct AlertsPane: View {
    let model: NotchModel
    @State private var previewVisible = false
    @State private var previewPercent = 45.0
    @State private var previewState = BatteryInfo.State.charging
    @State private var previewBlocked = false

    private var previewInfo: BatteryInfo {
        BatteryInfo(percent: Int(previewPercent), isCharging: previewState == .charging,
                    isPluggedIn: previewState != .discharging,
                    isCharged: previewState == .fullyCharged,
                    minutesToFull: previewState == .charging ? 42 : nil)
    }
    var body: some View {
        @Bindable var prefs = model.prefs
        VStack(alignment: .leading, spacing: 10) {
            Card {
                Row("Dynamic Charging") { LiquidToggle(isOn: $prefs.dynamicCharging) }
                Row("Charger connected") { LiquidToggle(isOn: $prefs.chargingAlert) }
                Row("Full Battery Notification") { LiquidToggle(isOn: $prefs.fullChargeAlert) }
                Row("Low battery") { LiquidToggle(isOn: $prefs.lowBatteryAlert) }
                Row("Warn at") { LiquidStepper(value: $prefs.lowBatteryThreshold, range: 5...50, step: 5, suffix: "%") }
                Row("Charging Presentation Duration", detail: seconds(prefs.peekDuration, decimals: 1)) {
                    LiquidSlider(value: $prefs.peekDuration, range: 1...10)
                }
                PillButton("Preview Charging Animation", symbol: "bolt.circle") {
                    previewBlocked = !model.previewChargingAnimation()
                }
                Text("Simulated; no changes to Mac battery or power settings.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                if !prefs.dynamicCharging || !prefs.showTimeToFull {
                    Text("Enable Dynamic Charging and Estimated Time Until Full to preview the ETA transition.")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                if previewBlocked {
                    Text("Music or a live alert is showing. Try again when it finishes.")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            Card {
                Row("Animated Battery Fill") { LiquidToggle(isOn: $prefs.animatedBatteryFill) }
                Row("Dynamic Battery Colors") { LiquidToggle(isOn: $prefs.dynamicBatteryColors) }
                Row("Rolling Percentage Animation") { LiquidToggle(isOn: $prefs.rollingBatteryPercentage) }
                Row("Charging Energy Effect") { LiquidToggle(isOn: $prefs.chargingEnergyEffect) }
                Row("Show Estimated Time Until Full") { LiquidToggle(isOn: $prefs.showTimeToFull) }
                Row("Charging Milestone Notifications") { LiquidToggle(isOn: $prefs.chargingMilestones) }
                Row("Playful Charging Messages") { LiquidToggle(isOn: $prefs.playfulChargingMessages) }
                Row("Additional Charging Details") { LiquidToggle(isOn: $prefs.expandedCharging) }
                Row("Keep Compact Battery Visible") { LiquidToggle(isOn: $prefs.keepBatteryWhileCharging) }
            }
            Card {
                Text("Battery preview · Simulated").font(.system(size: 12, weight: .semibold))
                ChargingPresentation(info: previewInfo, prefs: prefs, expanded: prefs.expandedCharging,
                                     visible: previewVisible && !model.displaySleeping, compactBanner: true)
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .onScrollVisibilityChange { previewVisible = $0 }
                Row("Percentage", detail: "\(Int(previewPercent))%") {
                    LiquidSlider(value: $previewPercent, range: 0...100)
                }
                Picker("State", selection: $previewState) {
                    Text("On battery").tag(BatteryInfo.State.discharging)
                    Text("Charging").tag(BatteryInfo.State.charging)
                    Text("Plugged in").tag(BatteryInfo.State.pluggedIn)
                    Text("Full").tag(BatteryInfo.State.fullyCharged)
                }
                .pickerStyle(.segmented)
                Text("Preview controls only. Your Mac's battery settings are unchanged.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
    }
}

private struct AboutPane: View {
    var body: some View {
        VStack(spacing: 4) {
            AppLogo(size: 52)
            Text(AppInfo.name).font(.system(size: 22, weight: .bold, design: .rounded))
            Text("Version \(AppInfo.version) · Your notch, but effortlessly cool.")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
            Card {
                Row("Created by") {
                    Text(AppInfo.creator).font(.system(size: 13, weight: .semibold, design: .rounded))
                }
                Row("Contact") {
                    LinkText(AppInfo.email, url: URL(string: "mailto:\(AppInfo.email)")!)
                }
                Row("Source") {
                    LinkText("github.com/fnzh-i/Notchako-Unbothered-Notch", url: AppInfo.github)
                }
            }
            .padding(.top, 6)
            #if DIRECT_UPDATER
            DirectUpdateSettings().padding(.top, 6)
            #endif
            PrivacyCard().padding(.top, 6)
            NotakoNote().padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Local first: what Notchako does (and doesn't do) with your stuff.
private struct PrivacyCard: View {
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text("Local first and private")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                Text(AppInfo.privacyDescription)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
                Link("Privacy Policy", destination: AppInfo.privacyPolicy)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.green)
                    .accessibilityHint("Opens the privacy policy in your browser")
                    .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.07)))
    }
}

/// A quick note about Notako, the app the Notes widget is styled after.
private struct NotakoNote: View {
    @State private var hovering = false

    var body: some View {
        Button(action: Notako.openAppStore) {
            HStack(spacing: 8) {
                TakoMark().frame(height: 20)
                (Text("Like the Notes widget? Try ")
                    + Text("Notako").foregroundColor(Notako.gold).bold()
                    + Text(" on the App Store"))
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(hovering ? 0.9 : 0.6))
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Notako.gold)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(.white.opacity(hovering ? 0.1 : 0.05)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help("Get Notako on the App Store")
    }
}

// MARK: - Building blocks

/// The app logo: from the app bundle's icon when packaged, else the running icon.
struct AppLogo: View {
    let size: CGFloat
    var body: some View {
        Image(nsImage: AppInfo.logo ?? NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

/// Tappable link text in the notch's accent green.
private struct LinkText: View {
    let title: String
    let url: URL
    @State private var hovering = false

    init(_ title: String, url: URL) {
        self.title = title
        self.url = url
    }

    var body: some View {
        Button { NSWorkspace.shared.open(url) } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(.green.opacity(hovering ? 1 : 0.85))
            .underline(hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
    }
}

struct Card<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                    if i > 0 { Rectangle().fill(.white.opacity(0.07)).frame(height: 1) }
                    row
                }
            }
        }
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.07)))
    }
}

struct Row<Control: View>: View {
    let title: String
    let detail: String?
    @ViewBuilder let control: Control

    init(_ title: String, detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.88))
            Spacer(minLength: 8)
            if let detail {
                Text(detail)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(width: 44, alignment: .trailing)
            }
            control
        }
        .frame(height: 34)
    }
}

/// Pill-style picker whose highlight slides between options.
private struct Segmented<Value: Hashable, Label: View>: View {
    let options: [Value]
    @Binding var selection: Value
    @ViewBuilder let label: (Value) -> Label
    @Namespace private var highlight

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                label(option)
                    .frame(minWidth: 22)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .foregroundStyle(.white.opacity(selection == option ? 1 : 0.5))
                    .background {
                        if selection == option {
                            Capsule().fill(.white.opacity(0.18))
                                .matchedGeometryEffect(id: "segment", in: highlight)
                        }
                    }
                    .contentShape(Capsule())
                    .onTapGesture {
                        Sounds.play(.press)
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { selection = option }
                    }
            }
        }
        .padding(2)
        .background(Capsule().fill(.white.opacity(0.08)))
    }
}

extension View {
    /// Fades and disables a row whose setting doesn't apply right now.
    func dimmed(_ off: Bool) -> some View {
        opacity(off ? 0.4 : 1).disabled(off)
    }
}

private struct TabPill: View {
    let title: String
    let selected: Bool
    let namespace: Namespace.ID
    let action: () -> Void

    var body: some View {
        Button(action: { Sounds.play(.press); action() }) {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(.white.opacity(selected ? 1 : 0.5))
                .background {
                    if selected {
                        // The highlight slides between tabs like a bead of liquid.
                        Capsule().fill(.white.opacity(0.15))
                            .matchedGeometryEffect(id: "tab", in: namespace)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.38, dampingFraction: 0.72), value: selected)
    }
}

/// Toggle whose knob stretches like a droplet while it slides.
struct LiquidToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        Capsule()
            .fill(isOn ? Color.green : .white.opacity(0.16))
            .frame(width: 38, height: 22)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(.white)
                    .keyframeAnimator(initialValue: 18.0, trigger: isOn) { knob, width in
                        knob.frame(width: width, height: 18)
                    } keyframes: { _ in
                        CubicKeyframe(25, duration: 0.12)
                        SpringKeyframe(18, duration: 0.32, spring: .bouncy)
                    }
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                    .padding(2)
            }
            .contentShape(Capsule())
            .onTapGesture {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.68)) { isOn.toggle() }
                Sounds.play(.press)      // after toggling, so switching sounds off stays silent
            }
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// iOS-style fill slider: no knob, the track swells while you drag it.
private struct LiquidSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    @State private var dragging = false

    var body: some View {
        GeometryReader { g in
            let span = range.upperBound - range.lowerBound
            let fraction = min(max((value - range.lowerBound) / span, 0), 1)
            let thickness: CGFloat = dragging ? 10 : 6
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.14))
                Capsule().fill(.white.opacity(dragging ? 1 : 0.85))
                    .frame(width: max(g.size.width * fraction, thickness))
            }
            .frame(height: thickness)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        dragging = true
                        let f = min(max(drag.location.x / g.size.width, 0), 1)
                        var v = range.lowerBound + Double(f) * span
                        if let step { v = (v / step).rounded() * step }
                        value = min(max(v, range.lowerBound), range.upperBound)
                    }
                    .onEnded { _ in dragging = false }
            )
            .animation(.spring(response: 0.28, dampingFraction: 0.62), value: dragging)
        }
        .frame(width: 160, height: 22)
    }
}

private struct LiquidStepper: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int
    let suffix: String

    var body: some View {
        HStack(spacing: 8) {
            round("minus") { value = max(range.lowerBound, value - step) }
            Text("\(value)\(suffix)")
                .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                .contentTransition(.numericText(value: Double(value)))
                .frame(width: 40)
            round("plus") { value = min(range.upperBound, value + step) }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: value)
    }

    private func round(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: { Sounds.play(.press); action() }) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(.white.opacity(0.14)))
        }
        .buttonStyle(.plain)
    }
}

struct PillButton: View {
    let title: String
    let symbol: String
    var tint: Color = .white
    /// False when the action plays its own sound.
    var clickSound = true
    let action: () -> Void
    @State private var hovering = false

    init(_ title: String, symbol: String, tint: Color = .white, clickSound: Bool = true,
         action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
        self.clickSound = clickSound
        self.action = action
    }

    var body: some View {
        Button(action: { if clickSound { Sounds.play(.press) }; action() }) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .foregroundStyle(tint == .white ? .white : tint)
                .background(Capsule().fill(.white.opacity(hovering ? 0.2 : 0.1)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

// MARK: - Formatting & transitions

private func seconds(_ v: Double, decimals: Int = 2) -> String {
    v.formatted(.number.precision(.fractionLength(decimals))) + "s"
}
private func points(_ v: Double) -> String { "\(Int(v.rounded()))" }
private func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

extension AnyTransition {
    /// Tabs slide in from below through a soft blur, like they surface from the liquid.
    static var settingsPane: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: PaneSurface(active: true), identity: PaneSurface(active: false))
                .animation(.smooth(duration: 0.32).delay(0.06)),
            removal: .opacity.animation(.easeOut(duration: 0.1))
        )
    }
}

private struct PaneSurface: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        content
            .blur(radius: active ? 6 : 0)
            .opacity(active ? 0 : 1)
            .offset(y: active ? 14 : 0)
    }
}
