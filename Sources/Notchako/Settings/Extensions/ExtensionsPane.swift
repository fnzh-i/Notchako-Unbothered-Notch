import BrowserLiveAudioContract
import NotchakoExtensionKit
import SwiftUI

/// Settings → Extensions: one card per approved extension with what it does,
/// its version and state, an on/off switch, its own window and, when something
/// is wrong, what to do about it. Turning one on never opens a permission
/// prompt, the camera or audio capture; it only lets Notchako talk to that app.
struct ExtensionsPane: View {
    let host: ExtensionHost

    /// The line under the Music settings that points here.
    #if DIRECT_DISTRIBUTION
    static let musicNote = "Live audio bars and browser music come from the Browser Live Audio extension."
    #else
    static let musicNote = "Live audio bars come from the Browser Live Audio extension."
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Extensions").font(.system(size: 15, weight: .semibold, design: .rounded))
                Text("More possibilities. Same lightweight notch.")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
            }
            Card {
                ForEach(host.statuses) { status in
                    ExtensionRow(card: host.card(for: status),
                                 setEnabled: { host.setEnabled($0, for: status.id) },
                                 perform: { host.perform($0, for: status.id) })
                }
            }
            Text(footnote)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.68))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .center)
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
    let card: ExtensionCard
    let setEnabled: (Bool) -> Void
    /// A card button was clicked. Nothing runs or asks for a permission otherwise.
    let perform: (ExtensionCardAction) -> Void

    private var status: ExtensionStatus { card.status }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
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
                        if let version = card.version {
                            Text(version)
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .foregroundStyle(.white.opacity(0.68))
                                .lineLimit(1)
                        }
                    }
                    Text(card.summary)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                LiquidToggle(isOn: Binding(get: { status.isEnabled }, set: setEnabled), title: "Enable \(status.descriptor.displayName)")
                    // Nothing to turn on until the app is installed and trusted.
                    .dimmed(status.lifecycle.installation != .present)
            }
            HStack(spacing: 6) {
                Text(card.stateLine)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(status.permissionHint == nil ? stateColor : .orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                ForEach(Array(card.actions.enumerated()), id: \.offset) { _, action in
                    PillButton(action.title, symbol: action.symbolName) { perform(action) }
                        .fixedSize()
                }
            }
            .padding(.leading, 30)
            if let help = card.troubleshooting {
                Text(help)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.68))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 30)
            }
        }
        .padding(.vertical, 8)
    }

    private var stateColor: Color {
        if status.id == BrowserLiveAudioExtension.identifier,
           status.state == .ready, status.lifecycle.link != .connected { return .white.opacity(0.45) }
        return switch status.state {
        case .ready, .active: .green
        case .error, .incompatible, .updateRequired, .permissionRequired, .disconnected: .orange
        default: .white.opacity(0.45)
        }
    }
}

extension ExtensionCardAction {
    var title: String {
        switch self {
        case .permission(let hint): hint.buttonTitle
        case .test: "Test"
        case .stopTest: "Stop"
        case .openSettings(let title): title
        }
    }

    var symbolName: String {
        switch self {
        case .permission(let hint): hint.symbolName
        case .test: "play.fill"
        case .stopTest: "stop.fill"
        case .openSettings: "macwindow"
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
