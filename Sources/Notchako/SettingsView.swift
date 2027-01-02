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
    @FocusState private var focusedTab: SettingsTab?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: NotchModel, loginItem: LoginItemController? = nil) {
        self.model = model
        self.loginItem = loginItem
    }

    var body: some View {
        VStack(spacing: NotchModel.settingsTabGap) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) { tabs }
                    .scrollIndicators(.hidden)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(height: NotchModel.settingsTabHeight)
                    .onChange(of: focusedTab) { _, tab in
                        if let tab { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) { proxy.scrollTo(tab) } }
                    }
            }

            ZStack(alignment: .top) {
                switch model.settingsTab {
                case .general: adaptivePane(.general) { GeneralPane(prefs: model.prefs, loginItem: loginItem) }.transition(reduceMotion ? .identity : .settingsPane)
                case .notch: adaptivePane(.notch) { NotchPane(prefs: model.prefs) }.transition(reduceMotion ? .identity : .settingsPane)
                case .music: adaptivePane(.music) { MusicPane(model: model) }.transition(reduceMotion ? .identity : .settingsPane)
                case .sounds: adaptivePane(.sounds) { SoundsPane(prefs: model.prefs) }.transition(reduceMotion ? .identity : .settingsPane)
                case .alerts: adaptivePane(.alerts) { AlertsPane(model: model) }.transition(reduceMotion ? .identity : .settingsPane)
                case .about: adaptivePane(.about) { AboutPane() }.transition(reduceMotion ? .identity : .settingsPane)
                #if EXTENSION_HOST
                case .extensions: adaptivePane(.extensions) { ExtensionsPane(host: model.extensions) }.transition(reduceMotion ? .identity : .settingsPane)
                #endif
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.top, NotchModel.settingsTopInset)
        .padding(.bottom, model.settingsBottomInset)
        .onAppear { focusForKeyboardEntry() }
        .onChange(of: model.keyboardEntryGeneration) { focusForKeyboardEntry() }
    }

    private func focusForKeyboardEntry() {
        guard model.keyboardSessionActive, model.keyboardEntryDestination == .settings else { return }
        focusedTab = model.settingsTab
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
                    TabPill(tab: tab, selected: model.settingsTab == tab, namespace: tabHighlight,
                            focus: $focusedTab, move: { direction in moveTab(from: tab, direction: direction) }) {
                        if model.settingsTab != tab { model.selectTab(tab) }
                    }
                    .id(tab)
                }
                Spacer()
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Settings tabs")
    }

    private func moveTab(from tab: SettingsTab, direction: Int) {
        let tabs = SettingsTab.allCases
        guard let index = tabs.firstIndex(of: tab) else { return }
        let next = tabs[(index + direction + tabs.count) % tabs.count]
        focusedTab = next
        if model.settingsTab != next { model.selectTab(next) }
    }
}

// MARK: - Panes

@MainActor
struct GeneralPane: View {
    @Bindable var prefs: Preferences
    @State private var loginItem: LoginItemController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                    LiquidSlider(value: $prefs.openDelay, range: 0...0.5, keyboardStep: 0.01)
                }
                Row("Close delay", detail: seconds(prefs.closeDelay)) {
                    LiquidSlider(value: $prefs.closeDelay, range: 0.05...0.6, keyboardStep: 0.01)
                }
            }
            Card {
                Row("Mirror") { LiquidToggle(isOn: $prefs.showCameraButton) }
                Row("Style", accessibilityTitle: "Mirror style") {
                    Segmented(options: MirrorStyle.allCases, selection: $prefs.mirrorStyle, optionTitle: { $0.title }) { style in
                        Text(style.title).font(.system(size: 12, weight: .semibold, design: .rounded))
                    }
                }
                .dimmed(!prefs.showCameraButton)
                Row("Shape", accessibilityTitle: "Mirror shape") {
                    Segmented(options: MirrorShape.allCases, selection: $prefs.mirrorShape, optionTitle: { $0.title }) { shape in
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
                    withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.75)) { prefs.resetToDefaults() }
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
                ), title: "Launch at Login", valueDescription: controller.status.accessibilityValue,
                   hint: controller.status.explanation ?? "Starts Notchako automatically after you log in.")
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
                LiquidSlider(value: $prefs.bounce, range: 0...0.45, keyboardStep: 0.0045)
            }
            Row("Speed", detail: seconds(prefs.animationResponse)) {
                LiquidSlider(value: $prefs.animationResponse, range: 0.25...0.6, keyboardStep: 0.01)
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
                Row("Bars", accessibilityTitle: "Music bars mode") {
                    Segmented(options: VisualizerMode.allCases, selection: $prefs.visualizerMode, optionTitle: { $0.title }) { mode in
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
                .foregroundStyle(.white.opacity(0.68))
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
                    .foregroundStyle(.white.opacity(0.68))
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
                    .foregroundStyle(.white.opacity(0.72))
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Card {
                Row("Sounds") { LiquidToggle(isOn: $prefs.soundsEnabled) }
                Row("Volume", detail: percent(prefs.soundVolume), accessibilityTitle: "Sound volume") {
                    LiquidSlider(value: $prefs.soundVolume, range: 0.05...1, keyboardStep: 0.01)
                }
                .dimmed(!prefs.soundsEnabled)
                Row("Bubble size", detail: pitchLabel) {
                    // Right = bigger, deeper pop. Left = smaller, higher pop.
                    LiquidSlider(value: Binding(get: { 2 - prefs.soundPitch }, set: { prefs.soundPitch = 2 - $0 }),
                                 range: 0...1.5, keyboardStep: 0.05)
                }
                .dimmed(!prefs.soundsEnabled)
                Row("Pop on hover") { LiquidToggle(isOn: $prefs.hoverSounds) }
                    .dimmed(!prefs.soundsEnabled)
                Row("Pop on click") { LiquidToggle(isOn: $prefs.clickSounds) }
                    .dimmed(!prefs.soundsEnabled)
            }
            HStack(spacing: 6) {
                Text("Try it").font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                PillButton("Hover", symbol: "cursorarrow.rays", clickSound: false) { Sounds.play(.hover) }
                PillButton("Click", symbol: "cursorarrow.click", clickSound: false) { Sounds.play(.press) }
                PillButton("Reset", symbol: "arrow.counterclockwise") {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.75)) {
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
                Row("Warn at", accessibilityTitle: "Low battery warning threshold") { LiquidStepper(value: $prefs.lowBatteryThreshold, range: 5...50, step: 5, suffix: "%") }
                Row("Charging Presentation Duration", detail: seconds(prefs.peekDuration, decimals: 1)) {
                    LiquidSlider(value: $prefs.peekDuration, range: 1...10, keyboardStep: 0.1)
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
                Row("Percentage", detail: "\(Int(previewPercent))%", accessibilityTitle: "Simulated battery percentage") {
                    LiquidSlider(value: $previewPercent, range: 0...100, keyboardStep: 1)
                }
                Picker("Simulated battery state", selection: $previewState) {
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
                .foregroundStyle(.white.opacity(0.7))
            Card {
                Row("Created by", labelsControl: false) {
                    Text(AppInfo.creator).font(.system(size: 13, weight: .semibold, design: .rounded))
                }
                Row("Contact", labelsControl: false) {
                    LinkText(AppInfo.email, url: URL(string: "mailto:\(AppInfo.email)")!)
                }
                Row("Source", labelsControl: false) {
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
                    .foregroundStyle(.white.opacity(0.72))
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
    @FocusState private var focused: Bool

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
        .focused($focused)
        .settingFocusOutline(focused)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isLink)
        .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
    }
}

/// Shared row context labels actual interactive controls without exposing the
/// same visible title and readout as separate redundant VoiceOver elements.
private struct SettingsControlContext: Sendable {
    var title = "Setting"
    var detail: String?
}
private struct SettingsControlContextKey: EnvironmentKey {
    static let defaultValue = SettingsControlContext()
}
private extension EnvironmentValues {
    var settingsControlContext: SettingsControlContext {
        get { self[SettingsControlContextKey.self] }
        set { self[SettingsControlContextKey.self] = newValue }
    }
}

/// One shared bounded adjustment path for pointer, keyboard and AX writes.
/// Programmatic restoration is read-only until an actual user adjustment.
enum SettingsControlValue {
    @MainActor @discardableResult
    static func writeIfChanged<Value: Equatable>(_ proposed: Value, to binding: Binding<Value>, enabled: Bool) -> Bool {
        guard enabled, binding.wrappedValue != proposed else { return false }
        binding.wrappedValue = proposed
        return true
    }

    static func slider(_ proposed: Double, range: ClosedRange<Double>, step: Double?) -> Double? {
        guard proposed.isFinite, range.lowerBound.isFinite, range.upperBound.isFinite,
              range.lowerBound < range.upperBound else { return nil }
        var value = min(max(proposed, range.lowerBound), range.upperBound)
        if let step, step.isFinite, step > 0, value != range.lowerBound, value != range.upperBound {
            value = range.lowerBound + ((value - range.lowerBound) / step).rounded() * step
        }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    static func pointer(_ position: CGFloat, width: CGFloat, range: ClosedRange<Double>, step: Double?, rightToLeft: Bool) -> Double? {
        guard position.isFinite, width.isFinite, width > 0 else { return nil }
        let fraction = min(max(Double(position / width), 0), 1)
        return slider(range.lowerBound + (rightToLeft ? 1 - fraction : fraction) * (range.upperBound - range.lowerBound), range: range, step: step)
    }

    static func stepper(_ value: Int, direction: Int, range: ClosedRange<Int>, step: Int) -> Int {
        guard step > 0, direction != 0 else { return min(max(value, range.lowerBound), range.upperBound) }
        let (candidate, overflow) = direction > 0 ? value.addingReportingOverflow(step) : value.subtractingReportingOverflow(step)
        if overflow { return direction > 0 ? range.upperBound : range.lowerBound }
        return min(max(candidate, range.lowerBound), range.upperBound)
    }
}

private struct SettingFocusOutline: ViewModifier {
    let focused: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        content.overlay {
            if focused {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(.white.opacity(contrast == .increased ? 1 : 0.9), lineWidth: 2)
                    .padding(1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}
private extension View {
    func settingFocusOutline(_ focused: Bool) -> some View { modifier(SettingFocusOutline(focused: focused)) }
}

struct Card<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                    if i > 0 { Rectangle().fill(.white.opacity(contrast == .increased ? 0.22 : 0.07)).frame(height: 1).accessibilityHidden(true) }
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
    let accessibilityTitle: String?
    let labelsControl: Bool
    @ViewBuilder let control: Control
    @Environment(\.colorSchemeContrast) private var contrast

    init(_ title: String, detail: String? = nil, accessibilityTitle: String? = nil,
         labelsControl: Bool = true, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.accessibilityTitle = accessibilityTitle
        self.labelsControl = labelsControl
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(contrast == .increased ? 1 : 0.88))
                .accessibilityHidden(labelsControl)
            Spacer(minLength: 8)
            if let detail {
                Text(detail)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(contrast == .increased ? 0.95 : 0.68))
                    .frame(width: 44, alignment: .trailing)
                    .accessibilityHidden(labelsControl)
            }
            control.environment(\.settingsControlContext, SettingsControlContext(title: accessibilityTitle ?? title, detail: detail))
        }
        .frame(height: 34)
    }
}

/// Pill-style picker. Native Picker representation supplies radio roles,
/// labels and selection; visible keyboard-operable buttons keep the design.
struct Segmented<Value: Hashable, Label: View>: View {
    let options: [Value]
    @Binding var selection: Value
    let optionTitle: (Value) -> String
    @ViewBuilder let label: (Value) -> Label
    @Namespace private var highlight
    @FocusState private var focused: Value?
    @Environment(\.settingsControlContext) private var context
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.layoutDirection) private var layoutDirection

    private func select(_ option: Value) {
        guard enabled, options.contains(option), selection != option else { return }
        withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.75)) {
            _ = SettingsControlValue.writeIfChanged(option, to: $selection, enabled: enabled)
        }
        Sounds.play(.press)
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                Button { select(option) } label: {
                    label(option)
                        .frame(minWidth: 22)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .foregroundStyle(.white.opacity(selection == option ? 1 : contrast == .increased ? 0.95 : 0.72))
                        .background {
                            if selection == option {
                                if reduceMotion { Capsule().fill(.white.opacity(0.18)) }
                                else { Capsule().fill(.white.opacity(0.18)).matchedGeometryEffect(id: "segment", in: highlight) }
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .focused($focused, equals: option)
                .settingFocusOutline(focused == option)
                .onKeyPress(.leftArrow) { move(from: option, direction: layoutDirection == .rightToLeft ? 1 : -1) }
                .onKeyPress(.rightArrow) { move(from: option, direction: layoutDirection == .rightToLeft ? -1 : 1) }
            }
        }
        .padding(2)
        .background(Capsule().fill(.white.opacity(0.08)))
        .onChange(of: enabled) { _, enabled in if !enabled { focused = nil } }
        .accessibilityRepresentation {
            Picker(context.title, selection: Binding(get: { selection }, set: select)) {
                ForEach(options, id: \.self) { option in Text(optionTitle(option)).tag(option) }
            }
            .pickerStyle(.segmented)
            .disabled(!enabled)
        }
    }

    private func move(from option: Value, direction: Int) -> KeyPress.Result {
        guard enabled, let index = options.firstIndex(of: option), !options.isEmpty else { return .ignored }
        let next = options[(index + direction + options.count) % options.count]
        focused = next
        select(next)
        return .handled
    }
}

private struct DimmedSetting: ViewModifier {
    let off: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        content.opacity(off ? (contrast == .increased ? 0.65 : 0.45) : 1).disabled(off)
    }
}
extension View {
    /// Fades and disables a row whose setting doesn't apply right now.
    func dimmed(_ off: Bool) -> some View { modifier(DimmedSetting(off: off)) }
}

private struct TabPill: View {
    let tab: SettingsTab
    let selected: Bool
    let namespace: Namespace.ID
    let focus: FocusState<SettingsTab?>.Binding
    let move: (Int) -> Void
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        Button(action: { if !selected { Sounds.play(.press); action() } }) {
            Text(tab.rawValue)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(.white.opacity(selected ? 1 : contrast == .increased ? 0.95 : 0.72))
                .background {
                    if selected {
                        if reduceMotion { Capsule().fill(.white.opacity(0.15)) }
                        else { Capsule().fill(.white.opacity(0.15)).matchedGeometryEffect(id: "tab", in: namespace) }
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focused(focus, equals: tab)
        .settingFocusOutline(focus.wrappedValue == tab)
        .accessibilityLabel(tab.rawValue)
        .accessibilityIdentifier("settings.tab.\(tab.rawValue.lowercased())")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .onKeyPress(.leftArrow) { move(layoutDirection == .rightToLeft ? 1 : -1); return .handled }
        .onKeyPress(.rightArrow) { move(layoutDirection == .rightToLeft ? -1 : 1); return .handled }
        .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.72), value: selected)
    }
}

/// A native Toggle accessibility representation with the original droplet
/// switch appearance and a real keyboard-activatable visible button.
struct LiquidToggle: View {
    @Binding var isOn: Bool
    var title: String? = nil
    var valueDescription: String? = nil
    var hint: String? = nil
    @Environment(\.settingsControlContext) private var context
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focused: Bool

    private func set(_ value: Bool) {
        guard enabled, value != isOn else { return }
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.68)) {
            _ = SettingsControlValue.writeIfChanged(value, to: $isOn, enabled: enabled)
        }
        Sounds.play(.press) // after toggling, so switching sounds off stays silent
    }

    var body: some View {
        Button { set(!isOn) } label: {
            Capsule()
                .fill(isOn ? Color.green : .white.opacity(contrast == .increased ? 0.35 : 0.16))
                .frame(width: 38, height: 22)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Group {
                        if reduceMotion { Capsule().fill(.white).frame(width: 18, height: 18) }
                        else {
                            Capsule().fill(.white)
                                .keyframeAnimator(initialValue: 18.0, trigger: isOn) { knob, width in
                                    knob.frame(width: width, height: 18)
                                } keyframes: { _ in
                                    CubicKeyframe(25, duration: 0.12)
                                    SpringKeyframe(18, duration: 0.32, spring: .bouncy)
                                }
                        }
                    }
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                    .padding(2)
                }
                .overlay { if contrast == .increased { Capsule().strokeBorder(.white.opacity(0.8), lineWidth: 1) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focused($focused)
        .settingFocusOutline(focused)
        .onChange(of: enabled) { _, enabled in if !enabled { focused = false } }
        .accessibilityRepresentation {
            let toggle = Toggle(title ?? context.title, isOn: Binding(get: { isOn }, set: set))
                .toggleStyle(.switch)
                .disabled(!enabled)
                .accessibilityHint(hint ?? "")
            if let valueDescription { toggle.accessibilityValue(valueDescription) } else { toggle }
        }
    }
}

/// The fill-only slider preserves continuous pointer adjustment while native
/// Slider accessibility and physical arrows share one bounded write path.
struct LiquidSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    var keyboardStep: Double? = nil
    @State private var dragging = false
    @FocusState private var focused: Bool
    @Environment(\.settingsControlContext) private var context
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.layoutDirection) private var layoutDirection

    private var fineStep: Double { keyboardStep ?? step ?? (range.upperBound - range.lowerBound) / 100 }
    private func set(_ proposed: Double) {
        guard enabled, let next = SettingsControlValue.slider(proposed, range: range, step: step), next != value else { return }
        SettingsControlValue.writeIfChanged(next, to: $value, enabled: enabled)
    }
    private func adjust(_ direction: Double) -> KeyPress.Result {
        guard enabled else { return .ignored }
        set(value + fineStep * direction)
        return .handled
    }

    var body: some View {
        GeometryReader { g in
            let span = range.upperBound - range.lowerBound
            let fraction = value.isFinite && span > 0 ? min(max((value - range.lowerBound) / span, 0), 1) : 0
            let thickness: CGFloat = dragging ? 10 : 6
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(contrast == .increased ? 0.35 : 0.14))
                Capsule().fill(.white.opacity(dragging || contrast == .increased ? 1 : 0.85))
                    .frame(width: min(g.size.width, max(g.size.width * fraction, thickness)))
            }
            .frame(height: thickness)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    guard enabled else { return }
                    dragging = true
                    focused = true
                    if let next = SettingsControlValue.pointer(drag.location.x, width: g.size.width, range: range,
                                                                step: step, rightToLeft: layoutDirection == .rightToLeft) { set(next) }
                }.onEnded { _ in dragging = false })
            .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.62), value: dragging)
        }
        .frame(width: 160, height: 22)
        .focusable(enabled)
        .focused($focused)
        .settingFocusOutline(focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { key in
            switch key.key {
            case .leftArrow: adjust(layoutDirection == .rightToLeft ? 1 : -1)
            case .rightArrow: adjust(layoutDirection == .rightToLeft ? -1 : 1)
            case .upArrow: adjust(1)
            case .downArrow: adjust(-1)
            default: .ignored
            }
        }
        .onKeyPress(.home) { guard enabled else { return .ignored }; set(range.lowerBound); return .handled }
        .onKeyPress(.end) { guard enabled else { return .ignored }; set(range.upperBound); return .handled }
        .onChange(of: enabled) { _, enabled in if !enabled { dragging = false; focused = false } }
        .accessibilityRepresentation {
            Slider(value: Binding(get: { value }, set: set), in: range, step: fineStep) { Text(context.title) }
                .disabled(!enabled)
                // Preserve the native numeric adjustable value and supplement
                // it with the row's actual unit/formatted readout.
                .accessibilityHint(context.detail.map { "Current value: \($0)" } ?? "")
        }
    }
}

struct LiquidStepper: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int
    let suffix: String
    @FocusState private var focusedPart: Bool?
    @Environment(\.settingsControlContext) private var context
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private func set(_ proposed: Int) {
        let next = min(max(proposed, range.lowerBound), range.upperBound)
        guard enabled, next != value else { return }
        SettingsControlValue.writeIfChanged(next, to: $value, enabled: enabled)
        Sounds.play(.press)
    }

    var body: some View {
        HStack(spacing: 8) {
            round("minus", increase: false)
            Text("\(value)\(suffix)")
                .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                .contentTransition(reduceMotion ? .identity : .numericText(value: Double(value)))
                .frame(width: 40)
            round("plus", increase: true)
        }
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.75), value: value)
        .onChange(of: enabled) { _, enabled in if !enabled { focusedPart = nil } }
        .accessibilityRepresentation {
            Stepper(context.title, value: Binding(get: { value }, set: set), in: range, step: step)
                .disabled(!enabled)
                .accessibilityHint("Current value: \(value)\(suffix)")
        }
    }

    private func round(_ symbol: String, increase: Bool) -> some View {
        let atLimit = increase ? value >= range.upperBound : value <= range.lowerBound
        return Button { set(SettingsControlValue.stepper(value, direction: increase ? 1 : -1, range: range, step: step)) } label: {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(.white.opacity(contrast == .increased ? 0.28 : 0.14)))
        }
        .buttonStyle(.plain)
        .disabled(atLimit || !enabled)
        .opacity(atLimit ? 0.5 : 1)
        .focused($focusedPart, equals: increase)
        .settingFocusOutline(focusedPart == increase)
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
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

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
                .background(Capsule().fill(.white.opacity(hovering ? 0.2 : contrast == .increased ? 0.2 : 0.1)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focused($focused)
        .settingFocusOutline(focused)
        .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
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
