#if DIRECT_DISTRIBUTION
import AVFoundation
import SwiftUI
import NotchWho

/// Facial profile setup and recalibration. Start → native authentication → camera.
/// Progress only counts observations the controller actually accepted. Leaving this
/// view (Cancel, Done, or closing the window) cancels enrollment and frees the camera.
struct NotchWhoEnrollmentView: View {
    let model: NotchModel
    var onClose: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let controller = model.notchWho
        let step = controller.enrollmentStep
        VStack(spacing: 18) {
            Text(controller.hasProfile ? "Recalibrate Facial Profile" : "Set Up Facial Profile")
                .font(.system(size: 22, weight: .semibold, design: .rounded))

            if Self.showsScanner(step) {
                scanner(controller)
                NotchWhoSegmentedProgress(progress: controller.enrollmentProgress)
            } else {
                NotchWhoMascot(expression: Self.expression(for: step), size: 64,
                               sparkle: step == .completed)
                    .frame(width: 110, height: 110)
                    .background(Circle().fill(.black))   // drawn for the black notch
                    .accessibilityHidden(true)
            }

            Text(Self.instruction(for: step))
                .font(.title3.weight(.medium))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.updatesFrequently)
                .id(Self.instruction(for: step))
                .transition(.opacity)

            if step == .notStarted || step == .cancelled {
                privacy(controller)
            }
            Spacer(minLength: 0)
            buttons(controller)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: step)
        .onDisappear {
            if Self.isInProgress(controller.enrollmentStep) { controller.cancelEnrollment() }
        }
    }

    // MARK: Pieces

    private func scanner(_ controller: NotchWhoController) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 32, style: .continuous).fill(.black)
            if let session = controller.enrollmentPreviewSession {
                // Mirrored like a selfie camera. Shown only while enrollment runs.
                CameraPreview(session: session, isRunning: true)
                    .scaleEffect(x: -1, y: 1)
                    .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
                    .accessibilityLabel("Camera preview")
            }
            ScanCorners().stroke(.white.opacity(0.85), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .padding(18)
                .accessibilityHidden(true)
            // The mascot guides from the corner without covering your face.
            NotchWhoMascot(expression: Self.expression(for: controller.enrollmentStep), size: 30)
                .padding(10)
                .background(Circle().fill(.black.opacity(0.6)))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(10)
                .accessibilityHidden(true)
        }
        .frame(width: 260, height: 260)
    }

    private func privacy(_ controller: NotchWhoController) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("macOS asks you to authenticate before the camera starts.", systemImage: "lock.shield")
            Label("Look at the camera and follow the short prompts. It takes a few seconds.", systemImage: "camera")
            Label("Only an encrypted template is kept on this Mac. No photos are stored or uploaded.", systemImage: "internaldrive")
            if !controller.modelsReady {
                Label(controller.modelStatus, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Text(NotchWhoCopy.disclaimer).font(.caption).foregroundStyle(.secondary)
        }
        .font(.callout)
        .frame(maxWidth: 440, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func buttons(_ controller: NotchWhoController) -> some View {
        let step = controller.enrollmentStep
        HStack {
            switch step {
            case .notStarted, .cancelled:
                Button("Back") { onClose() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Start") { Task { await controller.startEnrollment() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!NotchWhoAvailability.canEnroll(controller) || NotchWhoAvailability.mirrorBusy(model))
            case .completed:
                Spacer()
                Button("Done") { onClose() }.keyboardShortcut(.defaultAction)
            case .failed:
                Button("Close") { controller.cancelEnrollment(); onClose() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Retry") { Task { await controller.startEnrollment() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!NotchWhoAvailability.canEnroll(controller) || NotchWhoAvailability.mirrorBusy(model))
            default:
                Spacer()
                Button("Cancel") { controller.cancelEnrollment(); onClose() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    // MARK: Mapping (pure, tested)

    static func isInProgress(_ step: EnrollmentStep) -> Bool {
        switch step {
        case .authenticating, .requestingCamera, .capturing, .processing, .verifying: true
        default: false
        }
    }

    static func showsScanner(_ step: EnrollmentStep) -> Bool {
        switch step {
        case .requestingCamera, .capturing, .processing, .verifying: true
        default: false
        }
    }

    static func instruction(for step: EnrollmentStep) -> String {
        switch step {
        case .notStarted, .cancelled: String(localized: "Your facial profile stays on this Mac.")
        case .authenticating: String(localized: "Authenticate with macOS to continue.")
        case .requestingCamera: String(localized: "Starting the camera…")
        case .capturing(nil): String(localized: "Look straight at the camera.")
        case .capturing(.left): String(localized: "Turn slightly left.")
        case .capturing(.right): String(localized: "Turn slightly right.")
        case .capturing(.up): String(localized: "Tilt your head up slightly.")
        case .capturing(.down): String(localized: "Tilt your head down slightly.")
        case .processing: String(localized: "Building your profile…")
        case .verifying: String(localized: "Checking it's really you…")
        case .completed: String(localized: "All set. Your facial profile is saved.")
        case .failed(let reason): reason.isEmpty ? String(localized: "Setup didn't finish.") : reason
        }
    }

    static func expression(for step: EnrollmentStep) -> MascotExpression {
        switch step {
        case .notStarted, .authenticating: .neutral
        case .requestingCamera, .cancelled: .sleepy
        case .capturing(nil): .attentive
        case .capturing: .searching
        case .processing, .verifying: .thinking
        case .completed: .recognized
        case .failed: .confused
        }
    }
}

/// One segment per accepted observation the controller needs.
struct NotchWhoSegmentedProgress: View {
    let progress: EnrollmentProgress

    var body: some View {
        let target = max(progress.target, 1)
        Group {
            if target <= 30 {
                HStack(spacing: 3) {
                    ForEach(0..<target, id: \.self) { index in
                        Capsule()
                            .fill(index < progress.accepted ? Color.accentColor : Color.secondary.opacity(0.25))
                            .frame(height: 6)
                    }
                }
            } else {
                ProgressView(value: progress.fraction)
            }
        }
        .frame(width: 260)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Enrollment progress")
        .accessibilityValue(String(localized: "\(progress.accepted) of \(progress.target)"))
    }
}

/// Four corner brackets: a minimal scanning frame.
private struct ScanCorners: Shape {
    func path(in rect: CGRect) -> Path {
        let l = min(rect.width, rect.height) * 0.16
        var p = Path()
        for (corner, dx, dy) in [(CGPoint(x: rect.minX, y: rect.minY), 1.0, 1.0),
                                 (CGPoint(x: rect.maxX, y: rect.minY), -1.0, 1.0),
                                 (CGPoint(x: rect.minX, y: rect.maxY), 1.0, -1.0),
                                 (CGPoint(x: rect.maxX, y: rect.maxY), -1.0, -1.0)] {
            p.move(to: CGPoint(x: corner.x, y: corner.y + dy * l))
            p.addLine(to: corner)
            p.addLine(to: CGPoint(x: corner.x + dx * l, y: corner.y))
        }
        return p
    }
}
#endif
