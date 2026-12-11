import AppKit
import SwiftUI

/// Opens (or brings forward) the single Settings window.
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    var model: NotchModel?
    private var window: NSWindow?

    func show() {
        guard let model else { return }
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            w.title = "Notchalant Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

struct SettingsView: View {
    let model: NotchModel

    var body: some View {
        TabView {
            GeneralTab(prefs: model.prefs)
                .tabItem { Label("General", systemImage: "gearshape") }
            NotchTab(prefs: model.prefs, model: model)
                .tabItem { Label("Notch", systemImage: "rectangle.topthird.inset.filled") }
            NotificationsTab(prefs: model.prefs, model: model)
                .tabItem { Label("Notifications", systemImage: "bell.badge") }
            AboutTab()
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 500, height: 430)
    }
}

// MARK: - General

private struct GeneralTab: View {
    @Bindable var prefs: Preferences

    var body: some View {
        Form {
            Section("Hover") {
                Toggle("Haptic feedback when the notch opens", isOn: $prefs.hapticsEnabled)
                SliderRow(title: "Open delay", value: $prefs.openDelay, range: 0...0.5, unit: "s")
                SliderRow(title: "Close delay", value: $prefs.closeDelay, range: 0.05...0.6, unit: "s")
            }
            Section("Camera") {
                Toggle("Show mirror button", isOn: $prefs.showCameraButton)
                Toggle("Flip image like a mirror", isOn: $prefs.mirrorFlip)
                Text("The camera only runs while the mirror is open. Nothing is recorded or saved.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button("Restore Defaults", role: .destructive) { prefs.resetToDefaults() }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Notch appearance & motion

private struct NotchTab: View {
    @Bindable var prefs: Preferences
    let model: NotchModel

    var body: some View {
        Form {
            Section("Size") {
                SliderRow(title: "Width", value: $prefs.expandedWidth, range: 400...640, unit: "pt", decimals: 0)
                SliderRow(title: "Height", value: $prefs.expandedHeight, range: 100...190, unit: "pt", decimals: 0)
                SliderRow(title: "Corner roundness", value: $prefs.cornerRadius, range: 16...44, unit: "pt", decimals: 0)
            }
            Section("Motion") {
                SliderRow(title: "Bounciness", value: $prefs.bounce, range: 0...0.45, unit: "", decimals: 2)
                SliderRow(title: "Animation duration", value: $prefs.animationResponse, range: 0.25...0.6, unit: "s")
                Toggle("Drop shadow when open", isOn: $prefs.showShadow)
            }
            Section {
                Button("Preview Notch") { model.preview() }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Notifications

private struct NotificationsTab: View {
    @Bindable var prefs: Preferences
    let model: NotchModel

    var body: some View {
        Form {
            Section("Battery") {
                Toggle("Charger connected", isOn: $prefs.chargingAlert)
                Toggle("Fully charged", isOn: $prefs.fullChargeAlert)
                Toggle("Low battery", isOn: $prefs.lowBatteryAlert)
                Stepper(value: $prefs.lowBatteryThreshold, in: 5...50, step: 5) {
                    LabeledContent("Warn at", value: "\(prefs.lowBatteryThreshold)%")
                }
                .disabled(!prefs.lowBatteryAlert)
            }
            Section("Display") {
                SliderRow(title: "Show for", value: $prefs.peekDuration, range: 1...6, unit: "s", decimals: 1)
            }
            Section("Try it") {
                HStack {
                    Button("Charging") { model.showPeek(.charging) }
                    Button("Low battery") { model.showPeek(.lowBattery) }
                    Button("Fully charged") { model.showPeek(.fullyCharged) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - About & credits

private struct AboutTab: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.topthird.inset.filled")
                .font(.system(size: 48, weight: .regular))
                .foregroundStyle(.tint)
                .padding(.bottom, 4)
            Text(AppInfo.name).font(.system(size: 26, weight: .bold, design: .rounded))
            Text("Version \(AppInfo.version)").foregroundStyle(.secondary)
            Text("Your notch, but effortlessly cool.").italic().foregroundStyle(.secondary)

            Divider().frame(width: 220).padding(.vertical, 8)

            Text("Created by").font(.caption).foregroundStyle(.secondary)
            Text(AppInfo.creator).font(.headline)
            Link(AppInfo.email, destination: URL(string: "mailto:\(AppInfo.email)")!)
            Link("github.com/fnzh-i/Notchalant", destination: AppInfo.github)
                .font(.callout)

            Spacer()
            Text("© 2026 \(AppInfo.creator) · MIT License")
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Helpers

private struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let unit: String
    var decimals = 2

    var body: some View {
        LabeledContent {
            HStack {
                Slider(value: $value, in: range).frame(width: 190)
                Text(value, format: .number.precision(.fractionLength(decimals)))
                    .monospacedDigit()
                    .frame(width: 44, alignment: .trailing)
                Text(unit).foregroundStyle(.secondary).frame(width: 18, alignment: .leading)
            }
        } label: {
            Text(title)
        }
    }
}
