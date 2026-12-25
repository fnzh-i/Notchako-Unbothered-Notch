import AppKit
import SwiftUI

/// Explicit developer UI. Fixtures stay in this window and never reach the live monitor.
@MainActor
enum ChargingLab {
    private static var window: NSWindow?
    static func open() {
        let store = UserDefaults(suiteName: "notchako.charging.lab")!
        store.removePersistentDomain(forName: "notchako.charging.lab")
        let prefs = Preferences(store: store)
        prefs.expandedCharging = true
        prefs.playfulChargingMessages = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 210),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Battery preview · Simulated"
        window.contentView = NSHostingView(rootView: ChargingLabView(prefs: prefs))
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }
}

private struct ChargingLabView: View {
    let prefs: Preferences
    @State private var percentage = 45.0
    @State private var charging = true
    var body: some View {
        VStack(spacing: 18) {
            Text("Simulated battery · Preview only").font(.caption).foregroundStyle(.secondary)
            ChargingPresentation(info: BatteryInfo(percent: Int(percentage), isCharging: charging,
                                                   isPluggedIn: true, minutesToFull: 42),
                                 prefs: prefs, expanded: true, compactBanner: true)
            Slider(value: $percentage, in: 0...100, step: 1)
            Toggle("Actively charging", isOn: $charging)
        }
        .padding(24)
        .preferredColorScheme(.dark)
    }
}
