#if DIRECT_DISTRIBUTION
import AppKit
import SwiftUI
import NotchWho

/// Shared copy so the notch pane and the native window say exactly the same thing.
enum NotchWhoCopy {
    static let disclaimer = String(localized: "NotchWho is an experimental, on-device facial recognition feature that uses your Mac's standard camera. It is not equivalent to Apple's Face ID. Recognition reliability may vary depending on lighting, camera quality and environmental conditions.")
    static let privacy = String(localized: "Everything happens on this Mac. Camera frames stay in memory and are discarded. Only an encrypted facial template is stored, protected by a key in your Keychain. Nothing is uploaded, and there are no biometric analytics or network requests. NotchWho never unlocks your Mac and never sees or stores your password.")
    static let modelsMissing = String(localized: "Setup and testing stay unavailable until licensed, validated recognition models are installed.")
}

/// Shared state for both settings surfaces.
@MainActor
enum NotchWhoAvailability {
    /// The mirror owns the camera: NotchWho must not start one.
    static func mirrorBusy(_ model: NotchModel) -> Bool {
        model.camera.status == .starting || model.camera.status == .running || model.tinyMirrorLive || model.page == .mirror
    }
    static func canEnroll(_ c: NotchWhoController) -> Bool { c.enabled && c.modelsReady && !c.phase.isActive }
    static func canTest(_ c: NotchWhoController) -> Bool { canEnroll(c) && c.hasProfile }
}

// MARK: - Notch pane (compact, black glass)

struct NotchWhoSettingsPane: View {
    let model: NotchModel
    @State private var busy = false

    var body: some View {
        let controller = model.notchWho
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                NotchWhoMascot(expression: controller.hasProfile ? .neutral : .sleepy, size: 34)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("NotchWho").font(.system(size: 15, weight: .semibold, design: .rounded))
                        Text("Experimental").font(.system(size: 9, weight: .bold, design: .rounded))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(.orange.opacity(0.3)))
                    }
                    Text(statusLine(controller))
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
                }
                Spacer(minLength: 0)
            }
            Text(NotchWhoCopy.disclaimer)
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
            if !controller.modelsReady {
                Label(controller.modelStatus, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11)).foregroundStyle(.yellow.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                PillButton(controller.enabled ? String(localized: "Disable") : String(localized: "Enable…"),
                           symbol: controller.enabled ? "power" : "lock.shield") {
                    busy = true
                    Task { @MainActor in
                        await controller.setEnabled(!controller.enabled)
                        busy = false
                    }
                }
                .disabled(busy)
                PillButton(String(localized: "Test Recognition"), symbol: "person.crop.circle.badge.checkmark") {
                    // The notch activity is hidden while Settings is open, so close it first.
                    model.closeSettings()
                    Task { await controller.testRecognition() }
                }
                .disabled(!NotchWhoAvailability.canTest(controller) || NotchWhoAvailability.mirrorBusy(model))
                .opacity(NotchWhoAvailability.canTest(controller) ? 1 : 0.4)
            }
            PillButton(String(localized: "Open NotchWho Settings…"), symbol: "slider.horizontal.3") {
                NotchWhoPresentation.show(model: model)
                model.closeSettings()
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .task { await controller.refreshModelStatus() }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.07)))
    }

    private func statusLine(_ c: NotchWhoController) -> String {
        switch (c.enabled, c.hasProfile) {
        case (false, _): String(localized: "Off · no camera or processing")
        case (true, false): String(localized: "On · no facial profile yet")
        case (true, true): String(localized: "On · facial profile saved")
        }
    }
}

// MARK: - Native window

/// Which screen the native window shows. One window, so closing it always
/// cancels whatever is running and releases the camera.
@MainActor
@Observable
final class NotchWhoWindowRoute {
    var enrolling = false
}

/// A native window keeps consent readable and follows system appearance independently
/// of the black notch. Its lifetime never starts camera processing.
@MainActor
enum NotchWhoPresentation {
    private static var window: NSWindow?
    private static var delegate: NotchWhoWindowDelegate?
    static let route = NotchWhoWindowRoute()

    static func show(model: NotchModel, enrollment: Bool = false) {
        route.enrolling = enrollment
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = String(localized: "NotchWho — Notchako Direct")
        window.minSize = NSSize(width: 480, height: 520)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: NotchWhoWindowRoot(model: model, route: route))
        let delegate = NotchWhoWindowDelegate { [weak model] in
            // Closing the window ends enrollment, tests and checks, and frees the camera.
            model?.notchWho.cancelEnrollment()
            model?.notchWho.cancel()
            route.enrolling = false
            Self.window = nil
            Self.delegate = nil
        }
        window.delegate = delegate
        Self.delegate = delegate
        Self.window = window
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

@MainActor
private final class NotchWhoWindowDelegate: NSObject, NSWindowDelegate {
    let onClose: () -> Void
    init(onClose: @escaping () -> Void) { self.onClose = onClose }
    func windowWillClose(_ notification: Notification) { onClose() }
}

struct NotchWhoWindowRoot: View {
    let model: NotchModel
    let route: NotchWhoWindowRoute
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if route.enrolling {
                NotchWhoEnrollmentView(model: model) { route.enrolling = false }
                    .transition(.opacity)
            } else {
                NotchWhoSettingsWindow(model: model) { route.enrolling = true }
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: route.enrolling)
    }
}

struct NotchWhoSettingsWindow: View {
    let model: NotchModel
    var startEnrollment: () -> Void = {}
    @State private var consent = false
    @State private var changingEnabled = false
    @State private var confirmDelete = false
    @State private var working = false

    var body: some View {
        @Bindable var controller = model.notchWho
        let mirrorBusy = NotchWhoAvailability.mirrorBusy(model)
        Form {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    // The mascot is drawn for the black notch, so it keeps a black backing.
                    NotchWhoMascot(expression: controller.hasProfile ? .neutral : .sleepy, size: 44)
                        .frame(width: 64, height: 64)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.black))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text("NotchWho").font(.system(size: 22, weight: .semibold, design: .rounded))
                            Text("Experimental").font(.caption.weight(.bold))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Capsule().fill(.orange.opacity(0.25)))
                        }
                        Text(NotchWhoCopy.disclaimer).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                Toggle("Enable NotchWho", isOn: Binding(
                    get: { controller.enabled },
                    set: { on in
                        changingEnabled = true
                        Task { @MainActor in
                            await controller.setEnabled(on)
                            changingEnabled = false
                        }
                    }))
                .toggleStyle(.switch)
                .disabled(changingEnabled)
                .accessibilityHint("Requires authentication with macOS.")
                if controller.verifyOnWakeSupported {
                    Toggle("Verify on Wake", isOn: $controller.verifyOnWake)
                        .toggleStyle(.switch)
                        .disabled(!controller.enabled)
                }
                Picker("Recognition Performance Mode", selection: $controller.performanceMode) {
                    Text("Balanced").tag(RecognitionPerformanceMode.balanced)
                    Text("Efficient").tag(RecognitionPerformanceMode.efficient)
                }
            } footer: {
                Text("Off by default. Turning it on requires macOS authentication and does not start the camera or any background monitoring. Efficient mode analyses fewer frames to save energy.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Facial Profile") {
                LabeledContent("Status") {
                    Text(controller.hasProfile ? String(localized: "Saved on this Mac") : String(localized: "Not set up"))
                }
                if !controller.modelsReady {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(controller.modelStatus)
                            Text(NotchWhoCopy.modelsMissing).font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
                HStack {
                    Button(controller.hasProfile ? String(localized: "Recalibrate…") : String(localized: "Set Up Facial Profile…")) {
                        startEnrollment()
                    }
                    .disabled(!NotchWhoAvailability.canEnroll(controller) || mirrorBusy)
                    Button("Test Facial Recognition") {
                        Task { await controller.testRecognition() }
                    }
                    .disabled(!NotchWhoAvailability.canTest(controller) || mirrorBusy)
                }
                if controller.hasProfile {
                    Button("Delete Facial Profile…", role: .destructive) { confirmDelete = true }
                        .disabled(working)
                        .confirmationDialog("Delete your facial profile?", isPresented: $confirmDelete) {
                            Button("Delete", role: .destructive) {
                                working = true
                                Task { @MainActor in
                                    await controller.deleteProfile()
                                    working = false
                                }
                            }
                        } message: {
                            Text("Your encrypted facial template is removed from this Mac. macOS will ask you to authenticate first.")
                        }
                }
                if !controller.enabled {
                    Text("Turn on NotchWho to set up or test a facial profile.").font(.caption).foregroundStyle(.secondary)
                } else if mirrorBusy {
                    Text("Close the Mirror first: only one feature can use the camera at a time.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section {
                Toggle("I consent to this local camera check", isOn: $consent)
                    .disabled(controller.phase.isActive)
                HStack {
                    Button("Check Camera Setup") {
                        Task {
                            guard !NotchWhoAvailability.mirrorBusy(model) else { return }
                            await controller.checkCamera(consent: consent)
                        }
                    }
                    .disabled(!controller.enabled || !consent || controller.phase.isActive
                              || controller.isCheckingCamera || mirrorBusy)
                    Button("Stop") { controller.cancel() }
                        .disabled(!controller.phase.isActive && !controller.isCheckingCamera)
                }
                if !controller.phase.message.isEmpty {
                    Text(controller.phase.message).font(.headline)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                Text(controller.cameraCheckSummary).font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("Camera Setup")
            } footer: {
                Text("Checks lighting, framing and that one face is visible. It never identifies you. Frames stay in memory and are discarded.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Button("Authenticate with macOS…") { Task { await controller.authenticateNatively() } }
                    .disabled(!controller.enabled)
            } header: {
                Text("Manual Authentication")
            } footer: {
                Text("Uses Touch ID, Apple Watch or your Mac password through macOS. It authenticates this app operation only; it does not unlock your Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Mascot Preview") {
                NotchWhoMascotGallery()
            }

            Section("Privacy") {
                Text(NotchWhoCopy.privacy).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // No cancel-on-disappear: switching to enrollment must not cancel it.
        // Closing the window cancels everything (see NotchWhoPresentation).
        .formStyle(.grouped)
        .task { await controller.refreshModelStatus() }
    }
}

// MARK: - Mascot preview (never uses the camera)

struct NotchWhoMascotGallery: View {
    @State private var selected: MascotExpression = .neutral
    /// Non-nil while the success sequence plays in a mock notch.
    @State private var phase: NotchWhoPhase?
    @State private var player: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let successSequence: [NotchWhoPhase] = [.initializing, .searching, .faceDetected, .verifying, .recognized, .welcome]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.black)
                if let phase {
                    NotchWhoActivityView(phase: phase)
                        .frame(height: NotchWhoActivityView.contentHeight)
                        .environment(\.colorScheme, .dark)
                } else {
                    NotchWhoMascot(expression: selected, size: 64, sparkle: selected == .recognized)
                }
            }
            .frame(height: 110)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(phase.map { String(localized: "Preview: \($0.message)") }
                                ?? String(localized: "Mascot expression: \(Self.name(selected))"))

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 8)], spacing: 8) {
                ForEach(MascotExpression.allCases) { expression in
                    Button {
                        stop()
                        select(expression)
                    } label: {
                        VStack(spacing: 4) {
                            NotchWhoMascot(expression: expression, size: 26)
                                .frame(width: 40, height: 32)
                                .background(RoundedRectangle(cornerRadius: 8).fill(.black))
                            Text(Self.name(expression)).font(.caption2).lineLimit(1)
                        }
                        .padding(4)
                        .background(RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(selected == expression && phase == nil ? Color.accentColor : .clear, lineWidth: 2))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Self.name(expression))
                    .accessibilityAddTraits(selected == expression ? .isSelected : [])
                }
            }

            HStack {
                Button("Cycle Expressions") { play(MascotExpression.allCases.map { .expression($0) }) }
                Button("Play Success Sequence") { play(Self.successSequence.map { .phase($0) }) }
                if player != nil { Button("Stop") { stop() } }
            }
            Text("Preview only: the camera stays off.").font(.caption).foregroundStyle(.secondary)
        }
        .onDisappear { stop() }
    }

    private enum Frame { case expression(MascotExpression), phase(NotchWhoPhase) }

    /// One finite, user-started sequence; nothing runs when idle.
    private func play(_ frames: [Frame]) {
        stop()
        player = Task { @MainActor in
            for frame in frames {
                guard !Task.isCancelled else { return }
                switch frame {
                case .expression(let e): select(e)
                case .phase(let p): withOptionalAnimation { phase = p }
                }
                try? await Task.sleep(for: .milliseconds(900))
            }
            guard !Task.isCancelled else { return }
            withOptionalAnimation { phase = nil }
            player = nil
        }
    }

    private func stop() {
        player?.cancel()
        player = nil
        phase = nil
    }

    private func select(_ expression: MascotExpression) {
        withOptionalAnimation { phase = nil; selected = expression }
    }

    private func withOptionalAnimation(_ change: () -> Void) {
        if reduceMotion { change() } else { withAnimation(.smooth(duration: 0.3), change) }
    }

    static func name(_ expression: MascotExpression) -> String {
        switch expression {
        case .hidden: String(localized: "Hidden")
        case .sleepy: String(localized: "Sleepy")
        case .searching: String(localized: "Searching")
        case .attentive: String(localized: "Attentive")
        case .thinking: String(localized: "Thinking")
        case .recognized: String(localized: "Recognized")
        case .cool: String(localized: "Cool")
        case .confused: String(localized: "Confused")
        case .squint: String(localized: "Squint")
        case .neutral: String(localized: "Neutral")
        case .winking: String(localized: "Winking")
        }
    }
}
#endif
