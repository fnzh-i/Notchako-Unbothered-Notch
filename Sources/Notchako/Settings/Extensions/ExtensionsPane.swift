import NotchakoExtensionKit
import SwiftUI

/// Settings → Extensions: one row per approved extension with its state and
/// an on/off switch. Turning one on never opens a permission prompt, the
/// camera or audio capture; it only lets Notchako talk to that app.
struct ExtensionsPane: View {
    let host: ExtensionHost

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Extensions").font(.system(size: 15, weight: .semibold, design: .rounded))
                Text("More possibilities. Same lightweight notch.")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
            }
            Card {
                ForEach(host.statuses) { status in
                    ExtensionRow(status: status,
                                 setEnabled: { host.setEnabled($0, for: status.id) },
                                 resolve: { hint in
                                     switch hint.need {
                                     case .ask: host.requestPermission(hint.permission, for: status.id)
                                     case .openPrivacySettings: host.openPrivacySettings(for: hint.permission)
                                     }
                                 })
                }
            }
            Text(footnote)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { host.refresh() }
    }

    private var footnote: String {
        if host.statuses.allSatisfy({ $0.state == .notInstalled }) {
            return "Extensions are separate apps. Install one, and it shows up here."
        }
        return "Each extension is its own app with its own permissions."
    }
}

private struct ExtensionRow: View {
    let status: ExtensionStatus
    let setEnabled: (Bool) -> Void
    /// The permission button was clicked. Nothing asks for a permission otherwise.
    let resolve: (ExtensionPermissionHint) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: status.descriptor.symbolName)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 20)
                .foregroundStyle(.white.opacity(0.8))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(status.descriptor.displayName)
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.88))
                    if status.descriptor.isExperimental {
                        Text("Experimental")
                            .font(.system(size: 9, weight: .semibold, design: .rounded))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(.white.opacity(0.12)))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
                Text(status.permissionHint.map(\.line) ?? status.state.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(status.permissionHint == nil ? stateColor : .orange)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let hint = status.permissionHint {
                PillButton(hint.buttonTitle, symbol: hint.symbolName) { resolve(hint) }
            }
            LiquidToggle(isOn: Binding(get: { status.isEnabled }, set: setEnabled))
                // Nothing to turn on until the app is installed and trusted.
                .dimmed(!canToggle)
        }
        .frame(height: 44)
    }

    private var canToggle: Bool {
        status.lifecycle.installation == .present
    }

    private var stateColor: Color {
        switch status.state {
        case .ready, .active: .green
        case .error, .incompatible, .updateRequired, .permissionRequired, .disconnected: .orange
        default: .white.opacity(0.45)
        }
    }
}

extension ExtensionPermissionHint {
    /// The short line that replaces the state while the permission is missing.
    var line: String {
        switch (permission, need) {
        case (.camera, .ask): "Needs camera access"
        case (.camera, .openPrivacySettings): "Camera access is off"
        case (.systemAudioCapture, .ask): "Needs audio access"
        case (.systemAudioCapture, .openPrivacySettings): "System audio access is off"
        default: "Needs a permission"
        }
    }

    var buttonTitle: String {
        switch (permission, need) {
        case (.camera, .ask): "Allow Camera…"
        case (.systemAudioCapture, .ask): "Allow Audio…"
        case (_, .ask): "Allow…"
        case (_, .openPrivacySettings): "Privacy Settings…"
        }
    }

    var symbolName: String {
        switch need {
        case .ask: permission == .camera ? "camera" : "waveform"
        case .openPrivacySettings: "hand.raised"
        }
    }
}
