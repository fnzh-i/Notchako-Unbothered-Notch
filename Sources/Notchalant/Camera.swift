import AppKit
import AVFoundation
import SwiftUI

/// Live camera mirror. The camera runs ONLY while the mirror is on screen:
/// it starts when the mirror page appears and stops the moment it closes,
/// so the green camera light never stays on in the background.
/// Video is shown on screen only. Nothing is recorded or saved.
@Observable
@MainActor
final class CameraController {
    enum Status { case idle, starting, running, denied, unavailable }

    private(set) var status: Status = .idle
    @ObservationIgnored private let worker = CameraWorker()
    var session: AVCaptureSession { worker.session }

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            run()
        case .notDetermined:
            status = .starting
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor in
                    if granted { self.run() } else { self.status = .denied }
                }
            }
        default:
            status = .denied
        }
    }

    func stop() {
        worker.stop()
        if status == .running || status == .starting { status = .idle }
    }

    private func run() {
        status = .starting
        worker.start { ok in
            Task { @MainActor in
                // Ignore a late callback if the mirror was closed meanwhile.
                guard self.status == .starting else { return }
                self.status = ok ? .running : .unavailable
            }
        }
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Does the slow AVFoundation work on its own queue so the UI never stutters.
private final class CameraWorker: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "notchalant.camera")
    private var configured = false

    func start(_ done: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            if !configured {
                session.beginConfiguration()
                session.sessionPreset = .medium          // plenty for a small mirror, light on CPU
                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device),
                      session.canAddInput(input)
                else {
                    session.commitConfiguration()
                    done(false)
                    return
                }
                session.addInput(input)
                session.commitConfiguration()
                configured = true
            }
            if !session.isRunning { session.startRunning() }
            done(true)
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }
}

/// Shows the camera feed using Apple's preview layer (GPU-composited, no frame copying).
struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    let isRunning: Bool

    func makeNSView(context: Context) -> PreviewView { PreviewView(session: session) }
    func updateNSView(_ view: PreviewView, context: Context) { view.normalizeMirroring() }
}

final class PreviewView: NSView {
    private let preview: AVCaptureVideoPreviewLayer

    init(session: AVCaptureSession) {
        preview = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        preview.videoGravity = .resizeAspectFill
        layer = preview          // layer-hosting view
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    /// Turn off the system's automatic mirroring so our "Mirror image"
    /// setting is the only thing that decides whether the picture is flipped.
    func normalizeMirroring() {
        guard let c = preview.connection, c.isVideoMirroringSupported else { return }
        c.automaticallyAdjustsVideoMirroring = false
        c.isVideoMirrored = false
    }

    override func layout() {
        super.layout()
        normalizeMirroring()
    }
}
