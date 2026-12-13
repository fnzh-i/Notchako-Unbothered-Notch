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

    private(set) var status: Status = .idle {
        didSet {
            #if NOTCHWHO_EXTENSION
            if status != oldValue { onUseChange?(status == .starting || status == .running) }
            #endif
        }
    }
    @ObservationIgnored private let worker: any MirrorCaptureWorker
    @ObservationIgnored private let authorization: () -> AVAuthorizationStatus
    @ObservationIgnored private let requestAccess: (@escaping @Sendable (Bool) -> Void) -> Void
    @ObservationIgnored private var generation = 0
    #if NOTCHWHO_EXTENSION
    /// Told when the mirror starts or stops using the camera, so the NotchWho
    /// companion can step aside (it runs in its own process).
    @ObservationIgnored var onUseChange: ((Bool) -> Void)?
    #endif
    var session: AVCaptureSession { worker.session }

    init(worker: any MirrorCaptureWorker = CameraWorker(),
         authorization: @escaping () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .video) },
         requestAccess: @escaping (@escaping @Sendable (Bool) -> Void) -> Void = {
             AVCaptureDevice.requestAccess(for: .video, completionHandler: $0)
         }) {
        self.worker = worker
        self.authorization = authorization
        self.requestAccess = requestAccess
    }

    func start() {
        guard status != .starting && status != .running else { return }
        generation += 1
        let request = generation
        status = .starting
        authorize(request: request)
    }

    private func authorize(request: Int) {
        switch authorization() {
        case .authorized:
            run(request: request)
        case .notDetermined:
            status = .starting
            requestAccess { [weak self] granted in
                Task { @MainActor in
                    guard let self, self.generation == request else { return }
                    if granted { self.run(request: request) } else { self.status = .denied }
                }
            }
        default:
            status = .denied
        }
    }

    func stop() {
        generation += 1
        worker.stop()
        if status == .running || status == .starting { status = .idle }
    }

    func stopAndWait() async {
        generation += 1
        if status == .running || status == .starting { status = .idle }
        await withCheckedContinuation { continuation in
            worker.stop { continuation.resume() }
        }
    }

    private func run(request: Int) {
        status = .starting
        worker.start { ok in
            Task { @MainActor in
                // Ignore a late callback if the mirror was closed meanwhile.
                guard self.generation == request, self.status == .starting else { return }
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
protocol MirrorCaptureWorker: AnyObject {
    var session: AVCaptureSession { get }
    func start(_ done: @escaping @Sendable (Bool) -> Void)
    func stop(_ done: @escaping @Sendable () -> Void)
}

extension MirrorCaptureWorker {
    func stop() { stop({}) }
}

final class CameraWorker: MirrorCaptureWorker, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "notchako.camera")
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

    func stop(_ done: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
            done()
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
